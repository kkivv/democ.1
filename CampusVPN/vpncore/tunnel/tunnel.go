package tunnel

import (
	"bufio"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"sync"
	"time"

	"goldenage/x/vpncore/security"
	"goldenage/x/vpncore/transport"
)

type Config struct {
	Plan                                  Plan
	Nodes                                 map[string]string
	Pin                                   security.Pin
	Underlay                              transport.Dialer
	SignKey                               string
	Username, DeviceID, ConnectionID, SID string
	ZeroRTT                               bool
	Timeout                               time.Duration
	// Process 是调用方从当前运行平台取得的进程环境。不得用固定的“可信”
	// 标记冒充设备验证结果。
	Process Process
}

type Process struct {
	Name, Path, SecurityEnvironment, DigitalSignature, Description, Version string
	Platform, TrustStatus                                                   string
}

type Tunnel struct {
	cfg        Config
	ctx        context.Context
	cancel     context.CancelFunc
	mu         sync.Mutex
	wg         sync.WaitGroup
	closed     sync.Once
	refreshing bool
}

func New(ctx context.Context, cfg Config) (*Tunnel, error) {
	if ctx == nil || cfg.Underlay == nil || len(cfg.Plan.Groups) == 0 || cfg.SignKey == "" || cfg.SID == "" || cfg.Timeout <= 0 {
		return nil, errors.New("TUNNEL_CONFIG_INVALID")
	}
	if cfg.Process.Name == "" || cfg.Process.Path == "" || cfg.Process.Platform == "" || cfg.Process.TrustStatus == "" {
		return nil, errors.New("TUNNEL_PROCESS_INVALID")
	}
	if strings.EqualFold(cfg.Process.TrustStatus, "TRUSTED") ||
		cfg.Process.DigitalSignature == "TrustAppClosed" || cfg.Process.Description == "TrustAppClosed" ||
		cfg.Process.Version == "TrustAppClosed" {
		return nil, errors.New("TUNNEL_PROCESS_INVALID")
	}
	nodes := make(map[string]string, len(cfg.Nodes))
	for group, node := range cfg.Nodes {
		nodes[group] = node
	}
	cfg.Nodes = nodes
	child, cancel := context.WithCancel(ctx)
	return &Tunnel{cfg: cfg, ctx: child, cancel: cancel}, nil
}
func (t *Tunnel) Close() {
	t.closed.Do(func() {
		t.mu.Lock()
		t.cancel()
		t.mu.Unlock()
		t.wg.Wait()
	})
}

func (t *Tunnel) node(group string) string {
	t.mu.Lock()
	defer t.mu.Unlock()
	if n := t.cfg.Nodes[group]; n != "" {
		return n
	}
	if n := t.cfg.Nodes[t.cfg.Plan.MajorGroup]; n != "" {
		return n
	}
	return ""
}

func (t *Tunnel) Dial(host string, port int) (net.Conn, error) {
	return t.DialContext(t.ctx, host, port)
}

func (t *Tunnel) DialContext(request context.Context, host string, port int) (_ net.Conn, err error) {
	if request == nil {
		return nil, errors.New("TUNNEL_CONTEXT_REQUIRED")
	}
	t.mu.Lock()
	if t.ctx.Err() != nil {
		t.mu.Unlock()
		return nil, t.ctx.Err()
	}
	t.wg.Add(1)
	t.mu.Unlock()
	defer t.wg.Done()
	timeout := min(t.cfg.Timeout, 18*time.Second)
	ctx, cancel := context.WithTimeout(request, timeout)
	stopSession := context.AfterFunc(t.ctx, cancel)
	defer cancel()
	defer stopSession()
	defer func() {
		if err != nil && ctx.Err() != nil {
			err = ctx.Err()
		}
	}()
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	app, _, ok := t.cfg.Plan.Match(host, port, "tcp")
	if !ok || app.PreferL3 {
		return nil, errors.New("TUNNEL_RESOURCE_DENIED")
	}
	node := t.node(app.NodeGroup)
	if node == "" {
		return nil, errors.New("TUNNEL_NODE_UNAVAILABLE")
	}
	target := host
	if !app.Pretend && net.ParseIP(host) == nil {
		addresses := t.resourceAddresses(ctx, host)
		if len(addresses) == 0 {
			return nil, errors.New("TUNNEL_RESOURCE_ADDRESS_UNAVAILABLE")
		}
		target = addresses[0].String()
	}
	requestBody, err := t.auth(host, target, port, app)
	if err != nil {
		return nil, err
	}
	defer clear(requestBody)
	tlsConn, err := t.nodeTLS(ctx, node)
	if err != nil {
		return nil, err
	}
	raw := tlsConn.NetConn()
	established := false
	defer func() {
		if !established {
			raw.Close()
		}
	}()
	stopHandshake := context.AfterFunc(ctx, func() { raw.Close() })
	defer stopHandshake()
	deadline, _ := ctx.Deadline()
	if err := raw.SetDeadline(deadline); err != nil {
		return nil, errors.New("TUNNEL_HANDSHAKE_FAILED")
	}
	reader := bufio.NewReader(tlsConn)
	reuse, err := t.handshake(tlsConn, reader, requestBody, target, port)
	if err != nil {
		return nil, err
	}
	if !stopHandshake() || ctx.Err() != nil || t.ctx.Err() != nil {
		return nil, context.Canceled
	}
	if err := raw.SetDeadline(time.Time{}); err != nil {
		return nil, errors.New("TUNNEL_HANDSHAKE_FAILED")
	}
	conn := &Conn{Conn: tlsConn, reader: reader, raw: !t.cfg.ZeroRTT, reuse: t.cfg.ZeroRTT && reuse}
	t.wg.Add(1)
	stop := context.AfterFunc(t.ctx, func() {
		defer t.wg.Done()
		raw.Close()
	})
	conn.stop = func() {
		if stop() {
			t.wg.Done()
		}
	}
	established = true
	return conn, nil
}

func (t *Tunnel) resourceAddresses(ctx context.Context, host string) []net.IP {
	if addresses := t.cfg.Plan.Resolve(host); len(addresses) > 0 {
		return addresses
	}
	for _, server := range t.cfg.Plan.DNS.Servers {
		query, cancel := context.WithTimeout(ctx, 4*time.Second)
		// The DNS server is an underlay endpoint supplied by the resource
		// response. Sending its query through DialContext would require the
		// DNS server itself to be present in the resource table and would
		// recurse back into this resolver. Keep the query on the underlay;
		// only the returned destination is subsequently authorized by Plan.
		addresses, err := LookupTCP(query, t.cfg.Underlay.DialContext, server, host)
		cancel()
		if err == nil && len(addresses) > 0 {
			return addresses
		}
	}
	return nil
}

// DialWeb applies the campus resource policy to HTTP(S) connections. An
// authorized resource that cannot use the tunnel fails closed.
func (t *Tunnel) DialWeb(ctx context.Context, network, address string) (net.Conn, error) {
	host, portText, err := net.SplitHostPort(address)
	if ctx == nil || network != "tcp" || err != nil || (portText != "80" && portText != "443") {
		return nil, errors.New("PROXY_TARGET_DENIED")
	}
	port, _ := strconv.Atoi(portText)
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	if _, _, ok := t.cfg.Plan.Match(host, port, "tcp"); ok {
		return t.DialContext(ctx, host, port)
	}
	ips := t.cfg.Plan.Resolve(host)
	if len(ips) == 0 {
		ips, err = net.DefaultResolver.LookupIP(ctx, "ip", host)
		if err != nil {
			return nil, errors.New("PROXY_RESOLUTION_FAILED")
		}
	}
	for _, ip := range ips {
		if _, _, ok := t.cfg.Plan.Match(ip.String(), port, "tcp"); ok {
			return t.DialContext(ctx, ip.String(), port)
		}
	}
	for _, ip := range ips {
		if !publicUnderlayIP(ip) {
			continue
		}
		conn, err := t.cfg.Underlay.DialContext(ctx, "tcp", net.JoinHostPort(ip.String(), portText))
		if err == nil {
			return conn, nil
		}
	}
	return nil, errors.New("PROXY_CONNECT_FAILED")
}

func publicUnderlayIP(ip net.IP) bool {
	if ip == nil {
		return false
	}
	address, ok := netip.AddrFromSlice(ip)
	if !ok {
		return false
	}
	address = address.Unmap()
	if !address.IsGlobalUnicast() || address.IsPrivate() || address.IsLoopback() ||
		address.IsLinkLocalUnicast() || address.IsUnspecified() || address.IsMulticast() {
		return false
	}
	if address.Is4() {
		for _, prefix := range []netip.Prefix{
			netip.MustParsePrefix("0.0.0.0/8"),
			netip.MustParsePrefix("100.64.0.0/10"),
			netip.MustParsePrefix("192.0.0.0/24"),
			netip.MustParsePrefix("192.0.2.0/24"),
			netip.MustParsePrefix("192.88.99.0/24"),
			netip.MustParsePrefix("198.18.0.0/15"),
			netip.MustParsePrefix("198.51.100.0/24"),
			netip.MustParsePrefix("203.0.113.0/24"),
			netip.MustParsePrefix("240.0.0.0/4"),
		} {
			if prefix.Contains(address) {
				return false
			}
		}
		return true
	}
	if !netip.MustParsePrefix("2000::/3").Contains(address) {
		return false
	}
	for _, prefix := range []netip.Prefix{
		netip.MustParsePrefix("2001::/23"),
		netip.MustParsePrefix("2001:db8::/32"),
		netip.MustParsePrefix("2002::/16"),
	} {
		if prefix.Contains(address) {
			return false
		}
	}
	return true
}

func (t *Tunnel) auth(host, target string, port int, app App) ([]byte, error) {
	key, err := hex.DecodeString(t.cfg.SignKey)
	if err != nil || len(key) != 32 {
		return nil, errors.New("TUNNEL_SIGN_KEY_INVALID")
	}
	defer clear(key)
	process := t.cfg.Process
	procPath := process.Path
	procName := process.Name
	hash := fmt.Sprintf("%X", sha256.Sum256([]byte(procPath)))
	destination := net.JoinHostPort(host, strconv.Itoa(port))
	processFields := struct {
		Name        string `json:"name"`
		Signature   string `json:"digital_signature"`
		Platform    string `json:"platform"`
		Fingerprint string `json:"fingerprint"`
		Description string `json:"description"`
		Path        string `json:"path"`
		Version     string `json:"version"`
		Environment string `json:"security_env"`
	}{procName, process.DigitalSignature, process.Platform, hash, process.Description, procPath, process.Version, process.SecurityEnvironment}
	runtime := map[string]any{"process": processFields, "process_trusted": process.TrustStatus}
	// JSON field order and the empty signature slot are part of the signed bytes.
	payload := struct {
		SID          string         `json:"sid"`
		AppID        string         `json:"appId"`
		URL          string         `json:"url"`
		DeviceID     string         `json:"deviceId"`
		ConnectionID string         `json:"connectionId"`
		ProcessHash  string         `json:"procHash"`
		Username     string         `json:"userName"`
		RCApplied    int            `json:"rcAppliedInfo"`
		Language     string         `json:"lang"`
		Destination  string         `json:"destAddr"`
		IP           string         `json:"destIP,omitempty"`
		Environment  map[string]any `json:"env"`
		Signature    string         `json:"xRequestSig"`
	}{
		SID: t.cfg.SID, AppID: app.ID, URL: "tcp://" + destination, DeviceID: t.cfg.DeviceID,
		ConnectionID: t.cfg.ConnectionID, ProcessHash: hash, Username: t.cfg.Username, Language: "en-US",
		Destination: destination, Environment: map[string]any{"application": map[string]any{"runtime": runtime}},
	}
	if target != host {
		payload.IP = target
	}
	unsigned, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	mac := hmac.New(sha256.New, key)
	mac.Write(unsigned)
	payload.Signature = strings.ToUpper(hex.EncodeToString(mac.Sum(nil)))
	signed, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	if len(signed) > 65535 {
		return nil, errors.New("TUNNEL_AUTH_TOO_LARGE")
	}
	return signed, nil
}

func destination(host string, port int, zero bool) ([]byte, error) {
	if host == "" || port < 1 || port > 65535 {
		return nil, errors.New("TUNNEL_DESTINATION_INVALID")
	}
	rsv := byte(0)
	if zero {
		rsv = 1
	}
	out := []byte{5, 1, rsv}
	if ip := net.ParseIP(host); ip != nil {
		if v4 := ip.To4(); v4 != nil {
			out = append(out, 1)
			out = append(out, v4...)
		} else {
			out = append(out, 4)
			out = append(out, ip.To16()...)
		}
	} else {
		if len(host) > 255 {
			return nil, errors.New("TUNNEL_DESTINATION_INVALID")
		}
		out = append(out, 3, byte(len(host)))
		out = append(out, host...)
	}
	return binary.BigEndian.AppendUint16(out, uint16(port)), nil
}

func (t *Tunnel) handshake(conn net.Conn, r *bufio.Reader, auth []byte, host string, port int) (bool, error) {
	var length [2]byte
	binary.BigEndian.PutUint16(length[:], uint16(len(auth)))
	init := []byte{5, 1, 0x81, 0x53, 3}
	init = append(init, length[:]...)
	init = append(init, auth...)
	dest, err := destination(host, port, t.cfg.ZeroRTT)
	if err != nil {
		return false, err
	}
	if err = writeExact(conn, append(init, dest...)); err != nil {
		return false, errors.New("TUNNEL_HANDSHAKE_FAILED")
	}
	head := make([]byte, 2)
	if _, err = io.ReadFull(r, head); err != nil {
		return false, errors.New("TUNNEL_HANDSHAKE_FAILED")
	}
	if head[0] != 5 || head[1] != 0x81 {
		return false, errors.New("TUNNEL_HANDSHAKE_FAILED")
	}
	if _, err = io.ReadFull(r, head); err != nil || head[0] != 0x53 || head[1] != 0 {
		return false, errors.New("TUNNEL_AUTH_FAILED")
	}
	lenBytes := make([]byte, 2)
	if _, err = io.ReadFull(r, lenBytes); err != nil {
		return false, errors.New("TUNNEL_HANDSHAKE_FAILED")
	}
	data := make([]byte, binary.BigEndian.Uint16(lenBytes))
	if _, err = io.ReadFull(r, data); err != nil {
		return false, errors.New("TUNNEL_HANDSHAKE_FAILED")
	}
	var answer struct {
		Code *int64 `json:"code"`
	}
	if json.Unmarshal(data, &answer) != nil || answer.Code == nil || *answer.Code != 0 {
		return false, errors.New("TUNNEL_AUTH_FAILED")
	}
	reply := make([]byte, 4)
	if _, err = io.ReadFull(r, reply); err != nil {
		return false, errors.New("TUNNEL_HANDSHAKE_FAILED")
	}
	if reply[0] != 5 || reply[2] > 1 {
		return false, errors.New("TUNNEL_HANDSHAKE_FAILED")
	}
	if reply[1] != 0 {
		return false, errors.New("TUNNEL_DESTINATION_DENIED")
	}
	n := 4
	if reply[3] == 1 {
		n = net.IPv4len
	} else if reply[3] == 4 {
		n = net.IPv6len
	} else {
		return false, errors.New("TUNNEL_HANDSHAKE_FAILED")
	}
	if _, err = io.CopyN(io.Discard, r, int64(n+2)); err != nil {
		return false, errors.New("TUNNEL_HANDSHAKE_FAILED")
	}
	return reply[2] == 1, nil
}

func writeExact(w io.Writer, message []byte) error {
	n, err := w.Write(message)
	if err == nil && n != len(message) {
		return io.ErrShortWrite
	}
	return err
}

type Conn struct {
	net.Conn
	reader          *bufio.Reader
	raw             bool
	reuse           bool
	readMu, writeMu sync.Mutex
	pending         []byte
	closed          sync.Once
	stop            func()
	closeErr        error
	readEOF         bool
	writeClosed     bool
	writeCloseErr   error
}

func (c *Conn) Read(b []byte) (int, error) {
	c.readMu.Lock()
	defer c.readMu.Unlock()
	if len(b) == 0 {
		return 0, nil
	}
	if len(c.pending) > 0 {
		n := copy(b, c.pending)
		c.pending = c.pending[n:]
		return n, nil
	}
	if c.raw {
		return c.reader.Read(b)
	}
	if c.readEOF {
		return 0, io.EOF
	}
	for {
		h := make([]byte, 4)
		if _, err := io.ReadFull(c.reader, h); err != nil {
			return 0, err
		}
		if h[0] == 1 && h[1] == 0 {
			n := int(binary.BigEndian.Uint16(h[2:]))
			if n == 0 {
				continue
			}
			data := make([]byte, n)
			if _, err := io.ReadFull(c.reader, data); err != nil {
				return 0, err
			}
			copied := copy(b, data)
			c.pending = data[copied:]
			return copied, nil
		}
		if h[0] == 1 && h[1] == 1 && binary.BigEndian.Uint16(h[2:]) == 0 {
			c.readEOF = true
			return 0, io.EOF
		}
		return 0, errors.New("TUNNEL_FRAME_INVALID")
	}
}
func (c *Conn) Write(b []byte) (int, error) {
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	if c.writeClosed {
		return 0, net.ErrClosed
	}
	if c.raw {
		n, err := c.Conn.Write(b)
		if err == nil && n != len(b) {
			err = io.ErrShortWrite
		}
		return n, err
	}
	written := 0
	for written < len(b) {
		size := len(b) - written
		if size > 65535 {
			size = 65535
		}
		frame := make([]byte, 4+size)
		frame[0] = 1
		binary.BigEndian.PutUint16(frame[2:], uint16(size))
		copy(frame[4:], b[written:written+size])
		if err := writeExact(c.Conn, frame); err != nil {
			c.Conn.Close()
			return written, err
		}
		written += size
	}
	return written, nil
}
func (c *Conn) CloseWrite() error {
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	if c.writeClosed {
		return c.writeCloseErr
	}
	c.writeClosed = true
	if c.reuse {
		c.writeCloseErr = writeExact(c.Conn, []byte{1, 1, 0, 0})
	} else if half, ok := c.Conn.(interface{ CloseWrite() error }); ok {
		c.writeCloseErr = half.CloseWrite()
	}
	return c.writeCloseErr
}

func (c *Conn) Close() error {
	c.closed.Do(func() {
		defer c.stop()
		_ = c.Conn.SetWriteDeadline(time.Now().Add(time.Second))
		c.closeErr = errors.Join(c.CloseWrite(), c.Conn.Close())
	})
	return c.closeErr
}
