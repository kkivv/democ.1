package main

import (
	"context"
	"encoding/json"
	"errors"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	coreauth "goldenage/x/vpncore/auth"
	"goldenage/x/vpncore/security"
	core "goldenage/x/vpncore/session"
	"goldenage/x/vpncore/transport"
	"goldenage/x/vpncore/tunnel"
)

const (
	stateIdle = iota
	stateConnecting
	stateReady
	stateClosing
	stateClosed
	stateFailed
	stateInvalid
	stateAdditionalAuth
	stateProxyReady
)

type profilePayload struct {
	PlatformVersion string         `json:"platformVersion"`
	AppName         string         `json:"appName"`
	AppVersion      string         `json:"appVersion"`
	Language        string         `json:"language"`
	PinnedSPKI      string         `json:"pinnedSpki"`
	NodeSPKI        string         `json:"nodeSpki"`
	NodeCacheDir    string         `json:"nodeCacheDir"`
	Process         tunnel.Process `json:"process"`
}

type nativeSession struct {
	mu        sync.Mutex
	ctx       context.Context
	cancel    context.CancelFunc
	state     int
	failure   string
	profile   *profilePayload
	active    *core.Session
	connect   chan struct{}
	done      chan struct{}
	closeOnce sync.Once
}

var registry = struct {
	sync.Mutex
	next  uint64
	items map[uint64]*nativeSession
}{items: make(map[uint64]*nativeSession)}

func newNativeSession() uint64 {
	ctx, cancel := context.WithCancel(context.Background())
	s := &nativeSession{ctx: ctx, cancel: cancel, state: stateIdle, done: make(chan struct{})}
	registry.Lock()
	defer registry.Unlock()
	if len(registry.items) >= 8 || registry.next == 1<<63-1 {
		cancel()
		return 0
	}
	registry.next++
	registry.items[registry.next] = s
	return registry.next
}

func lookup(id uint64) *nativeSession {
	registry.Lock()
	defer registry.Unlock()
	return registry.items[id]
}

func parseProfile(data []byte) (*profilePayload, error) {
	if len(data) == 0 || len(data) > 2048 || !utf8.Valid(data) {
		return nil, errors.New("PROFILE_INVALID")
	}
	var payload profilePayload
	if json.Unmarshal(data, &payload) != nil || payload.PlatformVersion == "" || payload.AppName == "" || payload.AppVersion == "" ||
		(payload.Language != "zh-CN" && payload.Language != "en-US") {
		return nil, errors.New("PROFILE_INVALID")
	}
	if payload.Process.Name == "" || payload.Process.Path == "" || payload.Process.Platform == "" || payload.Process.TrustStatus == "" {
		return nil, errors.New("PROCESS_INVALID")
	}
	if _, err := security.ParsePin(payload.PinnedSPKI); err != nil {
		return nil, errors.New("PROFILE_INVALID")
	}
	if _, err := security.ParsePin(payload.NodeSPKI); err != nil {
		return nil, errors.New("PROFILE_INVALID")
	}
	if strings.EqualFold(payload.Process.TrustStatus, "TRUSTED") {
		return nil, errors.New("PROCESS_INVALID")
	}
	for _, value := range []string{payload.Process.DigitalSignature, payload.Process.Description, payload.Process.Version} {
		if value == "TrustAppClosed" {
			return nil, errors.New("PROCESS_INVALID")
		}
	}
	return &payload, nil
}

func setNativeProfile(id uint64, data []byte) int {
	s := lookup(id)
	if s == nil {
		return stateInvalid
	}
	payload, err := parseProfile(data)
	if err != nil {
		return stateInvalid
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.state != stateIdle {
		return s.state
	}
	s.profile = payload
	return stateIdle
}

func connectNative(id uint64, ticket []byte) int {
	s := lookup(id)
	if s == nil {
		return stateInvalid
	}
	if len(ticket) == 0 || len(ticket) > 8192 || !utf8.Valid(ticket) {
		return stateInvalid
	}
	for _, value := range ticket {
		if value == 0 || value == '\r' || value == '\n' {
			return stateInvalid
		}
	}
	s.mu.Lock()
	if s.state != stateIdle {
		state := s.state
		s.mu.Unlock()
		return state
	}
	if s.profile == nil {
		s.mu.Unlock()
		return stateInvalid
	}
	s.state = stateConnecting
	s.connect = make(chan struct{})
	connectDone := s.connect
	profile := *s.profile
	s.mu.Unlock()
	defer close(connectDone)

	gatewayPin, _ := security.ParsePin(profile.PinnedSPKI)
	nodePin, _ := security.ParsePin(profile.NodeSPKI)
	dialer := transport.NewDirectDialer()
	cfg := core.Config{
		GatewayURL: "https://zt.jhc.cn:8443",
		GatewayPin: gatewayPin,
		NodePin:    nodePin,
		Underlay:   dialer,
		Profile:    coreauth.Profile{PlatformVersion: profile.PlatformVersion, AppName: profile.AppName, AppVersion: profile.AppVersion, Language: profile.Language},
		Process:    profile.Process,
		Timeout:    25 * time.Second,
	}
	if cache := newNodeCache(profile.NodeCacheDir); cache != nil {
		cfg.NodeCache = cache
	}
	active, err := core.New(s.ctx, cfg)
	if err == nil {
		s.mu.Lock()
		if s.state == stateClosing || s.state == stateClosed {
			s.mu.Unlock()
			active.Close()
			return stateClosing
		}
		s.active = active
		s.mu.Unlock()
		_, err = active.Connect(s.ctx, ticket)
	}
	failure := "PROFILE"
	if err != nil && active != nil {
		_, failure = active.Status()
		active.Close()
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.state == stateClosing || s.state == stateClosed {
		return stateClosing
	}
	if err == nil {
		s.state = stateProxyReady
		s.failure = ""
		return stateProxyReady
	}
	if errors.Is(err, coreauth.ErrAdditionalAuth) {
		s.state = stateAdditionalAuth
		s.failure = "ADDITIONAL_AUTH"
		return stateAdditionalAuth
	}
	s.state = stateFailed
	s.failure = failure
	return stateFailed
}

func closeNative(id uint64) int {
	s := lookup(id)
	if s == nil {
		return stateInvalid
	}
	s.closeOnce.Do(func() {
		s.mu.Lock()
		s.state = stateClosing
		active, connectDone := s.active, s.connect
		s.cancel()
		s.mu.Unlock()
		go func() {
			if active != nil {
				active.Close()
			}
			if connectDone != nil {
				<-connectDone
			}
			s.mu.Lock()
			s.active = nil
			s.profile = nil
			s.state = stateClosed
			s.failure = ""
			s.mu.Unlock()
			close(s.done)
		}()
	})
	s.mu.Lock()
	state := s.state
	s.mu.Unlock()
	return state
}

func releaseNative(id uint64) int {
	s := lookup(id)
	if s == nil {
		return stateInvalid
	}
	closeNative(id)
	<-s.done
	registry.Lock()
	delete(registry.items, id)
	registry.Unlock()
	return stateClosed
}

func refreshNative(id uint64) int {
	s := lookup(id)
	if s == nil {
		return stateInvalid
	}
	s.mu.Lock()
	active, state := s.active, s.state
	s.mu.Unlock()
	if active == nil || state != stateProxyReady {
		return state
	}
	go func() { _ = active.RefreshNodes(s.ctx) }()
	return state
}

func statusNative(id uint64) int {
	s := lookup(id)
	if s == nil {
		return stateInvalid
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.state
}

func failureNative(id uint64) string {
	s := lookup(id)
	if s == nil {
		return ""
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.failure
}

func proxyNative(id uint64) (string, bool) {
	s := lookup(id)
	if s == nil {
		return "", false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.active == nil || s.state != stateProxyReady {
		return "", false
	}
	info, err := s.active.ProxyInfo()
	if err != nil {
		return "", false
	}
	return strconv.Itoa(info.Port) + "\n" + info.Username + "\n" + info.Password + "\n" + info.Realm, true
}

func main() {}
