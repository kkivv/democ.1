// Package proxy adapts a TCP dialer to a loopback HTTP and CONNECT proxy.
package proxy

import (
	"context"
	"crypto/subtle"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"strings"
	"sync"
	"time"
)

type DialFunc func(context.Context, string, string) (net.Conn, error)

type Proxy struct {
	server    *http.Server
	listener  net.Listener
	transport *http.Transport
	cancel    context.CancelFunc
	done      chan struct{}
	once      sync.Once
	mu        sync.Mutex
	stopping  bool
	handlers  sync.WaitGroup
	slots     chan struct{}
}

type limitedListener struct {
	net.Listener
	slots chan struct{}
}

func (l limitedListener) Accept() (net.Conn, error) {
	for {
		conn, err := l.Listener.Accept()
		if err != nil {
			return nil, err
		}
		select {
		case l.slots <- struct{}{}:
			return &limitedConn{Conn: conn, slots: l.slots}, nil
		default:
			conn.Close()
		}
	}
}

type limitedConn struct {
	net.Conn
	slots chan struct{}
	once  sync.Once
}

func (c *limitedConn) Close() error {
	err := c.Conn.Close()
	c.once.Do(func() { <-c.slots })
	return err
}

func Start(parent context.Context, dial DialFunc, password, realm string) (*Proxy, error) {
	if parent == nil || dial == nil || len(password) != 43 || len(realm) != 53 ||
		!strings.HasPrefix(realm, "GoldenAge-") || !safeToken(password) || !safeToken(realm) {
		return nil, errors.New("PROXY_CONFIG_INVALID")
	}
	if err := parent.Err(); err != nil {
		return nil, err
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return nil, errors.New("PROXY_LISTEN_FAILED")
	}
	ctx, cancel := context.WithCancel(parent)
	p := &Proxy{listener: listener, cancel: cancel, done: make(chan struct{}), slots: make(chan struct{}, 32)}
	p.transport = &http.Transport{
		DialContext: dial, DisableCompression: true, MaxIdleConns: 16, MaxIdleConnsPerHost: 4,
		IdleConnTimeout: 30 * time.Second, ResponseHeaderTimeout: 30 * time.Second,
	}
	forward := &httputil.ReverseProxy{
		Transport: p.transport, Rewrite: func(*httputil.ProxyRequest) {},
		ErrorLog: log.New(io.Discard, "", 0),
		ModifyResponse: func(r *http.Response) error {
			r.Header.Del("Proxy-Authenticate")
			r.Header.Del("Proxy-Authorization")
			return nil
		},
	}
	p.server = &http.Server{
		BaseContext:       func(net.Listener) context.Context { return ctx },
		ReadHeaderTimeout: 5 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16 << 10,
		ErrorLog: log.New(io.Discard, "", 0),
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			p.mu.Lock()
			if p.stopping {
				p.mu.Unlock()
				return
			}
			p.handlers.Add(1)
			p.mu.Unlock()
			defer p.handlers.Done()
			user, provided, ok := (&http.Request{Header: http.Header{"Authorization": r.Header.Values("Proxy-Authorization")}}).BasicAuth()
			if !ok || len(r.Header.Values("Proxy-Authorization")) != 1 || user != "local" ||
				subtle.ConstantTimeCompare([]byte(provided), []byte(password)) != 1 {
				w.Header().Set("Proxy-Authenticate", `Basic realm="`+realm+`"`)
				w.Header().Set("Connection", "close")
				w.WriteHeader(http.StatusProxyAuthRequired)
				return
			}
			r.Header.Del("Proxy-Authorization")
			if r.Method == http.MethodConnect {
				addr, valid := target(r.URL.Host, "443")
				if !valid || r.URL.Host != r.Host || r.URL.User != nil || r.URL.Path != "" || r.URL.RawQuery != "" || r.URL.ForceQuery || r.ContentLength != 0 || len(r.TransferEncoding) != 0 {
					w.WriteHeader(http.StatusForbidden)
					return
				}
				connect(ctx, r.Context(), w, r, addr, dial)
				return
			}
			_, valid := target(r.URL.Host, "80")
			if !valid || r.URL.Scheme != "http" || r.URL.Host != r.Host || r.URL.User != nil ||
				r.URL.Fragment != "" || r.Header.Get("Upgrade") != "" {
				w.WriteHeader(http.StatusForbidden)
				return
			}
			forward.ServeHTTP(w, r)
		}),
	}
	go func() {
		defer close(p.done)
		_ = p.server.Serve(limitedListener{Listener: listener, slots: p.slots})
	}()
	go func() {
		select {
		case <-ctx.Done():
			p.Close()
		case <-p.done:
		}
	}()
	return p, nil
}

func (p *Proxy) Port() int { return p.listener.Addr().(*net.TCPAddr).Port }

func (p *Proxy) Close() {
	p.once.Do(func() {
		p.mu.Lock()
		p.stopping = true
		p.mu.Unlock()
		p.cancel()
		p.listener.Close()
		p.server.Close()
		p.handlers.Wait()
		p.transport.CloseIdleConnections()
		<-p.done
	})
}

func connect(session, request context.Context, w http.ResponseWriter, r *http.Request, address string, dial DialFunc) {
	out, err := dial(r.Context(), "tcp", address)
	if err != nil {
		w.WriteHeader(http.StatusBadGateway)
		return
	}
	defer out.Close()
	in, buf, err := http.NewResponseController(w).Hijack()
	if err != nil {
		return
	}
	defer in.Close()
	closeTunnel := func() {
		in.Close()
		out.Close()
	}
	stopSession := context.AfterFunc(session, closeTunnel)
	stopRequest := context.AfterFunc(request, closeTunnel)
	defer stopSession()
	defer stopRequest()
	in.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := buf.WriteString("HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil || buf.Flush() != nil {
		return
	}
	in.SetDeadline(time.Time{})
	finished := make(chan struct{})
	go func() {
		defer close(finished)
		if _, err := io.Copy(out, buf); err != nil {
			closeTunnel()
			return
		}
		if half, ok := out.(interface{ CloseWrite() error }); ok {
			half.CloseWrite()
		} else {
			out.Close()
		}
	}()
	_, _ = io.Copy(in, out)
	in.Close()
	out.Close()
	<-finished
}

func target(authority, requiredPort string) (string, bool) {
	host, port, err := net.SplitHostPort(authority)
	if err != nil {
		if requiredPort != "80" || strings.ContainsAny(authority, ":[]") {
			return "", false
		}
		host, port = authority, "80"
	}
	if port != requiredPort || !AllowedHost(host) {
		return "", false
	}
	return net.JoinHostPort(host, port), true
}

func AllowedHost(host string) bool {
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	if ip := net.ParseIP(host); ip != nil {
		return ip.IsGlobalUnicast() && !ip.IsLoopback()
	}
	if host == "" || host == "localhost" || strings.HasSuffix(host, ".localhost") || len(host) > 253 {
		return false
	}
	for _, label := range strings.Split(host, ".") {
		if label == "" || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return false
		}
		for _, c := range label {
			if c != '-' && (c < 'a' || c > 'z') && (c < '0' || c > '9') {
				return false
			}
		}
	}
	return true
}

func safeToken(s string) bool {
	for _, c := range s {
		if c != '-' && c != '_' && (c < 'a' || c > 'z') && (c < 'A' || c > 'Z') && (c < '0' || c > '9') {
			return false
		}
	}
	return true
}
