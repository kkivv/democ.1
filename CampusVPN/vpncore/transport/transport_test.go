package transport

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"goldenage/x/vpncore/security"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func cert(t *testing.T) (tls.Certificate, string) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	template := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "synthetic"}, IPAddresses: []net.IP{net.IPv4(127, 0, 0, 1)},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour), KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	parsed, _ := x509.ParseCertificate(der)
	digest := sha256.Sum256(parsed.RawSubjectPublicKeyInfo)
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}, hex.EncodeToString(digest[:])
}

func TestPinnedTransportAndMismatch(t *testing.T) {
	certificate, digest := cert(t)
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, "ok") }))
	server.TLS = &tls.Config{Certificates: []tls.Certificate{certificate}}
	server.StartTLS()
	defer server.Close()
	pin, _ := security.ParsePin(digest)
	d := NewDirectDialer()
	base := "https://" + server.Listener.Addr().String()
	c, err := New(Config{BaseURL: base, Pin: pin, Dial: d.DialContext, Timeout: time.Second})
	if err != nil {
		t.Fatal(err)
	}
	resp, err := c.HTTP.Get(base)
	if err != nil {
		t.Fatal(err)
	}
	io.Copy(io.Discard, resp.Body)
	resp.Body.Close()
	if _, err := c.HTTP.Get("https://other.invalid"); err == nil {
		t.Fatal("foreign origin accepted")
	}
	c.Close()
	wrong, _ := security.ParsePin(strings.Repeat("0", 64))
	c, _ = New(Config{BaseURL: base, Pin: wrong, Dial: d.DialContext, Timeout: time.Second})
	defer c.Close()
	if _, err := c.HTTP.Get(base); err == nil {
		t.Fatal("pinned mismatch accepted")
	}
}
