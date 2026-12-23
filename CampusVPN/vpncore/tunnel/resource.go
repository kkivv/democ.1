// Package tunnel implements the TCP aTrust tunnel and its resource table.
package tunnel

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net"
	"sort"
	"strconv"
	"strings"
)

type Address struct {
	Host             string
	PortMin, PortMax int
	Protocol         string
}
type App struct {
	ID, NodeGroup string
	PreferL3      bool
	Pretend       bool
	Addresses     []Address
}
type NodeGroup struct {
	ID       string
	WAN, LAN []string
}
type DNS struct {
	Servers []string
	Hosts   map[string][]net.IP
}

type Plan struct {
	Apps       []App
	Groups     []NodeGroup
	MajorGroup string
	DNS        DNS
	Masks      map[string][]byte
}

type rawPlan struct {
	Data struct {
		AppList struct {
			Data struct {
				AppInfo []struct {
					Apps []struct {
						ID              string
						NodeGroupID     string
						AccessModel     string
						EnableTCPPrefL3 bool
						AddrPretend     any `json:"addrPretend"`
						AddressList     []struct {
							Protocol, Port, Host string
							IP                   []string
						} `json:"AddressList"`
					} `json:"Apps"`
				} `json:"appInfo"`
				Config struct {
					NodeGroupConf struct {
						MajorNodeGroup struct{ ID string } `json:"MajorNodeGroup"`
						NodeGroupList  []struct {
							ID          string
							AddressInfo []struct{ Address, Type string } `json:"AddressInfo"`
						} `json:"NodeGroupList"`
					} `json:"NodeGroupConf"`
				} `json:"config"`
			} `json:"data"`
		} `json:"appList"`
		SDPPolicy struct {
			Data struct {
				ClientOption struct {
					DNSOption   struct{ FirstDNS, SecondDNS string } `json:"DNSOption"`
					DNSOptionV2 struct{ FirstDNS, SecondDNS string } `json:"DNSOptionV2"`
				} `json:"ClientOption"`
			} `json:"data"`
		} `json:"sdpPolicy"`
	} `json:"data"`
}

func Parse(data []byte, serverHost string) (Plan, error) {
	if len(data) == 0 || len(data) > 16<<20 {
		return Plan{}, errors.New("INVALID_RESOURCE")
	}
	var raw rawPlan
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.UseNumber()
	if err := dec.Decode(&raw); err != nil {
		return Plan{}, errors.New("INVALID_RESOURCE")
	}
	var trailing any
	if err := dec.Decode(&trailing); err != io.EOF {
		return Plan{}, errors.New("INVALID_RESOURCE")
	}
	plan := Plan{DNS: DNS{Hosts: make(map[string][]net.IP)}, Masks: make(map[string][]byte)}
	for _, appGroup := range raw.Data.AppList.Data.AppInfo {
		for _, app := range appGroup.Apps {
			if app.AccessModel != "L3VPN" || app.ID == "" {
				continue
			}
			current := App{ID: app.ID, NodeGroup: app.NodeGroupID, PreferL3: app.EnableTCPPrefL3, Pretend: true}
			if value, ok := app.AddrPretend.(bool); ok {
				current.Pretend = value
			}
			for _, address := range app.AddressList {
				low, high, err := parsePort(address.Port)
				if err != nil {
					continue
				}
				protocol := strings.ToLower(address.Protocol)
				if protocol != "tcp" && protocol != "udp" && protocol != "all" {
					continue
				}
				host := normalizeDomain(address.Host)
				if host == "" {
					continue
				}
				if isIPRule(host) {
					if net.ParseIP(host) != nil && net.ParseIP(host).To4() == nil {
						continue
					}
					if _, network, err := net.ParseCIDR(host); err == nil && network.IP.To4() == nil {
						continue
					}
				}
				host = strings.TrimSuffix(strings.ToLower(host), ".")
				current.Addresses = append(current.Addresses, Address{Host: host, PortMin: low, PortMax: high, Protocol: protocol})
				if isIPRule(host) {
					continue
				}
				for _, ipText := range address.IP {
					if ip := net.ParseIP(ipText); ip != nil && ip.To4() != nil {
						plan.DNS.Hosts[host] = append(plan.DNS.Hosts[host], ip)
						current.Addresses = append(current.Addresses, Address{
							Host: ip.String(), PortMin: low, PortMax: high, Protocol: protocol,
						})
					}
				}
			}
			if len(current.Addresses) != 0 {
				plan.Apps = append(plan.Apps, current)
			}
		}
	}
	conf := raw.Data.AppList.Data.Config.NodeGroupConf
	plan.MajorGroup = conf.MajorNodeGroup.ID
	for _, group := range conf.NodeGroupList {
		entry := NodeGroup{ID: group.ID}
		for _, info := range group.AddressInfo {
			address := info.Address
			if address == "{{sdpcHost}}" {
				address = serverHost
			}
			if address == "" {
				continue
			}
			if !validNode(address) && (net.ParseIP(address) != nil || !strings.ContainsAny(address, ":/ []@\r\n")) {
				address = net.JoinHostPort(address, "441")
			}
			if !validNode(address) {
				continue
			}
			switch strings.ToLower(info.Type) {
			case "wan":
				entry.WAN = append(entry.WAN, address)
			case "lan":
				entry.LAN = append(entry.LAN, address)
			}
		}
		if len(entry.WAN)+len(entry.LAN) != 0 {
			plan.Groups = append(plan.Groups, entry)
		}
	}
	option := raw.Data.SDPPolicy.Data.ClientOption.DNSOption
	if option.FirstDNS == "" {
		option = raw.Data.SDPPolicy.Data.ClientOption.DNSOptionV2
	}
	for _, value := range []string{option.FirstDNS, option.SecondDNS} {
		if value != "" && net.ParseIP(value) != nil {
			plan.DNS.Servers = append(plan.DNS.Servers, value)
		}
	}
	return plan, nil
}

func normalizeDomain(value string) string {
	value = strings.TrimSpace(value)
	if value == "" || strings.ContainsAny(value, "\r\n\x00") {
		return ""
	}
	if strings.Contains(value, "*") && !strings.HasPrefix(value, "*.") {
		return ""
	}
	if net.ParseIP(value) == nil {
		if _, _, err := net.ParseCIDR(value); err != nil && !isIPRange(value) && strings.ContainsAny(value, " /\\:@[]") {
			return ""
		}
	}
	return value
}

func isIPRule(value string) bool {
	if net.ParseIP(value) != nil {
		return true
	}
	if _, _, err := net.ParseCIDR(value); err == nil {
		return true
	}
	_, _, err := parseIPRange(value)
	return err == nil
}

func isIPRange(value string) bool {
	_, _, err := parseIPRange(value)
	return err == nil
}

func parseIPRange(value string) (net.IP, net.IP, error) {
	parts := strings.Split(value, "-")
	if len(parts) != 2 {
		return nil, nil, errors.New("IP_RANGE_INVALID")
	}
	low, high := net.ParseIP(strings.TrimSpace(parts[0])), net.ParseIP(strings.TrimSpace(parts[1]))
	if low == nil || high == nil || low.To4() == nil || high.To4() == nil || bytes.Compare(low.To4(), high.To4()) > 0 {
		return nil, nil, errors.New("IP_RANGE_INVALID")
	}
	return low.To4(), high.To4(), nil
}

func parsePort(value string) (int, int, error) {
	value = strings.TrimSpace(value)
	parts := strings.Split(value, "-")
	if len(parts) > 2 || len(parts) == 0 {
		return 0, 0, errors.New("PORT_INVALID")
	}
	low, err := strconv.Atoi(parts[0])
	if err != nil || low < 1 || low > 65535 {
		return 0, 0, errors.New("PORT_INVALID")
	}
	high := low
	if len(parts) == 2 {
		high, err = strconv.Atoi(parts[1])
		if err != nil || high < low || high > 65535 {
			return 0, 0, errors.New("PORT_INVALID")
		}
	}
	return low, high, nil
}

func (p Plan) Match(host string, port int, protocol string) (App, Address, bool) {
	app, address, ok := p.match(host, port, protocol, protocol == "tcp")
	if !ok && protocol == "tcp" {
		return p.match(host, port, protocol, false)
	}
	return app, address, ok
}

func (p Plan) match(host string, port int, protocol string, tcpOnly bool) (App, Address, bool) {
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	ip := net.ParseIP(host)
	for _, app := range p.Apps {
		if tcpOnly && app.PreferL3 {
			continue
		}
		for _, address := range app.Addresses {
			if address.Protocol != protocol && address.Protocol != "all" {
				continue
			}
			if port < address.PortMin || port > address.PortMax {
				continue
			}
			target := strings.TrimSuffix(strings.ToLower(address.Host), ".")
			if target == host || strings.HasPrefix(target, "*.") && strings.HasSuffix(host, target[1:]) {
				return app, address, true
			}
			if ip != nil {
				if targetIP := net.ParseIP(target); targetIP != nil && targetIP.Equal(ip) {
					return app, address, true
				}
				if _, network, err := net.ParseCIDR(target); err == nil && network.Contains(ip) {
					return app, address, true
				}
				if low, high, err := parseIPRange(target); err == nil && ip.To4() != nil && bytes.Compare(low, ip.To4()) <= 0 && bytes.Compare(ip.To4(), high) <= 0 {
					return app, address, true
				}
			}
		}
	}
	return App{}, Address{}, false
}

func (p Plan) Resolve(host string) []net.IP {
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	if ip := net.ParseIP(host); ip != nil && ip.To4() != nil {
		return []net.IP{ip}
	}
	return append([]net.IP(nil), p.DNS.Hosts[host]...)
}

func (p Plan) Domains() []string {
	seen := map[string]struct{}{}
	out := []string{}
	for _, app := range p.Apps {
		for _, a := range app.Addresses {
			if net.ParseIP(a.Host) == nil {
				_, _, cidr := net.ParseCIDR(a.Host)
				if cidr != nil {
					continue
				}
				name := strings.TrimPrefix(strings.ToLower(a.Host), "*.")
				if _, ok := seen[name]; !ok && name != "" {
					seen[name] = struct{}{}
					out = append(out, name)
				}
			}
		}
	}
	sort.Strings(out)
	return out
}
