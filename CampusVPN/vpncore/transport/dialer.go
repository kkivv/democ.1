package transport

import (
	"context"
	"errors"
	"net"
	"sync"
	"time"
)

// DirectDialer is a platform-neutral underlay dialer. ExcludeIP records the
// virtual address so future platform adapters can prevent routing loops.
type DirectDialer struct {
	mu       sync.RWMutex
	excluded map[string]struct{}
	timeout  time.Duration
}

func NewDirectDialer() *DirectDialer {
	return &DirectDialer{excluded: make(map[string]struct{}), timeout: 15 * time.Second}
}
func (d *DirectDialer) ExcludeIP(ip net.IP) {
	if ip == nil {
		return
	}
	d.mu.Lock()
	d.excluded[ip.String()] = struct{}{}
	d.mu.Unlock()
}
func (d *DirectDialer) DialContext(ctx context.Context, network, address string) (net.Conn, error) {
	host, port, err := net.SplitHostPort(address)
	if err != nil || host == "" || port == "" {
		return nil, errors.New("DIAL_ADDRESS_INVALID")
	}
	d.mu.RLock()
	_, blocked := d.excluded[host]
	d.mu.RUnlock()
	if blocked {
		return nil, errors.New("DIAL_LOOP_DENIED")
	}
	return (&net.Dialer{Timeout: d.timeout, KeepAlive: 30 * time.Second}).DialContext(ctx, network, address)
}
