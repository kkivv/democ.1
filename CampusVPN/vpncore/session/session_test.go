package session

import (
	"bufio"
	"context"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"goldenage/x/vpncore/auth"
	"goldenage/x/vpncore/security"
	"goldenage/x/vpncore/transport"
	"goldenage/x/vpncore/tunnel"
)

type routedDialer struct{ gateway string }

func (d routedDialer) DialContext(ctx context.Context, network, address string) (net.Conn, error) {
	if strings.HasPrefix(address, "gateway.test:") || address == "gateway.test:443" {
		address = d.gateway
	}
	return (&net.Dialer{}).DialContext(ctx, network, address)
}

func (routedDialer) ExcludeIP(net.IP) {}

func testPin(t *testing.T, certificate tls.Certificate) security.Pin {
	t.Helper()
	parsed, err := x509.ParseCertificate(certificate.Certificate[0])
	if err != nil {
		t.Fatal(err)
	}
	digest := sha256.Sum256(parsed.RawSubjectPublicKeyInfo)
	pin, err := security.ParsePin(hex.EncodeToString(digest[:]))
	if err != nil {
		t.Fatal(err)
	}
	return pin
}

func startNode(t *testing.T, certificate tls.Certificate) (net.Listener, <-chan struct{}, *atomic.Int32) {
	t.Helper()
	listener, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{certificate}})
	if err != nil {
		t.Fatal(err)
	}
	done := make(chan struct{})
	var authenticated atomic.Int32
	go func() {
		defer close(done)
		for {
			conn, acceptErr := listener.Accept()
			if acceptErr != nil {
				return
			}
			go serveNode(conn, &authenticated)
		}
	}()
	return listener, done, &authenticated
}

func serveNode(connection net.Conn, authenticated *atomic.Int32) {
	defer connection.Close()
	_ = connection.SetDeadline(time.Now().Add(5 * time.Second))
	tlsConn, ok := connection.(*tls.Conn)
	if !ok || tlsConn.Handshake() != nil {
		return
	}
	reader := bufio.NewReader(tlsConn)
	header := make([]byte, 5)
	if _, err := io.ReadFull(reader, header); err != nil {
		return
	}
	if header[0] != 5 || header[1] != 1 || header[2] != 0x81 || header[3] != 0x53 || header[4] != 3 {
		return
	}
	var length [2]byte
	if _, err := io.ReadFull(reader, length[:]); err != nil {
		return
	}
	authData := make([]byte, int(length[0])<<8|int(length[1]))
	if _, err := io.ReadFull(reader, authData); err != nil {
		return
	}
	var payload map[string]any
	if json.Unmarshal(authData, &payload) != nil || payload["xRequestSig"] == "" {
		return
	}
	authenticated.Add(1)
	var destination [4]byte
	if _, err := io.ReadFull(reader, destination[:]); err != nil {
		return
	}
	addressLength := 0
	switch destination[3] {
	case 1:
		addressLength = net.IPv4len
	case 4:
		addressLength = net.IPv6len
	case 3:
		var size [1]byte
		if _, err := io.ReadFull(reader, size[:]); err != nil {
			return
		}
		addressLength = int(size[0])
	default:
		return
	}
	if _, err := io.CopyN(io.Discard, reader, int64(addressLength+2)); err != nil {
		return
	}
	response := []byte(`{"code":0}`)
	if _, err := tlsConn.Write(append([]byte{5, 0x81, 0x53, 0, byte(len(response) >> 8), byte(len(response))}, response...)); err != nil {
		return
	}
	if _, err := tlsConn.Write([]byte{5, 0, 0, 1, 127, 0, 0, 1, 0, 80}); err != nil {
		return
	}
	var ping [4]byte
	if _, err := io.ReadFull(reader, ping[:]); err != nil || string(ping[:]) != "ping" {
		return
	}
	_, _ = tlsConn.Write([]byte("pong"))
	var drain [1]byte
	_, _ = reader.Read(drain[:])
}

func testGateway(t *testing.T, nodeAddress string, blockManifest chan struct{}) (*httptest.Server, security.Pin) {
	t.Helper()
	var publicKey string
	var exponent string
	// A test-only RSA public key is generated so the production parser
	// exercises the same password encryption path without using credentials.
	rsaKey, err := rsa.GenerateKey(rand.Reader, 1024)
	if err != nil {
		t.Fatal(err)
	}
	publicKey = strings.ToUpper(rsaKey.PublicKey.N.Text(16))
	exponent = strconv.Itoa(rsaKey.PublicKey.E)
	resource := fmt.Sprintf(`{"code":0,"data":{"appList":{"code":0,"data":{"appInfo":[{"Apps":[{"ID":"school-app","NodeGroupID":"group","AccessModel":"L3VPN","AddressList":[{"Protocol":"tcp","Port":"443","Host":"school.example"}]}]}],"config":{"NodeGroupConf":{"MajorNodeGroup":{"ID":"group"},"NodeGroupList":[{"ID":"group","AddressInfo":[{"Address":%q,"Type":"WAN"}] }]}}}},"sdpPolicy":{"data":{"ClientOption":{"DNSOption":{}}}}}}`, nodeAddress)
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/public/manifest":
			if blockManifest != nil {
				select {
				case blockManifest <- struct{}{}:
				default:
				}
				<-r.Context().Done()
				return
			}
			io.WriteString(w, `{"code":0,"data":{"server":"aTrust/2.4.8","capacities":{"zeroRTT":{"version":"1"}},"options":{"tun0rtt":{"enable":false}}}}`)
		case "/passport/v1/public/authConfig":
			fmt.Fprintf(w, `{"code":0,"data":{"authServerInfoList":[{"loginDomain":"https69956","authType":"auth/psw"}],"isLogin":0,"csrfToken":"csrf","pubKey":%q,"pubKeyExp":%q,"antiReplayRand":"rand"}}`, publicKey, exponent)
		case "/passport/v1/auth/psw":
			io.WriteString(w, `{"code":0,"data":{"ticket":"synthetic-ticket","nextService":"auth/authCheck"}}`)
		case "/controller/v1/public/reportEnv":
			io.WriteString(w, `{"code":0}`)
		case "/passport/v1/auth/authCheck":
			io.WriteString(w, `{"code":0,"data":{}}`)
		case "/passport/v1/user/onlineInfo":
			http.SetCookie(w, &http.Cookie{Name: "sid", Value: "synthetic-sid", Path: "/", Secure: true})
			io.WriteString(w, `{"code":0,"data":{"username":"synthetic-user@https69956"}}`)
		case "/controller/v1/user/clientResource":
			io.WriteString(w, resource)
		default:
			http.NotFound(w, r)
		}
	})
	server := httptest.NewUnstartedServer(handler)
	server.StartTLS()
	return server, testPin(t, server.TLS.Certificates[0])
}

func testConfig(server *httptest.Server, gatewayPin, nodePin security.Pin, dialer transport.Dialer) Config {
	return Config{
		GatewayURL: "https://gateway.test", GatewayPin: gatewayPin, NodePin: nodePin, Underlay: dialer,
		Profile: auth.Profile{PlatformVersion: "test", AppName: "GoldenAgeProTest", AppVersion: "0", Language: "zh-CN"},
		Process: tunnel.Process{Name: "test.process", Path: "/app/test.apk", Description: "Test", Version: "0", Platform: "Android", TrustStatus: "UNVERIFIED"},
		Timeout: 5 * time.Second,
	}
}

func TestConnectComposesAuthNodeTunnelAndLocalProxy(t *testing.T) {
	var nodeCertificate tls.Certificate
	var controlServer *httptest.Server
	var controlPin security.Pin
	var err error
	// Start a provisional TLS server to obtain a test certificate shared with
	// the synthetic node listener; its handler is never invoked.
	provisional := httptest.NewTLSServer(http.NotFoundHandler())
	nodeCertificate = provisional.TLS.Certificates[0]
	provisional.Close()
	node, nodeDone, authenticated := startNode(t, nodeCertificate)
	defer func() {
		node.Close()
		<-nodeDone
	}()
	controlServer, controlPin = testGateway(t, node.Addr().String(), nil)
	defer controlServer.Close()
	dialer := routedDialer{gateway: strings.TrimPrefix(controlServer.URL, "https://")}
	client, err := New(context.Background(), testConfig(controlServer, controlPin, testPin(t, nodeCertificate), dialer))
	if err != nil {
		t.Fatal(err)
	}
	info, err := client.Connect(context.Background(), []byte("test-ticket"))
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	if info.Port < 1 || info.Username != "local" || len(info.Password) != 43 || len(info.Realm) != 53 {
		t.Fatal("local proxy credentials were not produced")
	}
	state, failure := client.Status()
	if state != ProxyReady || failure != "" {
		t.Fatalf("unexpected session state %d/%q", state, failure)
	}
	proxyConn, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(info.Port)), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer proxyConn.Close()
	credentials := base64.StdEncoding.EncodeToString([]byte("local:" + info.Password))
	fmt.Fprintf(proxyConn, "CONNECT school.example:443 HTTP/1.1\r\nHost: school.example:443\r\nProxy-Authorization: Basic %s\r\n\r\n", credentials)
	_ = proxyConn.SetDeadline(time.Now().Add(3 * time.Second))
	reader := bufio.NewReader(proxyConn)
	status, err := reader.ReadString('\n')
	if err != nil || !strings.Contains(status, "200") {
		t.Fatalf("CONNECT did not establish: %q %v", status, err)
	}
	for {
		line, readErr := reader.ReadString('\n')
		if readErr != nil {
			t.Fatal(readErr)
		}
		if line == "\r\n" {
			break
		}
	}
	if _, err := proxyConn.Write([]byte("ping")); err != nil {
		t.Fatal(err)
	}
	pong := make([]byte, 4)
	if _, err := io.ReadFull(reader, pong); err != nil || string(pong) != "pong" {
		t.Fatalf("tunneled bytes failed: %q %v", pong, err)
	}
	if authenticated.Load() != 1 {
		t.Fatalf("expected one authenticated tunnel, got %d", authenticated.Load())
	}
	info, err = client.ProxyInfo()
	if err != nil || info.Port == 0 {
		t.Fatal("ready proxy info unavailable", err)
	}
}

func TestCloseCancelsInFlightConnect(t *testing.T) {
	block := make(chan struct{}, 1)
	server, pin := testGateway(t, "127.0.0.1:1", block)
	defer server.Close()
	dialer := routedDialer{gateway: strings.TrimPrefix(server.URL, "https://")}
	client, err := New(context.Background(), testConfig(server, pin, pin, dialer))
	if err != nil {
		t.Fatal(err)
	}
	connected := make(chan error, 1)
	go func() {
		_, connectErr := client.Connect(context.Background(), []byte("ticket"))
		connected <- connectErr
	}()
	select {
	case <-block:
	case <-time.After(time.Second):
		t.Fatal("connect did not reach the synthetic gateway")
	}
	closed := make(chan struct{})
	go func() {
		client.Close()
		close(closed)
	}()
	select {
	case <-closed:
	case <-time.After(2 * time.Second):
		t.Fatal("Close did not cancel and join Connect")
	}
	select {
	case <-connected:
	case <-time.After(time.Second):
		t.Fatal("Connect did not finish after Close")
	}
	if state, _ := client.Status(); state != Closed {
		t.Fatalf("session did not reach Closed: %d", state)
	}
}

func TestSessionRejectsPlaceholderProcessIdentity(t *testing.T) {
	server, pin := testGateway(t, "127.0.0.1:1", nil)
	defer server.Close()
	dialer := routedDialer{gateway: strings.TrimPrefix(server.URL, "https://")}
	cfg := testConfig(server, pin, pin, dialer)
	cfg.Process.TrustStatus = "TRUSTED"
	if _, err := New(context.Background(), cfg); err == nil {
		t.Fatal("unverified trusted status was accepted")
	}
}
