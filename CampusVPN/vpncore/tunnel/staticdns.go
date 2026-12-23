package tunnel

import (
	"context"
	"encoding/binary"
	"errors"
	"io"
	"net"
	"strings"
	"time"
)

// A small DNS-over-TCP client. It avoids the platform resolver entirely and
// only sends bounded A queries to the school-supplied DNS server.
func LookupTCP(ctx context.Context, dial func(context.Context, string, string) (net.Conn, error), server, host string) ([]net.IP, error) {
	server = net.JoinHostPort(server, "53")
	conn, err := dial(ctx, "tcp", server)
	if err != nil {
		return nil, err
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(4 * time.Second))
	query, err := dnsQuery(host)
	if err != nil {
		return nil, err
	}
	var length [2]byte
	binary.BigEndian.PutUint16(length[:], uint16(len(query)))
	if _, err = conn.Write(append(length[:], query...)); err != nil {
		return nil, err
	}
	if _, err = io.ReadFull(conn, length[:]); err != nil {
		return nil, err
	}
	size := int(binary.BigEndian.Uint16(length[:]))
	if size < 12 || size > 2048 {
		return nil, errors.New("DNS_RESPONSE_INVALID")
	}
	data := make([]byte, size)
	if _, err = io.ReadFull(conn, data); err != nil {
		return nil, err
	}
	return parseDNS(data, host)
}

func dnsQuery(host string) ([]byte, error) {
	if len(host) == 0 || len(host) > 253 {
		return nil, errors.New("DNS_NAME_INVALID")
	}
	b := make([]byte, 12)
	b[0] = 0x47
	b[1] = 0x1d
	b[2] = 0x01
	b[5] = 0x01
	labels := strings.Split(host, ".")
	for _, label := range labels {
		if len(label) == 0 || len(label) > 63 {
			return nil, errors.New("DNS_NAME_INVALID")
		}
		b = append(b, byte(len(label)))
		b = append(b, label...)
	}
	b = append(b, 0, 0, 1, 0, 1)
	return b, nil
}

func parseDNS(data []byte, host string) ([]net.IP, error) {
	if len(data) < 12 || data[3]&0x0f != 0 || data[2]&0x80 == 0 {
		return nil, errors.New("DNS_RESPONSE_INVALID")
	}
	questions := int(binary.BigEndian.Uint16(data[4:6]))
	answers := int(binary.BigEndian.Uint16(data[6:8]))
	at := 12
	var err error
	for i := 0; i < questions; i++ {
		at, err = dnsSkip(data, at)
		if err != nil || at+4 > len(data) {
			return nil, errors.New("DNS_RESPONSE_INVALID")
		}
		at += 4
	}
	result := []net.IP{}
	for i := 0; i < answers; i++ {
		at, err = dnsSkip(data, at)
		if err != nil || at+10 > len(data) {
			return nil, errors.New("DNS_RESPONSE_INVALID")
		}
		typ := binary.BigEndian.Uint16(data[at : at+2])
		class := binary.BigEndian.Uint16(data[at+2 : at+4])
		size := int(binary.BigEndian.Uint16(data[at+8 : at+10]))
		at += 10
		if size < 0 || at+size > len(data) {
			return nil, errors.New("DNS_RESPONSE_INVALID")
		}
		if typ == 1 && class == 1 && size == 4 {
			result = append(result, net.IPv4(data[at], data[at+1], data[at+2], data[at+3]))
		}
		at += size
	}
	if len(result) == 0 {
		return nil, errors.New("DNS_EMPTY")
	}
	return result, nil
}

func dnsSkip(data []byte, at int) (int, error) {
	for {
		if at >= len(data) || at > 255 {
			return 0, errors.New("DNS_RESPONSE_INVALID")
		}
		n := int(data[at])
		if n == 0 {
			return at + 1, nil
		}
		if n&0xc0 == 0xc0 {
			if at+1 >= len(data) {
				return 0, errors.New("DNS_RESPONSE_INVALID")
			}
			return at + 2, nil
		}
		at += 1 + n
	}
}
