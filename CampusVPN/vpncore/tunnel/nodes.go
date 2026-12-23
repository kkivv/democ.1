package tunnel

import (
	"context"
	"crypto/tls"
	"errors"
	"maps"
	"net"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

func validNode(address string) bool {
	host, port, err := net.SplitHostPort(address)
	n, numberErr := strconv.Atoi(port)
	return err == nil && (net.ParseIP(host) != nil || (host != "" && normalizeDomain(host) == host &&
		!strings.ContainsAny(host, "*%"))) && numberErr == nil && n > 0 && n <= 65535
}

// RefreshNodes updates the preferred node of each group using bounded TLS
// probes. If a group has no successful probe, its previous choice is retained.
func (t *Tunnel) RefreshNodes(request context.Context) error {
	_, err := t.SelectNodes(request, nil)
	return err
}

// SelectNodes returns the choices verified during this selection. Preferred
// addresses must occur in the current resource plan and pass a fresh TLS probe.
func (t *Tunnel) SelectNodes(request context.Context, preferred map[string]string) (map[string]string, error) {
	if request == nil {
		return nil, errors.New("TUNNEL_CONTEXT_REQUIRED")
	}
	t.mu.Lock()
	if err := t.ctx.Err(); err != nil {
		t.mu.Unlock()
		return nil, err
	}
	if t.refreshing {
		t.mu.Unlock()
		return nil, errors.New("TUNNEL_PROBE_IN_PROGRESS")
	}
	t.refreshing = true
	t.wg.Add(1)
	t.mu.Unlock()
	defer func() {
		t.mu.Lock()
		t.refreshing = false
		t.mu.Unlock()
		t.wg.Done()
	}()
	ctx, cancel := context.WithTimeout(request, t.cfg.Timeout)
	defer cancel()
	stop := context.AfterFunc(t.ctx, cancel)
	defer stop()

	best := make(map[string]string)
	if len(preferred) != 0 {
		fast, stop := context.WithTimeout(ctx, 450*time.Millisecond)
		t.probeGroups(fast, best, 450*time.Millisecond, func(group NodeGroup) []string {
			candidates := group.WAN
			if len(candidates) == 0 {
				candidates = group.LAN
			}
			if node := preferred[group.ID]; slices.Contains(candidates, node) {
				return []string{node}
			}
			return nil
		})
		stop()
	}
	for _, addresses := range []func(NodeGroup) []string{wanNodes, lanNodes} {
		t.probeGroups(ctx, best, time.Second, addresses)
	}
	// A slow connection can still succeed on a second pass if its group
	// found no usable node in the short windows.
	retry, stopRetry := context.WithTimeout(ctx, 5*time.Second)
	defer stopRetry()
	for _, addresses := range []func(NodeGroup) []string{wanNodes, lanNodes} {
		if len(best) == len(t.cfg.Plan.Groups) || retry.Err() != nil {
			break
		}
		phase, stop := context.WithTimeout(retry, 2500*time.Millisecond)
		t.probeGroups(phase, best, 2*time.Second, addresses)
		stop()
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	if err := request.Err(); err != nil {
		return nil, err
	}
	if err := t.ctx.Err(); err != nil {
		return nil, err
	}
	maps.Copy(t.cfg.Nodes, best)
	if len(best) == 0 {
		return nil, errors.New("TUNNEL_NODE_UNAVAILABLE")
	}
	return best, nil
}

func wanNodes(group NodeGroup) []string { return group.WAN }
func lanNodes(group NodeGroup) []string { return group.LAN }

func (t *Tunnel) probeGroups(ctx context.Context, best map[string]string, timeout time.Duration, addressesFor func(NodeGroup) []string) {
	type search struct {
		id        string
		addresses []string
		ctx       context.Context
		cancel    context.CancelFunc
		found     sync.Once
		node      string
	}
	type probe struct {
		group   *search
		address string
	}
	var pending []search
	for _, group := range t.cfg.Plan.Groups {
		if _, found := best[group.ID]; found {
			continue
		}
		addresses := addressesFor(group)
		if len(addresses) == 0 {
			continue
		}
		groupCtx, cancel := context.WithCancel(ctx)
		pending = append(pending, search{id: group.ID, addresses: addresses, ctx: groupCtx, cancel: cancel})
	}
	if len(pending) == 0 {
		return
	}

	var workers sync.WaitGroup
	jobs := make(chan probe)
	for range 4 {
		workers.Add(1)
		go func() {
			defer workers.Done()
			for job := range jobs {
				if job.group.ctx.Err() != nil {
					continue
				}
				attempt, cancel := context.WithTimeout(job.group.ctx, timeout)
				conn, err := t.nodeTLS(attempt, job.address)
				cancel()
				if err == nil {
					conn.NetConn().Close()
					job.group.found.Do(func() {
						job.group.node = job.address
						job.group.cancel()
					})
				}
			}
		}()
	}
	active := make([]*search, len(pending))
	for i := range pending {
		active[i] = &pending[i]
	}
dispatch:
	// Start each group's first candidate before moving to the next address.
	for index := 0; len(active) > 0; index++ {
		next := active[:0]
		for _, group := range active {
			if ctx.Err() != nil {
				break dispatch
			}
			if group.ctx.Err() != nil {
				continue
			}
			select {
			case jobs <- probe{group, group.addresses[index]}:
				if index+1 < len(group.addresses) {
					next = append(next, group)
				}
			case <-group.ctx.Done():
			case <-ctx.Done():
				break dispatch
			}
		}
		active = next
	}
	close(jobs)
	workers.Wait()
	for i := range pending {
		group := &pending[i]
		group.cancel()
		if group.node != "" {
			best[group.id] = group.node
		}
	}
}

func (t *Tunnel) nodeTLS(ctx context.Context, address string) (*tls.Conn, error) {
	if !validNode(address) {
		return nil, errors.New("TUNNEL_NODE_INVALID")
	}
	host, _, _ := net.SplitHostPort(address)
	raw, err := t.cfg.Underlay.DialContext(ctx, "tcp", address)
	if err != nil {
		return nil, errors.New("TUNNEL_CONNECT_FAILED")
	}
	conn := tls.Client(raw, t.cfg.Pin.Apply(&tls.Config{ServerName: host, SessionTicketsDisabled: true}))
	if err := conn.HandshakeContext(ctx); err != nil {
		raw.Close()
		return nil, errors.New("TUNNEL_TLS_FAILED")
	}
	return conn, nil
}
