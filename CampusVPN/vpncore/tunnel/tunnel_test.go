package tunnel

import (
	"bufio"
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"goldenage/x/vpncore/security"
	"io"
	"math/big"
	"net"
	"strings"
	"testing"
	"time"

	"goldenage/x/vpncore/transport"
)

type fixtureDialer struct {
	address string
}

func (d fixtureDialer) DialContext(ctx context.Context, network, address string) (net.Conn, error) {
	return (&net.Dialer{}).DialContext(ctx, network, d.address)
}
func (d fixtureDialer) ExcludeIP(net.IP) {}

type dnsFixtureDialer struct {
	calls chan string
}

func (d *dnsFixtureDialer) DialContext(_ context.Context, _, address string) (net.Conn, error) {
	d.calls <- address
	client, server := net.Pipe()
	go func() {
		defer server.Close()
		var length [2]byte
		if _, err := io.ReadFull(server, length[:]); err != nil {
			return
		}
		query := make([]byte, int(binary.BigEndian.Uint16(length[:])))
		if _, err := io.ReadFull(server, query); err != nil || len(query) < 12 {
			return
		}
		question := query[12:]
		response := make([]byte, 12+len(question)+16)
		copy(response[:2], query[:2])
		response[2], response[3] = 0x81, 0x80
		binary.BigEndian.PutUint16(response[4:6], 1)
		binary.BigEndian.PutUint16(response[6:8], 1)
		copy(response[12:], question)
		answer := response[12+len(question):]
		copy(answer, []byte{0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 30, 0, 4, 10, 23, 0, 5})
		binary.BigEndian.PutUint16(length[:], uint16(len(response)))
		_ = writeExact(server, append(length[:], response...))
	}()
	return client, nil
}

func (d *dnsFixtureDialer) ExcludeIP(net.IP) {}

var _ transport.Dialer = (*dnsFixtureDialer)(nil)

func fixture(t testing.TB) (tls.Certificate, security.Pin) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	template := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "synthetic"}, DNSNames: []string{"localhost"}, NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour), KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	parsed, _ := x509.ParseCertificate(der)
	sum := sha256.Sum256(parsed.RawSubjectPublicKeyInfo)
	pin, err := security.ParsePin(hex.EncodeToString(sum[:]))
	if err != nil {
		t.Fatal(err)
	}
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}, pin
}

func planFixture(t *testing.T) Plan {
	plan, err := Parse([]byte(`{"data":{"appList":{"data":{"appInfo":[{"Apps":[{"ID":"app","NodeGroupID":"wan","AccessModel":"L3VPN","AddressList":[{"Protocol":"tcp","Port":"443","Host":"service.jhc.cn"}]}]}],"config":{"NodeGroupConf":{"MajorNodeGroup":{"ID":"wan"},"NodeGroupList":[{"ID":"wan","AddressInfo":[{"Address":"127.0.0.1:1","Type":"WAN"}]}]}}}},"sdpPolicy":{"data":{"ClientOption":{"DNSOption":{}}}}}}`), "zt.jhc.cn")
	if err != nil {
		t.Fatal(err)
	}
	return plan
}

func serveTCPHandshake(conn net.Conn, zero bool, reuse bool, body func(*bufio.Reader, net.Conn) error) error {
	defer conn.Close()
	r := bufio.NewReader(conn)
	head := make([]byte, 5)
	if _, err := io.ReadFull(r, head); err != nil {
		return err
	}
	if head[0] != 5 || head[1] != 1 || head[2] != 0x81 || head[3] != 0x53 || head[4] != 3 {
		return context.Canceled
	}
	size := make([]byte, 2)
	if _, err := io.ReadFull(r, size); err != nil {
		return err
	}
	auth := make([]byte, int(size[0])<<8|int(size[1]))
	if _, err := io.ReadFull(r, auth); err != nil {
		return err
	}
	var payload map[string]any
	if json.Unmarshal(auth, &payload) != nil || payload["xRequestSig"] == "" {
		return context.Canceled
	}
	destination := make([]byte, 4)
	if _, err := io.ReadFull(r, destination); err != nil {
		return err
	}
	if (zero && destination[2] != 1) || (!zero && destination[2] != 0) {
		return context.Canceled
	}
	addressBytes := 0
	switch destination[3] {
	case 1:
		addressBytes = net.IPv4len
	case 4:
		addressBytes = net.IPv6len
	case 3:
		length := make([]byte, 1)
		if _, err := io.ReadFull(r, length); err != nil {
			return err
		}
		addressBytes = int(length[0])
	default:
		return context.Canceled
	}
	if _, err := io.CopyN(io.Discard, r, int64(addressBytes+2)); err != nil {
		return err
	}
	response := []byte(`{"code":0}`)
	bindFlag := byte(0)
	if reuse {
		bindFlag = 1
	}
	if err := writeExact(conn, append([]byte{5, 0x81, 0x53, 0, byte(len(response) >> 8), byte(len(response))}, response...)); err != nil {
		return err
	}
	if err := writeExact(conn, []byte{5, 0, bindFlag, 1, 127, 0, 0, 1, 0, 80}); err != nil {
		return err
	}
	return body(r, conn)
}

func newTunnelFor(t *testing.T, listener net.Listener, pin security.Pin, plan Plan, zero bool, ctx context.Context) *Tunnel {
	d := fixtureDialer{address: listener.Addr().String()}
	tun, err := New(ctx, Config{Plan: plan, Nodes: map[string]string{"wan": listener.Addr().String()}, Pin: pin,
		Underlay: d, SignKey: strings.Repeat("a", 64), Username: "synthetic", DeviceID: "synthetic",
		ConnectionID: "synthetic", SID: "synthetic", ZeroRTT: zero, Timeout: 2 * time.Second,
		Process: Process{Name: "synthetic", Path: "/system/bin/synthetic", Platform: "Android", TrustStatus: "UNVERIFIED", SecurityEnvironment: "normal"}})
	if err != nil {
		t.Fatal(err)
	}
	return tun
}

func TestTunnelRawProtocolWithSyntheticServer(t *testing.T) {
	cert, pin := fixture(t)
	listener, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{cert}})
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	serverDone := make(chan error, 1)
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			serverDone <- err
			return
		}
		defer conn.Close()
		serverDone <- serveTCPHandshake(conn, false, false, func(r *bufio.Reader, c net.Conn) error {
			body := make([]byte, len("hello"))
			if _, err := io.ReadFull(r, body); err != nil {
				return err
			}
			return writeExact(c, body)
		})
	}()
	tun := newTunnelFor(t, listener, pin, planFixture(t), false, context.Background())
	defer tun.Close()
	conn, err := tun.Dial("service.jhc.cn", 443)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = conn.Write([]byte("hello")); err != nil {
		t.Fatal(err)
	}
	reply := make([]byte, 5)
	if _, err = io.ReadFull(conn, reply); err != nil || string(reply) != "hello" {
		t.Fatal("frame reply", err)
	}
	conn.Close()
	if err := <-serverDone; err != nil {
		t.Fatal(err)
	}
	if _, err := tun.Dial("outside.invalid", 443); err == nil {
		t.Fatal("unlisted target")
	}
}

func TestTunnelZeroRTTFramesAndClose(t *testing.T) {
	cert, pin := fixture(t)
	listener, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{cert}})
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	serverDone := make(chan error, 1)
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			serverDone <- err
			return
		}
		serverDone <- serveTCPHandshake(conn, true, true, func(r *bufio.Reader, c net.Conn) error {
			want := make([]byte, 70000)
			offset := 0
			for offset < len(want) {
				var header [4]byte
				if _, err := io.ReadFull(r, header[:]); err != nil {
					return err
				}
				if header[0] != 1 || header[1] != 0 {
					return context.Canceled
				}
				size := int(binary.BigEndian.Uint16(header[2:]))
				if size == 0 || offset+size > len(want) {
					return context.Canceled
				}
				if _, err := io.ReadFull(r, want[offset:offset+size]); err != nil {
					return err
				}
				offset += size
			}
			if strings.Trim(string(want), "x") != "" {
				return context.Canceled
			}
			frame := append([]byte{1, 0, 0, 6}, []byte("reply!")...)
			if err := writeExact(c, frame); err != nil {
				return err
			}
			var closeFrame [4]byte
			if _, err := io.ReadFull(r, closeFrame[:]); err != nil {
				return err
			}
			if closeFrame != [4]byte{1, 1, 0, 0} {
				return context.Canceled
			}
			return nil
		})
	}()
	tun := newTunnelFor(t, listener, pin, planFixture(t), true, context.Background())
	defer tun.Close()
	conn, err := tun.Dial("service.jhc.cn", 443)
	if err != nil {
		t.Fatal(err)
	}
	body := bytes.Repeat([]byte("x"), 70000)
	if n, err := conn.Write(body); err != nil || n != len(body) {
		t.Fatalf("frame write n=%d err=%v", n, err)
	}
	reply := make([]byte, 3)
	if n, err := conn.Read(reply); err != nil || n != 3 || string(reply) != "rep" {
		t.Fatalf("frame read n=%d err=%v", n, err)
	}
	tail := make([]byte, 3)
	if n, err := conn.Read(tail); err != nil || n != 3 || string(tail) != "ly!" {
		t.Fatalf("pending frame n=%d err=%v", n, err)
	}
	if err := conn.Close(); err != nil {
		t.Fatal(err)
	}
	if err := <-serverDone; err != nil {
		t.Fatal(err)
	}
}

func TestTunnelRejectsMissingProcessAndTimeout(t *testing.T) {
	plan, err := Parse([]byte(`{"data":{"appList":{"data":{"appInfo":[],"config":{"NodeGroupConf":{"MajorNodeGroup":{"ID":"wan"},"NodeGroupList":[{"ID":"wan","AddressInfo":[{"Address":"127.0.0.1:1","Type":"WAN"}]}]}}}}}}`), "zt.jhc.cn")
	if err != nil {
		t.Fatal(err)
	}
	d := fixtureDialer{}
	base := Config{Plan: plan, Nodes: map[string]string{"wan": "127.0.0.1:1"}, Underlay: d, SignKey: strings.Repeat("a", 64), SID: "synthetic", Timeout: time.Second,
		Process: Process{Name: "synthetic", Path: "/system/bin/synthetic", Platform: "Android", TrustStatus: "UNVERIFIED"}}
	if _, err := New(context.Background(), base); err != nil {
		t.Fatal(err)
	}
	withoutProcess := base
	withoutProcess.Process = Process{}
	if _, err := New(context.Background(), withoutProcess); err == nil {
		t.Fatal("missing process accepted")
	}
	withoutTimeout := base
	withoutTimeout.Timeout = 0
	if _, err := New(context.Background(), withoutTimeout); err == nil {
		t.Fatal("missing timeout accepted")
	}
}

func TestResourceAddressesUsesUnderlayDNS(t *testing.T) {
	dialer := &dnsFixtureDialer{calls: make(chan string, 1)}
	tun, err := New(context.Background(), Config{
		Plan:     Plan{Groups: []NodeGroup{{ID: "wan"}}, DNS: DNS{Servers: []string{"10.0.0.53"}}},
		Underlay: dialer, SignKey: strings.Repeat("a", 64), SID: "synthetic", Timeout: time.Second,
		Process: Process{Name: "synthetic", Path: "/system/bin/synthetic", Platform: "Android", TrustStatus: "UNVERIFIED"},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer tun.Close()
	addresses := tun.resourceAddresses(context.Background(), "lookup.jhc.cn")
	if len(addresses) != 1 || !addresses[0].Equal(net.IPv4(10, 23, 0, 5)) {
		t.Fatalf("underlay DNS result = %v", addresses)
	}
	select {
	case address := <-dialer.calls:
		if address != "10.0.0.53:53" {
			t.Fatalf("DNS dial address = %q", address)
		}
	case <-time.After(time.Second):
		t.Fatal("DNS query did not use the underlay")
	}
}
