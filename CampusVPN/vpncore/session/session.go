// Package session composes authentication, resource discovery, node selection,
// the TCP tunnel, and the authenticated loopback proxy into one lifecycle.
package session

import (
	"context"
	"crypto/md5"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"goldenage/x/vpncore/auth"
	"goldenage/x/vpncore/proxy"
	"goldenage/x/vpncore/security"
	"goldenage/x/vpncore/transport"
	"goldenage/x/vpncore/tunnel"
)

const LoginDomain = "https69956"

type State uint8

const (
	Idle State = iota
	Connecting
	ProxyReady
	AdditionalAuth
	Failed
	Closing
	Closed
)

// NodeCache stores optional routing hints for this gateway. The core checks
// every hint against fresh resources and verifies it before selecting a node.
// Load returns a snapshot owned by the caller. Store replaces the snapshot.
type NodeCache interface {
	Load() map[string]string
	Store(map[string]string)
}

type Config struct {
	GatewayURL string
	GatewayPin security.Pin
	NodePin    security.Pin
	Underlay   transport.Dialer
	Profile    auth.Profile
	Process    tunnel.Process
	Timeout    time.Duration
	NodeCache  NodeCache
}

type ProxyInfo struct {
	Port     int
	Username string
	Password string
	Realm    string
}

type Session struct {
	cfg        Config
	ctx        context.Context
	cancel     context.CancelFunc
	mu         sync.Mutex
	state      State
	failure    string
	connectEnd chan struct{}
	tunnel     *tunnel.Tunnel
	proxy      *proxy.Proxy
	proxyInfo  ProxyInfo
	closeOnce  sync.Once
}

func New(parent context.Context, cfg Config) (*Session, error) {
	if parent == nil || cfg.Underlay == nil || cfg.Timeout <= 0 ||
		!validProfile(cfg.Profile) || !validProcess(cfg.Process) {
		return nil, errors.New("VPN_SESSION_CONFIG_INVALID")
	}
	endpoint, err := url.Parse(cfg.GatewayURL)
	if err != nil || endpoint.Scheme != "https" || endpoint.Hostname() == "" || endpoint.User != nil ||
		(endpoint.Path != "" && endpoint.Path != "/") || endpoint.RawQuery != "" || endpoint.Fragment != "" {
		return nil, errors.New("VPN_GATEWAY_INVALID")
	}
	device, err := randomHex(16, false)
	if err != nil {
		return nil, errors.New("VPN_SESSION_RANDOM_FAILED")
	}
	cfg.Profile.MobileID = device
	ctx, cancel := context.WithCancel(parent)
	return &Session{cfg: cfg, ctx: ctx, cancel: cancel, state: Idle}, nil
}

func validProfile(profile auth.Profile) bool {
	return profile.PlatformVersion != "" && profile.AppName != "" && profile.AppVersion != "" &&
		(profile.Language == "zh-CN" || profile.Language == "en-US")
}

func validProcess(process tunnel.Process) bool {
	if process.Name == "" || process.Path == "" || process.Platform == "" || process.TrustStatus == "" ||
		strings.EqualFold(process.TrustStatus, "TRUSTED") {
		return false
	}
	for _, value := range []string{process.DigitalSignature, process.Description, process.Version} {
		if value == "TrustAppClosed" {
			return false
		}
	}
	return true
}

func (s *Session) Connect(request context.Context, ticket []byte) (ProxyInfo, error) {
	if request == nil {
		return ProxyInfo{}, errors.New("VPN_SESSION_CONTEXT_REQUIRED")
	}
	if err := request.Err(); err != nil {
		return ProxyInfo{}, err
	}
	secret := append([]byte(nil), ticket...)
	defer clear(secret)
	if len(secret) == 0 || len(secret) > 8192 || !utf8.Valid(secret) {
		return ProxyInfo{}, errors.New("VPN_TICKET_INVALID")
	}
	for _, value := range secret {
		if value == 0 || value == '\r' || value == '\n' {
			return ProxyInfo{}, errors.New("VPN_TICKET_INVALID")
		}
	}

	s.mu.Lock()
	if s.state != Idle {
		state := s.state
		s.mu.Unlock()
		return ProxyInfo{}, stateError(state)
	}
	s.state = Connecting
	finished := make(chan struct{})
	s.connectEnd = finished
	s.mu.Unlock()
	defer close(finished)

	operation, cancel := context.WithTimeout(s.ctx, s.cfg.Timeout)
	stopRequest := context.AfterFunc(request, cancel)
	defer stopRequest()
	defer cancel()

	control, err := transport.New(transport.Config{
		BaseURL: s.cfg.GatewayURL,
		Pin:     s.cfg.GatewayPin,
		Dial:    s.cfg.Underlay.DialContext,
		Timeout: s.cfg.Timeout,
	})
	if err != nil {
		return s.fail("INIT", err)
	}
	defer control.Close()
	controlSession, err := auth.New(control, operation)
	if err != nil {
		return s.fail("INIT", err)
	}
	defer controlSession.Close()

	username, err := newUsername()
	if err != nil {
		return s.fail("INIT", err)
	}
	var login auth.Result
	defer func() {
		login.Ticket = ""
		for index := range login.Cookies {
			login.Cookies[index].Value = ""
		}
		login.Cookies = nil
	}()
	login, err = controlSession.Login(s.cfg.Profile, auth.Credentials{
		Username: username,
		Ticket:   string(secret),
		DeviceID: s.cfg.Profile.MobileID,
		Domain:   LoginDomain,
	})
	if err != nil {
		stage := "LOGIN"
		if errors.Is(err, auth.ErrAdditionalAuth) {
			stage = "ADDITIONAL_AUTH"
		}
		return s.fail(stage, err)
	}
	resourceData, err := controlSession.Resource()
	if err != nil {
		return s.fail("RESOURCE", err)
	}
	endpoint, _ := url.Parse(s.cfg.GatewayURL)
	plan, err := tunnel.Parse(resourceData, endpoint.Hostname())
	clear(resourceData)
	if err != nil || len(plan.Apps) == 0 || len(plan.Groups) == 0 {
		return s.fail("RESOURCE_PARSE", errors.New("VPN_RESOURCE_INVALID"))
	}
	if err := operation.Err(); err != nil {
		return s.fail("CANCELED", err)
	}

	signingKey, keyErr := randomHex(32, true)
	if keyErr != nil {
		return s.fail("TUNNEL", keyErr)
	}
	connectionID := makeConnectionID(s.cfg.Profile.MobileID)
	activeTunnel, err := tunnel.New(s.ctx, tunnel.Config{
		Plan:         plan,
		Nodes:        make(map[string]string),
		Pin:          s.cfg.NodePin,
		Underlay:     s.cfg.Underlay,
		SignKey:      signingKey,
		Username:     login.Username,
		DeviceID:     s.cfg.Profile.MobileID,
		ConnectionID: connectionID,
		SID:          login.SID,
		ZeroRTT:      login.ZeroRTT,
		Timeout:      s.cfg.Timeout,
		Process:      s.cfg.Process,
	})
	if err != nil {
		return s.fail("TUNNEL", err)
	}
	ready := false
	defer func() {
		if !ready {
			activeTunnel.Close()
		}
	}()
	var hints map[string]string
	if s.cfg.NodeCache != nil {
		hints = s.cfg.NodeCache.Load()
	}
	choices, err := activeTunnel.SelectNodes(operation, hints)
	if err != nil {
		return s.fail("NODES", err)
	}
	if err := operation.Err(); err != nil {
		return s.fail("CANCELED", err)
	}

	password, realm, err := proxyCredentials()
	if err != nil {
		return s.fail("PROXY_RANDOM_FAILED", err)
	}
	activeProxy, err := proxy.Start(s.ctx, activeTunnel.DialWeb, password, realm)
	if err != nil {
		return s.fail("PROXY_START_FAILED", err)
	}
	info := ProxyInfo{Port: activeProxy.Port(), Username: "local", Password: password, Realm: realm}

	s.mu.Lock()
	if s.state == Closing || s.state == Closed || s.ctx.Err() != nil || operation.Err() != nil {
		s.mu.Unlock()
		activeProxy.Close()
		return s.fail("CANCELED", context.Canceled)
	}
	s.tunnel = activeTunnel
	s.proxy = activeProxy
	s.proxyInfo = info
	s.state = ProxyReady
	s.failure = ""
	ready = true
	s.mu.Unlock()
	if s.cfg.NodeCache != nil {
		s.cfg.NodeCache.Store(choices)
	}
	return info, nil
}

func (s *Session) fail(stage string, cause error) (ProxyInfo, error) {
	if errors.Is(cause, context.Canceled) {
		stage = "CANCELED"
	}
	s.mu.Lock()
	if s.state != Closing && s.state != Closed {
		if stage == "ADDITIONAL_AUTH" {
			s.state = AdditionalAuth
		} else {
			s.state = Failed
		}
		s.failure = stage
	}
	s.mu.Unlock()
	return ProxyInfo{}, cause
}

func (s *Session) RefreshNodes(ctx context.Context) error {
	if ctx == nil {
		return errors.New("VPN_SESSION_CONTEXT_REQUIRED")
	}
	s.mu.Lock()
	activeTunnel := s.tunnel
	state := s.state
	s.mu.Unlock()
	if state != ProxyReady || activeTunnel == nil {
		return stateError(state)
	}
	choices, err := activeTunnel.SelectNodes(ctx, nil)
	if err == nil && s.cfg.NodeCache != nil {
		s.cfg.NodeCache.Store(choices)
	}
	return err
}

func (s *Session) ProxyInfo() (ProxyInfo, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.state != ProxyReady || s.proxy == nil || s.ctx.Err() != nil {
		return ProxyInfo{}, stateError(s.state)
	}
	return s.proxyInfo, nil
}

func (s *Session) Status() (State, string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.state, s.failure
}

func (s *Session) Close() {
	s.closeOnce.Do(func() {
		s.mu.Lock()
		if s.state != Closed {
			s.state = Closing
		}
		finished := s.connectEnd
		s.cancel()
		s.mu.Unlock()
		if finished != nil {
			<-finished
		}
		s.mu.Lock()
		activeProxy, activeTunnel := s.proxy, s.tunnel
		s.proxy, s.tunnel = nil, nil
		s.proxyInfo = ProxyInfo{}
		s.mu.Unlock()
		if activeProxy != nil {
			activeProxy.Close()
		}
		if activeTunnel != nil {
			activeTunnel.Close()
		}
		s.mu.Lock()
		s.state = Closed
		s.failure = ""
		s.mu.Unlock()
	})
}

func stateError(state State) error {
	switch state {
	case Connecting:
		return errors.New("VPN_SESSION_CONNECTING")
	case AdditionalAuth:
		return auth.ErrAdditionalAuth
	case Closing, Closed:
		return errors.New("VPN_SESSION_CLOSED")
	case Failed:
		return errors.New("VPN_SESSION_FAILED")
	default:
		return errors.New("VPN_SESSION_NOT_READY")
	}
}

func proxyCredentials() (string, string, error) {
	passwordRaw := make([]byte, 32)
	if _, err := rand.Read(passwordRaw); err != nil {
		return "", "", errors.New("VPN_SESSION_RANDOM_FAILED")
	}
	password := base64.RawURLEncoding.EncodeToString(passwordRaw)
	clear(passwordRaw)
	realmRaw := make([]byte, 32)
	if _, err := rand.Read(realmRaw); err != nil {
		return "", "", errors.New("VPN_SESSION_RANDOM_FAILED")
	}
	realm := "GoldenAge-" + base64.RawURLEncoding.EncodeToString(realmRaw)
	clear(realmRaw)
	return password, realm, nil
}

func randomHex(size int, upper bool) (string, error) {
	value := make([]byte, size)
	if _, err := rand.Read(value); err != nil {
		return "", err
	}
	result := hex.EncodeToString(value)
	clear(value)
	if upper {
		result = strings.ToUpper(result)
	}
	return result, nil
}

func newUsername() (string, error) {
	const alphabet = "0123456789abcdefghijklmnopqrstuvwxyz"
	random := make([]byte, 8)
	for index := range random {
		var value [1]byte
		for {
			if _, err := rand.Read(value[:]); err != nil {
				clear(random)
				return "", err
			}
			if value[0] < 252 {
				random[index] = alphabet[int(value[0])%len(alphabet)]
				break
			}
		}
	}
	name := strconv.FormatInt(time.Now().UnixMilli(), 36) + string(random)
	clear(random)
	return name, nil
}

func makeConnectionID(deviceID string) string {
	digest := md5.Sum([]byte(deviceID))
	return strings.ToUpper(hex.EncodeToString(digest[:])) + "-" + strconv.FormatInt(time.Now().UnixMicro(), 10)
}
