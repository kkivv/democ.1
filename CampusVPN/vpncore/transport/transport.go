// Package transport owns the HTTPS transport used by the control plane.
package transport

import (
	"context"
	"crypto/tls"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"strings"
	"sync"
	"time"

	"goldenage/x/vpncore/security"
)

type DialContextFunc func(context.Context, string, string) (net.Conn, error)
type Dialer interface {
	DialContext(context.Context, string, string) (net.Conn, error)
	ExcludeIP(net.IP)
}

type Config struct {
	BaseURL string
	Pin     security.Pin
	Dial    DialContextFunc
	Timeout time.Duration
}

type Client struct {
	HTTP    *http.Client
	BaseURL string
	ctx     context.Context
	cancel  context.CancelFunc
}

type cancelBody struct {
	io.ReadCloser
	cancel context.CancelFunc
	stop   func() bool
	once   sync.Once
}

func (b *cancelBody) Close() error {
	err := b.ReadCloser.Close()
	b.once.Do(func() { b.stop(); b.cancel() })
	return err
}

type cancelTransport struct {
	ctx  context.Context
	base http.RoundTripper
	host string
}

func (t *cancelTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	if req.URL.Scheme != "https" || !strings.EqualFold(req.URL.Host, t.host) || req.URL.User != nil ||
		(req.Host != "" && !strings.EqualFold(req.Host, t.host)) {
		return nil, errors.New("TRANSPORT_ORIGIN_DENIED")
	}
	ctx, cancel := context.WithCancel(req.Context())
	stop := context.AfterFunc(t.ctx, cancel)
	if t.ctx.Err() != nil {
		cancel()
	}
	resp, err := t.base.RoundTrip(req.Clone(ctx))
	if err != nil {
		stop()
		cancel()
		return nil, err
	}
	resp.Body = &cancelBody{ReadCloser: resp.Body, cancel: cancel, stop: stop}
	return resp, nil
}
func (t *cancelTransport) CloseIdleConnections() {
	if c, ok := t.base.(interface{ CloseIdleConnections() }); ok {
		c.CloseIdleConnections()
	}
}

func New(cfg Config) (*Client, error) {
	baseURL, err := url.Parse(cfg.BaseURL)
	if err != nil || cfg.Timeout <= 0 || baseURL.Scheme != "https" || baseURL.Hostname() == "" ||
		baseURL.User != nil || (baseURL.Path != "" && baseURL.Path != "/") || baseURL.RawPath != "" ||
		baseURL.RawQuery != "" || baseURL.ForceQuery || baseURL.Fragment != "" || strings.Contains(cfg.BaseURL, "#") {
		return nil, errors.New("TRANSPORT_CONFIG_INVALID")
	}
	tlsConfig := cfg.Pin.Apply(&tls.Config{MinVersion: tls.VersionTLS12, ServerName: baseURL.Hostname()})
	base := &http.Transport{TLSClientConfig: tlsConfig, Proxy: nil, DialContext: cfg.Dial, ForceAttemptHTTP2: true}
	jar, err := cookiejar.New(nil)
	if err != nil {
		return nil, errors.New("TRANSPORT_COOKIE_FAILED")
	}
	ctx, cancel := context.WithCancel(context.Background())
	httpClient := &http.Client{Transport: &cancelTransport{ctx: ctx, base: base, host: baseURL.Host}, Jar: jar, Timeout: cfg.Timeout,
		CheckRedirect: func(*http.Request, []*http.Request) error { return errors.New("REDIRECT_DENIED") }}
	return &Client{HTTP: httpClient, BaseURL: "https://" + baseURL.Host, ctx: ctx, cancel: cancel}, nil
}

func (c *Client) Close() {
	if c != nil {
		c.cancel()
		c.HTTP.CloseIdleConnections()
	}
}
func (c *Client) Context() context.Context { return c.ctx }
