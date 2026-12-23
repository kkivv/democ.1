// Package auth implements the control-plane authentication chain for aTrust.
// It deliberately supports only the password/ticket flow used by GoldenAge.
package auth

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/rsa"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"goldenage/x/vpncore/transport"
)

const defaultUserAgent = "GDAG/iOS"
const maxBody = 1 << 20

type Profile struct {
	PlatformVersion string
	AppName         string
	AppVersion      string
	Language        string
	MobileID        string
}

type Cookie struct{ Host, Scheme, Name, Value string }
type AuthInfo struct {
	LoginDomain string `json:"loginDomain"`
	AuthType    string `json:"authType"`
	AuthName    string `json:"authName"`
	LoginURL    string `json:"loginUrl"`
}
type Credentials struct{ Username, Ticket, DeviceID, Domain string }
type Result struct {
	Username, SID string
	Cookies       []Cookie
	Ticket        string
	Server        string
	ZeroRTT       bool
}
type Resource struct{ Body []byte }

type Manifest struct {
	Code *int `json:"code"`
	Data struct {
		Server     string `json:"server"`
		Capacities struct {
			ZeroRTT struct {
				Version string `json:"version"`
			} `json:"zeroRTT"`
		} `json:"capacities"`
		Options struct {
			Tun0RTT struct {
				Enable bool `json:"enable"`
			} `json:"tun0rtt"`
		} `json:"options"`
	} `json:"data"`
}

func (m Manifest) TCPZeroRTT() bool {
	return m.Data.Capacities.ZeroRTT.Version != "" && m.Data.Options.Tun0RTT.Enable
}

type antiMITM struct {
	Enable             int    `json:"enable"`
	DevicePubKeyMod    string `json:"devicePubKeyMod"`
	DevicePubKeyExp    string `json:"devicePubKeyExp"`
	RSACert            string `json:"rsaCert"`
	SM2EncCert         string `json:"sm2encCert"`
	Challenge          string `json:"challenge"`
	EncryptedChallenge string `json:"encryptedChallenge"`
	Ticket             string `json:"ticket"`
	AntiMITMRequest    bool   `json:"antiMITMRequest"`
	MITMSignature      string `json:"mitmSig"`
	raw                []byte
}

func (a *antiMITM) UnmarshalJSON(raw []byte) error {
	type plain antiMITM
	if err := json.Unmarshal(raw, (*plain)(a)); err != nil {
		return err
	}
	a.raw = append(a.raw[:0], raw...)
	return nil
}

type Session struct {
	client                                                                  *transport.Client
	ctx                                                                     context.Context
	deviceID, username, ticket, csrf, pubKey, pubKeyExp, antiReplay, server string
	native                                                                  url.Values
	userAgent                                                               string
	zeroRTT                                                                 bool
	passwordFields                                                          bool
	created                                                                 time.Time
	closeOnce                                                               sync.Once
}

// Close ends the control-plane transport and drops session-owned references.
// Go strings cannot be securely erased; this only shortens their lifetime.
func (s *Session) Close() {
	if s == nil {
		return
	}
	s.closeOnce.Do(func() {
		if s.client != nil {
			s.client.Close()
		}
		s.deviceID, s.username, s.ticket, s.csrf = "", "", "", ""
		s.pubKey, s.pubKeyExp, s.antiReplay, s.server = "", "", "", ""
		s.native = nil
		s.userAgent = ""
	})
}

func New(client *transport.Client, ctx context.Context) (*Session, error) {
	if client == nil || client.HTTP == nil {
		return nil, errors.New("AUTH_CLIENT_REQUIRED")
	}
	if ctx == nil {
		ctx = client.Context()
	}
	if ctx == nil {
		return nil, errors.New("AUTH_CONTEXT_REQUIRED")
	}
	return &Session{client: client, ctx: ctx, created: time.Now()}, nil
}

func (s *Session) configure(profile Profile, manifest Manifest) error {
	if profile.MobileID == "" || len(profile.MobileID) > 128 || profile.PlatformVersion == "" || profile.AppName == "" || profile.AppVersion == "" || (profile.Language != "zh-CN" && profile.Language != "en-US") {
		return errors.New("PROFILE_INVALID")
	}
	clientType := "SangforIdClient"
	if compareVersion(manifest.Data.Server, "2.4.8") >= 0 {
		clientType = "MobileClient"
	}
	s.native = url.Values{"clientType": {clientType}, "platform": {"iOS"}, "lang": {profile.Language}, "platformVersion": {profile.PlatformVersion}, "mobileId": {profile.MobileID}}
	s.userAgent = "SMobileType/sdp " + profile.AppName + "/" + profile.AppVersion
	s.deviceID = profile.MobileID
	return nil
}

var versionPattern = regexp.MustCompile(`^aTrust/([0-9]{1,9})\.([0-9]{1,9})\.([0-9]{1,9})(\.[0-9]+)*$`)

func compareVersion(server, minimum string) int {
	got := versionPattern.FindStringSubmatch(server)
	want := strings.Split(minimum, ".")
	if got == nil {
		return -1
	}
	for i := 0; i < 3; i++ {
		a, _ := strconv.Atoi(got[i+1])
		b, _ := strconv.Atoi(want[i])
		if a != b {
			if a < b {
				return -1
			}
			return 1
		}
	}
	return 0
}

func (s *Session) params(extra url.Values) url.Values {
	result := make(url.Values, len(s.native)+len(extra))
	for k, v := range s.native {
		result[k] = append([]string(nil), v...)
	}
	for k, v := range extra {
		result[k] = append([]string(nil), v...)
	}
	return result
}
func (s *Session) agent() string {
	if s.userAgent != "" {
		return s.userAgent
	}
	return defaultUserAgent
}

func request(ctx context.Context, client *http.Client, method, address string, body io.Reader, headers map[string]string) ([]byte, *http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, method, address, body)
	if err != nil {
		return nil, nil, ErrInvalidResponse
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := client.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return nil, nil, ctx.Err()
		}
		return nil, nil, errors.New("AUTH_REQUEST_FAILED")
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		io.Copy(io.Discard, io.LimitReader(resp.Body, maxBody))
		return nil, resp, errors.New("AUTH_HTTP_FAILED")
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxBody+1))
	if err != nil {
		if ctx.Err() != nil {
			return nil, nil, ctx.Err()
		}
		return nil, nil, ErrInvalidResponse
	}
	if len(data) > maxBody {
		return nil, nil, ErrInvalidResponse
	}
	return data, resp, nil
}

func parseManifest(data []byte) (Manifest, error) {
	var m Manifest
	if len(data) > maxBody || json.Unmarshal(data, &m) != nil || m.Code == nil || *m.Code != 0 {
		return Manifest{}, errors.New("INVALID_MANIFEST")
	}
	return m, nil
}

func (s *Session) fetchManifest() (Manifest, error) {
	data, _, err := request(s.ctx, s.client.HTTP, http.MethodGet, s.client.BaseURL+"/public/manifest", nil, map[string]string{"User-Agent": s.agent()})
	if err != nil {
		return Manifest{}, err
	}
	return parseManifest(data)
}

func (s *Session) authConfig(mod, ticket bool) ([]AuthInfo, int, error) {
	values := s.params(nil)
	if mod {
		values.Set("mod", "1")
	}
	if ticket {
		values.Set("needTicket", "1")
	}
	address := s.client.BaseURL + "/passport/v1/public/authConfig?" + values.Encode()
	method, body := http.MethodGet, io.Reader(nil)
	headers := map[string]string{"User-Agent": s.agent(), "x-csrf-token": s.csrf, "x-sdp-rid": base64.StdEncoding.EncodeToString([]byte(strings.TrimPrefix(s.client.BaseURL, "https://"))), "x-sdp-traceid": randomHex(4)}
	if s.native.Get("clientType") == "MobileClient" {
		jb := []byte(fmt.Sprintf(`{"base":{"needTicket":%d,"mod":%d},"spa":{},"ticket":{},"guid":{}}`, boolInt(ticket), boolInt(mod)))
		method, body = http.MethodPost, bytes.NewReader(jb)
		headers["Content-Type"] = "application/json"
	}
	data, _, err := request(s.ctx, s.client.HTTP, method, address, body, headers)
	if err != nil {
		return nil, 0, err
	}
	var response struct {
		Code *int `json:"code"`
		Data struct {
			Auth     []AuthInfo `json:"authServerInfoList"`
			IsLogin  int        `json:"isLogin"`
			CSRF     string     `json:"csrfToken"`
			Security struct {
				CSRF string `json:"csrfToken"`
			} `json:"security"`
			PubKey    string   `json:"pubKey"`
			PubKeyExp string   `json:"pubKeyExp"`
			Rand      string   `json:"antiReplayRand"`
			Anti      antiMITM `json:"antiMITMAttackData"`
		} `json:"data"`
	}
	if json.Unmarshal(data, &response) != nil || response.Code == nil || *response.Code != 0 {
		return nil, 0, errors.New("AUTH_CONFIG_FAILED")
	}
	if len(response.Data.Anti.raw) != 0 {
		if err := verifyAntiMITM(response.Data.Anti); err != nil {
			return nil, 0, errors.New("ANTI_MITM_FAILED")
		}
	}
	s.csrf = response.Data.CSRF
	if s.csrf == "" {
		s.csrf = response.Data.Security.CSRF
	}
	s.pubKey, s.pubKeyExp, s.antiReplay = response.Data.PubKey, response.Data.PubKeyExp, response.Data.Rand
	return response.Data.Auth, response.Data.IsLogin, nil
}

func boolInt(v bool) int {
	if v {
		return 1
	}
	return 0
}
func randomHex(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		return strings.Repeat("0", n)
	}
	return hex.EncodeToString(b)
}

func (s *Session) Login(profile Profile, credential Credentials) (_ Result, err error) {
	defer func() {
		if err != nil {
			err = sanitized(s.ctx, err)
		}
	}()
	if credential.Username == "" || credential.Ticket == "" || len(credential.Ticket) > 8192 || credential.Domain == "" {
		return Result{}, errors.New("INVALID_CREDENTIAL")
	}
	if s.ctx.Err() != nil {
		return Result{}, s.ctx.Err()
	}
	manifest, err := s.fetchManifest()
	if err != nil {
		return Result{}, err
	}
	if err = s.configure(profile, manifest); err != nil {
		return Result{}, err
	}
	s.zeroRTT = manifest.TCPZeroRTT()
	s.server = manifest.Data.Server
	list, isLogin, err := s.authConfig(false, true)
	if err != nil {
		return Result{}, err
	}
	if isLogin != 1 {
		found := false
		for _, a := range list {
			if a.AuthType == "auth/psw" && a.LoginDomain == credential.Domain {
				found = true
				break
			}
		}
		if !found {
			return Result{}, ErrAdditionalAuth
		}
		if err = s.password(credential.Username, credential.Ticket, credential.Domain); err != nil {
			return Result{}, err
		}
		if err = s.reportEnv(); err != nil {
			return Result{}, err
		}
		if err = s.continueAuth(); err != nil {
			return Result{}, err
		}
	}
	username, err := s.onlineInfo()
	if err != nil {
		return Result{}, err
	}
	sid, cookies := s.cookies()
	if sid == "" {
		return Result{}, errors.New("MISSING_SESSION")
	}
	return Result{Username: username, SID: sid, Cookies: cookies, Ticket: credential.Ticket, Server: s.server, ZeroRTT: s.zeroRTT}, nil
}

func (s *Session) password(username, credential, domain string) error {
	if len(s.pubKey) > 1024 || s.antiReplay == "" || len(s.antiReplay) > 1024 {
		return ErrInvalidResponse
	}
	modulus, ok := new(big.Int).SetString(s.pubKey, 16)
	if !ok || modulus.BitLen() < 1024 || modulus.Sign() <= 0 {
		return errors.New("INVALID_PASSWORD_PUBLIC_KEY")
	}
	exponent, err := strconv.Atoi(s.pubKeyExp)
	if err != nil || exponent < 3 || exponent > 1<<31-1 || exponent%2 == 0 {
		return errors.New("INVALID_PASSWORD_PUBLIC_KEY")
	}
	plain := []byte(credential + "_" + s.antiReplay)
	defer clear(plain)
	encrypted, err := rsaChunks(&rsa.PublicKey{N: modulus, E: exponent}, plain)
	if err != nil {
		return err
	}
	qualified := username + "@" + domain
	payload := []byte(encodeFields(map[string]string{"antiReplayRand": s.antiReplay, "mobileId": s.deviceID, "username": qualified, "password": hex.EncodeToString(encrypted)}))
	defer clear(payload)
	values := s.params(nil)
	env, _ := json.Marshal(map[string]string{"deviceId": s.deviceID})
	data, _, err := request(s.ctx, s.client.HTTP, http.MethodPost, s.client.BaseURL+"/passport/v1/auth/psw?"+values.Encode(), bytes.NewReader(payload), map[string]string{
		"User-Agent": s.agent(), "Content-Type": "application/x-www-form-urlencoded", "x-csrf-token": s.csrf, "x-sdp-env": base64.StdEncoding.EncodeToString(env), "x-sdp-traceid": randomHex(4),
	})
	if err != nil {
		return err
	}
	var response struct {
		Code *int `json:"code"`
		Data struct {
			Ticket   string `json:"ticket"`
			Next     string `json:"nextService"`
			NextList []struct {
				AuthType string `json:"authType"`
			} `json:"nextServiceList"`
			Captcha int    `json:"graphCheckCodeEnable"`
			Rand    string `json:"antiReplayRand"`
		} `json:"data"`
	}
	if json.Unmarshal(data, &response) != nil || response.Code == nil {
		return ErrInvalidResponse
	}
	if response.Data.Rand != "" {
		s.antiReplay = response.Data.Rand
	}
	if response.Data.Captcha != 0 {
		return ErrAdditionalAuth
	}
	next := response.Data.Next
	if len(response.Data.NextList) > 1 || (len(response.Data.NextList) == 1 && response.Data.NextList[0].AuthType != "auth/authCheck") ||
		(next != "" && next != "auth/authCheck") {
		return ErrAdditionalAuth
	}
	if *response.Code != 0 {
		return ErrRejected
	}
	if response.Data.Ticket == "" {
		return ErrInvalidResponse
	}
	s.username, s.ticket = qualified, response.Data.Ticket
	return nil
}

func rsaChunks(pub *rsa.PublicKey, plain []byte) ([]byte, error) {
	size := pub.Size() - 11
	if size <= 0 {
		return nil, errors.New("INVALID_PASSWORD_PUBLIC_KEY")
	}
	out := make([]byte, 0, ((len(plain)+size-1)/size)*pub.Size())
	for len(plain) > 0 {
		n := len(plain)
		if n > size {
			n = size
		}
		block, err := rsa.EncryptPKCS1v15(rand.Reader, pub, plain[:n])
		if err != nil {
			return nil, err
		}
		out = append(out, block...)
		plain = plain[n:]
	}
	return out, nil
}

func encodeFields(fields map[string]string) string {
	keys := make([]string, 0, len(fields))
	for k := range fields {
		keys = append(keys, k)
	}
	sortStrings(keys)
	var b strings.Builder
	for i, k := range keys {
		if i > 0 {
			b.WriteByte('&')
		}
		b.WriteString(escape(k))
		b.WriteByte('=')
		b.WriteString(escape(fields[k]))
	}
	return b.String()
}
func sortStrings(values []string) {
	for i := 1; i < len(values); i++ {
		for j := i; j > 0 && values[j] < values[j-1]; j-- {
			values[j], values[j-1] = values[j-1], values[j]
		}
	}
}
func escape(value string) string {
	const h = "0123456789ABCDEF"
	var b strings.Builder
	for i := 0; i < len(value); i++ {
		c := value[i]
		if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '.' || c == '_' || c == '~' {
			b.WriteByte(c)
		} else {
			b.WriteByte('%')
			b.WriteByte(h[c>>4])
			b.WriteByte(h[c&15])
		}
	}
	return b.String()
}

func (s *Session) reportEnv() error {
	if s.ticket == "" {
		return errors.New("TICKET_EMPTY")
	}
	payload, _ := json.Marshal(map[string]any{"ticket": s.ticket, "deviceId": s.deviceID, "env": map[string]any{"endpoint": map[string]any{"device_id": s.deviceID, "device": map[string]any{"type": "browser"}}}})
	data, _, err := request(s.ctx, s.client.HTTP, http.MethodPost, s.client.BaseURL+"/controller/v1/public/reportEnv?"+s.params(nil).Encode(), bytes.NewReader(payload), map[string]string{"User-Agent": s.agent(), "Content-Type": "application/json;charset=utf-8", "x-csrf-token": s.csrf, "x-sdp-traceid": randomHex(8)})
	if err != nil {
		return err
	}
	var response struct {
		Code *int `json:"code"`
	}
	if json.Unmarshal(data, &response) != nil || response.Code == nil || *response.Code != 0 {
		return ErrRejected
	}
	return nil
}

func (s *Session) continueAuth() error {
	for step := 0; step < 8; step++ {
		values := s.params(nil)
		method, body := http.MethodGet, io.Reader(nil)
		headers := map[string]string{"User-Agent": s.agent(), "x-csrf-token": s.csrf, "x-sdp-traceid": randomHex(8)}
		if s.native.Get("clientType") == "MobileClient" {
			method = http.MethodPost
			body = strings.NewReader(url.Values{"mobileId": {s.deviceID}}.Encode())
			headers["Content-Type"] = "application/x-www-form-urlencoded"
		}
		data, _, err := request(s.ctx, s.client.HTTP, method, s.client.BaseURL+"/passport/v1/auth/authCheck?"+values.Encode(), body, headers)
		if err != nil {
			return err
		}
		var response struct {
			Code *int `json:"code"`
			Data struct {
				Next string `json:"nextService"`
				List []struct {
					AuthType string `json:"authType"`
					AuthID   string `json:"authId"`
				} `json:"nextServiceList"`
			} `json:"data"`
		}
		if json.Unmarshal(data, &response) != nil || response.Code == nil || *response.Code != 0 {
			return ErrRejected
		}
		next := response.Data.Next
		if len(response.Data.List) > 1 {
			return ErrAdditionalAuth
		}
		if len(response.Data.List) == 1 {
			if response.Data.List[0].AuthType != "auth/authCheck" {
				return ErrAdditionalAuth
			}
			if next == "" {
				next = response.Data.List[0].AuthType
			}
		}
		if next == "" || next == "auth/authCheck" {
			if next == "" {
				return nil
			}
			continue
		}
		return ErrAdditionalAuth
	}
	return ErrAdditionalAuth
}

func (s *Session) onlineInfo() (string, error) {
	data, _, err := request(s.ctx, s.client.HTTP, http.MethodGet, s.client.BaseURL+"/passport/v1/user/onlineInfo?"+s.params(nil).Encode(), nil, map[string]string{"User-Agent": s.agent(), "x-csrf-token": s.csrf, "x-sdp-traceid": randomHex(8)})
	if err != nil {
		return "", err
	}
	var response struct {
		Code *int `json:"code"`
		Data struct {
			Username string `json:"username"`
		} `json:"data"`
	}
	if json.Unmarshal(data, &response) != nil || response.Code == nil || *response.Code != 0 || response.Data.Username == "" {
		return "", ErrRejected
	}
	return response.Data.Username, nil
}

func (s *Session) cookies() (string, []Cookie) {
	url, _ := url.Parse(s.client.BaseURL)
	cookies := []Cookie{}
	sid := ""
	for _, c := range s.client.HTTP.Jar.Cookies(url) {
		if c.Name == "sid" {
			sid = c.Value
		}
		cookies = append(cookies, Cookie{Host: url.Host, Scheme: "https", Name: c.Name, Value: c.Value})
	}
	return sid, cookies
}

func (s *Session) Resource() ([]byte, error) {
	payload := []byte(`{"resourceType":{"sdpPolicy":{},"appList":{},"favoriteAppList":{},"featureCenter":{},"uemSpace":{"params":{"action":"login"}}}}`)
	data, _, err := request(s.ctx, s.client.HTTP, http.MethodPost, s.client.BaseURL+"/controller/v1/user/clientResource?"+s.params(nil).Encode(), bytes.NewReader(payload), map[string]string{"User-Agent": s.agent(), "Content-Type": "application/json;charset=utf-8", "x-csrf-token": s.csrf, "x-sdp-traceid": randomHex(8)})
	if err != nil {
		return nil, err
	}
	var response struct {
		Code *int `json:"code"`
		Data struct {
			AppList struct {
				Code *int `json:"code"`
				Data struct {
					Apps []json.RawMessage `json:"appInfo"`
				} `json:"data"`
			} `json:"appList"`
		} `json:"data"`
	}
	if json.Unmarshal(data, &response) != nil || response.Code == nil || response.Data.AppList.Data.Apps == nil {
		return nil, ErrInvalidResponse
	}
	if *response.Code != 0 || (response.Data.AppList.Code != nil && *response.Data.AppList.Code != 0) {
		return nil, ErrRejected
	}
	return data, nil
}
