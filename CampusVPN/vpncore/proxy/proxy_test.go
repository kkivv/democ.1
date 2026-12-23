package proxy

import (
	"bufio"
	"context"
	"encoding/base64"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func credentials() (string, string, string) {
	password := strings.Repeat("p", 43)
	realm := "GoldenAge-" + strings.Repeat("r", 43)
	authorization := "Basic " + base64.StdEncoding.EncodeToString([]byte("local:"+password))
	return password, realm, authorization
}

func proxyClient(t *testing.T, proxy *Proxy) *http.Client {
	t.Helper()
	endpoint, err := url.Parse(fmt.Sprintf("http://127.0.0.1:%d", proxy.Port()))
	if err != nil {
		t.Fatal(err)
	}
	return &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(endpoint)}, Timeout: 2 * time.Second}
}

func TestProxyAuthTargetAndHTTPForward(t *testing.T) {
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Proxy-Authorization") != "" {
			t.Error("proxy credentials forwarded to origin")
		}
		w.Write([]byte("local-origin"))
	}))
	defer origin.Close()
	originURL, _ := url.Parse(origin.URL)
	password, realm, authorization := credentials()
	var dials atomic.Int32
	proxy, err := Start(context.Background(), func(ctx context.Context, network, address string) (net.Conn, error) {
		dials.Add(1)
		return (&net.Dialer{}).DialContext(ctx, network, originURL.Host)
	}, password, realm)
	if err != nil {
		t.Fatal(err)
	}
	defer proxy.Close()
	client := proxyClient(t, proxy)
	request, _ := http.NewRequest(http.MethodGet, "http://example.test/", nil)
	response, err := client.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	if response.StatusCode != http.StatusProxyAuthRequired || response.Header.Get("Proxy-Authenticate") != `Basic realm="`+realm+`"` {
		t.Fatal("proxy challenge missing")
	}
	response.Body.Close()
	if dials.Load() != 0 {
		t.Fatal("unauthorized request reached dialer")
	}
	request, _ = http.NewRequest(http.MethodGet, "http://127.0.0.1/", nil)
	request.Header.Set("Proxy-Authorization", authorization)
	response, err = client.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	if response.StatusCode != http.StatusForbidden || dials.Load() != 0 {
		t.Fatal("loopback target allowed")
	}
	response.Body.Close()
	request, _ = http.NewRequest(http.MethodGet, "http://example.test/", nil)
	request.Header.Set("Proxy-Authorization", authorization)
	response, err = client.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	body, err := io.ReadAll(response.Body)
	response.Body.Close()
	if err != nil || response.StatusCode != http.StatusOK || string(body) != "local-origin" || dials.Load() != 1 {
		t.Fatal("authenticated forward failed")
	}
	client.CloseIdleConnections()
}

func TestProxyConnectAndCancellation(t *testing.T) {
	password, realm, authorization := credentials()
	root, cancel := context.WithCancel(context.Background())
	peerClosed := make(chan struct{})
	proxy, err := Start(root, func(context.Context, string, string) (net.Conn, error) {
		local, peer := net.Pipe()
		go func() {
			defer close(peerClosed)
			defer peer.Close()
			buffer := make([]byte, 4)
			if _, err := io.ReadFull(peer, buffer); err == nil {
				peer.Write([]byte("pong"))
			}
		}()
		return local, nil
	}, password, realm)
	if err != nil {
		t.Fatal(err)
	}
	client, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", proxy.Port()), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	fmt.Fprintf(client, "CONNECT example.test:443 HTTP/1.1\r\nHost: example.test:443\r\nProxy-Authorization: %s\r\n\r\n", authorization)
	client.SetDeadline(time.Now().Add(2 * time.Second))
	reader := bufio.NewReader(client)
	status, err := reader.ReadString('\n')
	if err != nil || !strings.Contains(status, "200") {
		t.Fatal("CONNECT rejected", err)
	}
	for {
		line, err := reader.ReadString('\n')
		if err != nil {
			t.Fatal(err)
		}
		if line == "\r\n" {
			break
		}
	}
	if _, err := client.Write([]byte("ping")); err != nil {
		t.Fatal(err)
	}
	reply := make([]byte, 4)
	if _, err := io.ReadFull(reader, reply); err != nil || string(reply) != "pong" {
		t.Fatal("CONNECT tunnel failed", err)
	}
	cancel()
	proxy.Close()
	client.Close()
	select {
	case <-peerClosed:
	case <-time.After(time.Second):
		t.Fatal("CONNECT peer leaked after cancellation")
	}
}

func TestProxyRejectsInvalidTargetsAndConfig(t *testing.T) {
	for _, target := range []string{"localhost", "127.0.0.1", "::1", "bad host", "-bad.example", "x..example"} {
		if AllowedHost(target) {
			t.Fatalf("unsafe host accepted: %q", target)
		}
	}
	for _, args := range []struct {
		ctx context.Context
		fn  DialFunc
		pw  string
		rm  string
	}{
		{context.Background(), nil, strings.Repeat("p", 43), "GoldenAge-" + strings.Repeat("r", 43)},
		{context.Background(), func(context.Context, string, string) (net.Conn, error) { return nil, nil }, "short", "GoldenAge-" + strings.Repeat("r", 43)},
	} {
		if _, err := Start(args.ctx, args.fn, args.pw, args.rm); err == nil {
			t.Fatal("invalid proxy config accepted")
		}
	}
}
