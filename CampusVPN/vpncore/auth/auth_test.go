package auth

import (
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"goldenage/x/vpncore/security"
	"goldenage/x/vpncore/transport"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func testAuthServer(t *testing.T, key *rsa.PrivateKey, fail string) *httptest.Server {
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/public/manifest":
			w.Write([]byte(`{"code":0,"data":{"server":"aTrust/2.4.10.1"}}`))
		case "/passport/v1/public/authConfig":
			json.NewEncoder(w).Encode(map[string]any{"code": 0, "data": map[string]any{"pubKey": key.N.Text(16), "pubKeyExp": "65537", "antiReplayRand": "rand", "authServerInfoList": []map[string]string{{"authType": "auth/psw", "loginDomain": "https69956"}}}})
		case "/passport/v1/auth/psw":
			if fail == "psw" {
				w.Write([]byte(`{"code":1,"message":"sensitive"}`))
				return
			}
			http.SetCookie(w, &http.Cookie{Name: "sid", Value: "synthetic", Path: "/"})
			w.Write([]byte(`{"code":0,"data":{"ticket":"ticket"}}`))
		case "/controller/v1/public/reportEnv":
			w.Write([]byte(`{"code":0}`))
		case "/passport/v1/auth/authCheck":
			w.Write([]byte(`{"code":0,"data":{}}`))
		case "/passport/v1/user/onlineInfo":
			w.Write([]byte(`{"code":0,"data":{"username":"synthetic"}}`))
		case "/controller/v1/user/clientResource":
			w.Write([]byte(`{"code":0,"data":{"appList":{"data":{"appInfo":[]}}}}`))
		default:
			http.NotFound(w, r)
		}
	})
	return httptest.NewTLSServer(handler)
}

func TestPasswordChainAndAdditionalAuth(t *testing.T) {
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	server := testAuthServer(t, key, "")
	defer server.Close()
	pin, _ := security.ParsePin(strings.Repeat("0", 64))
	_ = pin
	c, _ := transport.New(transport.Config{BaseURL: server.URL, Pin: mustPin(t, server), Dial: transport.NewDirectDialer().DialContext, Timeout: time.Second})
	defer c.Close()
	session, _ := New(c, nil)
	result, err := session.Login(Profile{PlatformVersion: "16", AppName: "GoldenAgePro", AppVersion: "3.5.0", Language: "zh-CN", MobileID: "synthetic"}, Credentials{Username: "synthetic", Ticket: "ticket", Domain: "https69956"})
	if err != nil || result.SID != "synthetic" || result.Username != "synthetic" {
		t.Fatal("login chain", err)
	}
	resource, err := session.Resource()
	if err != nil || !strings.Contains(string(resource), "appList") {
		t.Fatal("resource", err)
	}
	if _, err := session.Login(Profile{PlatformVersion: "16", AppName: "GoldenAgePro", AppVersion: "3.5.0", Language: "zh-CN", MobileID: "synthetic"}, Credentials{Username: "synthetic", Ticket: "ticket", Domain: "wrong"}); !errors.Is(err, ErrAdditionalAuth) {
		t.Fatal("domain accepted")
	}
}

func mustPin(t *testing.T, server *httptest.Server) security.Pin {
	probe, _ := security.ParsePin(strings.Repeat("0", 64))
	_ = probe
	dsum := sha256.Sum256(server.Certificate().RawSubjectPublicKeyInfo)
	d := dsum[:]
	p, err := security.ParsePin(hexString(d))
	if err != nil {
		t.Fatal(err)
	}
	return p
}
func hexString(data []byte) string {
	const chars = "0123456789abcdef"
	out := make([]byte, len(data)*2)
	for i, b := range data {
		out[2*i] = chars[b>>4]
		out[2*i+1] = chars[b&15]
	}
	return string(out)
}
