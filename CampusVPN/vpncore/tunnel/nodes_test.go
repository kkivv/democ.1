package tunnel

import (
	"context"
	"crypto/tls"
	"net"
	"sync/atomic"
	"testing"
	"time"

	"goldenage/x/vpncore/security"
	"goldenage/x/vpncore/transport"
)

func startProbeListener(t testing.TB, certificate tls.Certificate) (net.Listener, <-chan struct{}) {
	t.Helper()
	listener, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{certificate}})
	if err != nil {
		t.Fatal(err)
	}
	closed := make(chan struct{})
	go func() {
		defer close(closed)
		for {
			conn, acceptErr := listener.Accept()
			if acceptErr != nil {
				return
			}
			go func() {
				defer conn.Close()
				if tlsConn, ok := conn.(*tls.Conn); ok {
					_ = tlsConn.Handshake()
				}
			}()
		}
	}()
	return listener, closed
}

type addressDialer struct{}

func (addressDialer) DialContext(ctx context.Context, network, address string) (net.Conn, error) {
	return (&net.Dialer{}).DialContext(ctx, network, address)
}

func (addressDialer) ExcludeIP(net.IP) {}

const stalledNode = "127.0.0.1:2"

type probeDialer struct {
	addressDialer
	stalled atomic.Int32
	working atomic.Int32
}

func (d *probeDialer) DialContext(ctx context.Context, network, address string) (net.Conn, error) {
	if address == stalledNode {
		d.stalled.Add(1)
		<-ctx.Done()
		return nil, ctx.Err()
	}
	d.working.Add(1)
	return d.addressDialer.DialContext(ctx, network, address)
}

func probeConfig(certificatePin security.Pin, dialer transport.Dialer, groups ...NodeGroup) Config {
	return Config{
		Plan: Plan{Groups: groups, MajorGroup: groups[0].ID},
		Pin:  certificatePin, Underlay: dialer, SignKey: "test", SID: "test", Timeout: 5 * time.Second,
		Process: Process{Name: "test", Path: "/app/test", Platform: "Android", TrustStatus: "UNKNOWN"},
	}
}

func BenchmarkRefreshNodesCold(b *testing.B) {
	benchmarkSelectNodes(b, false)
}

func BenchmarkSelectNodesWithHint(b *testing.B) {
	benchmarkSelectNodes(b, true)
}

func benchmarkSelectNodes(b *testing.B, warm bool) {
	b.Helper()
	certificate, pin := fixture(b)
	listener, done := startProbeListener(b, certificate)
	defer func() {
		listener.Close()
		<-done
	}()
	var dialer probeDialer
	address := listener.Addr().String()
	cfg := probeConfig(pin, &dialer, NodeGroup{ID: "test", WAN: []string{stalledNode, address}})
	var hints map[string]string
	if warm {
		hints = map[string]string{"test": address}
	}
	b.ResetTimer()
	for range b.N {
		tunnel, err := New(context.Background(), cfg)
		if err != nil {
			b.Fatal(err)
		}
		_, err = tunnel.SelectNodes(context.Background(), hints)
		tunnel.Close()
		if err != nil {
			b.Fatal(err)
		}
	}
	b.ReportMetric(float64(dialer.working.Load())/float64(b.N), "available-dials/op")
	b.ReportMetric(float64(dialer.stalled.Load())/float64(b.N), "stalled-dials/op")
}

func TestSelectNodesRechecksCachedAddress(t *testing.T) {
	certificate, pin := fixture(t)
	listener, done := startProbeListener(t, certificate)
	defer func() {
		listener.Close()
		<-done
	}()
	address := listener.Addr().String()
	for _, test := range []struct {
		name   string
		group  NodeGroup
		hint   string
		dials  int32
		stalls int32
	}{
		{"warm WAN", NodeGroup{ID: "test", WAN: []string{stalledNode, address}}, address, 1, 0},
		{"removed", NodeGroup{ID: "test", WAN: []string{address}}, stalledNode, 1, 0},
		{"unreachable", NodeGroup{ID: "test", WAN: []string{stalledNode, address}}, stalledNode, 1, 2},
		{"LAN only", NodeGroup{ID: "test", LAN: []string{address}}, address, 1, 0},
		{"LAN fallback", NodeGroup{ID: "test", WAN: []string{stalledNode}, LAN: []string{address}}, address, 1, 1},
	} {
		t.Run(test.name, func(t *testing.T) {
			var dialer probeDialer
			tunnel, err := New(context.Background(), probeConfig(pin, &dialer, test.group))
			if err != nil {
				t.Fatal(err)
			}
			defer tunnel.Close()
			choices, err := tunnel.SelectNodes(context.Background(), map[string]string{"test": test.hint})
			if err != nil || choices["test"] != address {
				t.Fatalf("choices=%v, err=%v", choices, err)
			}
			if working, stalled := dialer.working.Load(), dialer.stalled.Load(); working != test.dials || stalled != test.stalls {
				t.Fatalf("dials=%d, stalled=%d", working, stalled)
			}
		})
	}
}

func TestSelectNodesRejectsCachedAddressWithWrongPin(t *testing.T) {
	certificate, _ := fixture(t)
	_, wrongPin := fixture(t)
	listener, done := startProbeListener(t, certificate)
	defer func() {
		listener.Close()
		<-done
	}()
	address := listener.Addr().String()
	tunnel, err := New(context.Background(), probeConfig(wrongPin, addressDialer{}, NodeGroup{ID: "test", WAN: []string{address}}))
	if err != nil {
		t.Fatal(err)
	}
	defer tunnel.Close()
	if _, err := tunnel.SelectNodes(context.Background(), map[string]string{"test": address}); err == nil || tunnel.node("test") != "" {
		t.Fatalf("unverified node was accepted: %v", err)
	}
}

func TestSelectNodesContinuesBeyondFirstBatch(t *testing.T) {
	certificate, pin := fixture(t)
	listener, done := startProbeListener(t, certificate)
	defer func() {
		listener.Close()
		<-done
	}()
	address := listener.Addr().String()
	var dialer probeDialer
	group := NodeGroup{ID: "test", WAN: []string{stalledNode, stalledNode, stalledNode, stalledNode, address}}
	tunnel, err := New(context.Background(), probeConfig(pin, &dialer, group))
	if err != nil {
		t.Fatal(err)
	}
	defer tunnel.Close()
	choices, err := tunnel.SelectNodes(context.Background(), nil)
	if err != nil || choices["test"] != address || dialer.working.Load() != 1 {
		t.Fatalf("choices=%v, err=%v, successful candidate dials=%d", choices, err, dialer.working.Load())
	}
}

func TestRefreshNodesPrefersWANAndRetainsFailedGroup(t *testing.T) {
	certificate, pin := fixture(t)
	wan, wanDone := startProbeListener(t, certificate)
	defer func() {
		wan.Close()
		<-wanDone
	}()
	lan, lanDone := startProbeListener(t, certificate)
	defer func() {
		lan.Close()
		<-lanDone
	}()

	plan := Plan{
		Apps: []App{{ID: "school-app", NodeGroup: "wan-group", Addresses: []Address{{Host: "school.example", PortMin: 443, PortMax: 443, Protocol: "tcp"}}}},
		Groups: []NodeGroup{
			{ID: "wan-group", WAN: []string{wan.Addr().String()}, LAN: []string{lan.Addr().String()}},
			{ID: "retained-group", WAN: []string{"127.0.0.1:1"}},
		},
		MajorGroup: "wan-group",
	}
	tunnel, err := New(context.Background(), Config{
		Plan: plan, Nodes: map[string]string{"wan-group": "127.0.0.1:9", "retained-group": "127.0.0.1:10"},
		Pin: pin, Underlay: addressDialer{}, SignKey: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
		Username: "test", DeviceID: "test", ConnectionID: "test", SID: "test", Timeout: 3 * time.Second,
		Process: Process{Name: "test", Path: "/app/test", Platform: "Android", TrustStatus: "UNKNOWN"},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer tunnel.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	if err := tunnel.RefreshNodes(ctx); err != nil {
		t.Fatal(err)
	}
	if got := tunnel.node("wan-group"); got != wan.Addr().String() {
		t.Fatalf("WAN node was not selected: %q", got)
	}
	if got := tunnel.node("retained-group"); got != "127.0.0.1:10" {
		t.Fatalf("failed group lost previous node: %q", got)
	}
}

func TestPublicUnderlayIPRejectsPrivateAndSpecialRanges(t *testing.T) {
	for _, address := range []string{
		"10.1.2.3", "172.16.2.3", "192.168.1.20", "100.64.1.2", "198.18.0.1",
		"192.0.2.1", "203.0.113.4", "127.0.0.1", "169.254.1.1", "::1", "fc00::1", "fe80::1", "2001:db8::1",
	} {
		if publicUnderlayIP(net.ParseIP(address)) {
			t.Errorf("non-public address allowed for direct egress: %s", address)
		}
	}
	for _, address := range []string{"8.8.8.8", "2606:4700:4700::1111"} {
		if !publicUnderlayIP(net.ParseIP(address)) {
			t.Errorf("public address rejected for direct egress: %s", address)
		}
	}
}
