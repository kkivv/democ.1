package tunnel

import (
	"encoding/json"
	"net"
	"strings"
	"testing"
)

func TestResourceParsingAndExactMatching(t *testing.T) {
	planData := map[string]any{"data": map[string]any{
		"appList": map[string]any{"data": map[string]any{
			"appInfo": []any{map[string]any{"Apps": []any{map[string]any{"ID": "app", "NodeGroupID": "wan", "AccessModel": "L3VPN", "EnableTCPPrefL3": false, "AddressList": []any{
				map[string]any{"Protocol": "tcp", "Port": "80-443", "Host": "*.jhc.cn"},
				map[string]any{"Protocol": "tcp", "Port": "22", "Host": "192.0.2.1"},
				map[string]any{"Protocol": "tcp", "Port": "8000-8001", "Host": "198.51.100.10-198.51.100.12"},
				map[string]any{"Protocol": "tcp", "Port": "8443", "Host": "203.0.113.0/24"},
				map[string]any{"Protocol": "udp", "Port": "53", "Host": "dns.jhc.cn"},
			}}}}},
			"config": map[string]any{"NodeGroupConf": map[string]any{"MajorNodeGroup": map[string]any{"ID": "wan"}, "NodeGroupList": []any{map[string]any{"ID": "wan", "AddressInfo": []any{map[string]any{"Address": "{{sdpcHost}}", "Type": "WAN"}}}}}},
		}},
		"sdpPolicy": map[string]any{"data": map[string]any{"ClientOption": map[string]any{"DNSOption": map[string]any{"FirstDNS": "10.0.0.2", "SecondDNS": "10.0.0.3"}}}},
	}}
	raw, _ := json.Marshal(planData)
	plan, err := Parse(raw, "zt.jhc.cn")
	if err != nil {
		t.Fatal(err)
	}
	if len(plan.Apps) != 1 || len(plan.Groups) != 1 || plan.Groups[0].WAN[0] != "zt.jhc.cn:441" || len(plan.DNS.Servers) != 2 {
		t.Fatal("resource plan")
	}
	if _, _, ok := plan.Match("www.jhc.cn", 443, "tcp"); !ok {
		t.Fatal("domain denied")
	}
	if _, _, ok := plan.Match("www.jhc.cn", 22, "tcp"); ok {
		t.Fatal("port overbroad")
	}
	if _, _, ok := plan.Match("192.0.2.1", 22, "tcp"); !ok {
		t.Fatal("ip denied")
	}
	if _, _, ok := plan.Match("192.0.2.2", 22, "tcp"); ok {
		t.Fatal("ip overbroad")
	}
	if _, _, ok := plan.Match("198.51.100.11", 8001, "tcp"); !ok {
		t.Fatal("ip range denied")
	}
	if _, _, ok := plan.Match("198.51.100.13", 8001, "tcp"); ok {
		t.Fatal("ip range overbroad")
	}
	if _, _, ok := plan.Match("203.0.113.99", 8443, "tcp"); !ok {
		t.Fatal("cidr denied")
	}
	if _, _, ok := plan.Match("service.jhc.cn", 443, "udp"); ok {
		t.Fatal("protocol overbroad")
	}
	for _, bad := range []string{"", `{}`, `{"data":"sensitive"}`, `{"data":`} {
		_, err := Parse([]byte(bad), "x")
		validEmpty := bad == "{}"
		if (!validEmpty && err == nil) || err != nil && strings.Contains(err.Error(), "sensitive") {
			t.Fatal("unsafe resource accepted")
		}
	}
	_ = net.IPv4zero
}

func TestDNSPacketAndDestinationEncoding(t *testing.T) {
	query, err := dnsQuery("www.jhc.cn")
	if err != nil || len(query) <= 12 || query[len(query)-4] != 0 {
		t.Fatal("query")
	}
	response := make([]byte, 12)
	response[2] = 0x81
	response[3] = 0x80
	response[5] = 1
	response[7] = 1
	response = append(response, 3, 'w', 'w', 'w', 0, 0, 1, 0, 1, 0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 192, 0, 2, 1)
	ips, err := parseDNS(response, "www.jhc.cn")
	if err != nil || len(ips) != 1 || !ips[0].Equal(net.IPv4(192, 0, 2, 1)) {
		t.Fatal("response")
	}
	d, err := destination("service.jhc.cn", 443, true)
	if err != nil || d[2] != 1 || d[3] != 3 || d[len(d)-2] != 1 || d[len(d)-1] != 187 {
		t.Fatal("destination")
	}
}
