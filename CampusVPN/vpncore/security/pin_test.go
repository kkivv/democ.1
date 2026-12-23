package security

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"errors"
	"math/big"
	"strings"
	"testing"
	"time"
)

func TestPinValidationAndConfiguration(t *testing.T) {
	if _, err := ParsePin(""); err != nil {
		t.Fatal("empty system validation pin rejected")
	}
	for _, value := range []string{"abc", strings.Repeat("z", 64)} {
		if _, err := ParsePin(value); err == nil {
			t.Fatal("invalid pin accepted")
		}
	}
	value := strings.Repeat("0", 64)
	pin, err := ParsePin(value)
	if err != nil || !pin.Configured() {
		t.Fatal("valid pin", err)
	}
	configured := pin.Apply(&tls.Config{MinVersion: tls.VersionTLS10})
	if !configured.InsecureSkipVerify || configured.VerifyConnection == nil || configured.MinVersion < tls.VersionTLS12 {
		t.Fatal("pinned TLS settings")
	}
	system := Pin{}.Apply(nil)
	if system.InsecureSkipVerify || system.VerifyConnection != nil || system.MinVersion < tls.VersionTLS12 {
		t.Fatal("empty pin did not retain public PKI validation")
	}
	if !EqualPin([]byte("same"), []byte("same")) || EqualPin([]byte("same"), []byte("diff")) {
		t.Fatal("constant comparison")
	}

	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	template := &x509.Certificate{SerialNumber: big.NewInt(1), NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour)}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	certificate, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	digest := sha256.Sum256(certificate.RawSubjectPublicKeyInfo)
	actual, _ := ParsePin(hex.EncodeToString(digest[:]))
	verify := actual.Apply(nil).VerifyConnection
	state := tls.ConnectionState{PeerCertificates: []*x509.Certificate{certificate}}
	if err := verify(state); err != nil {
		t.Fatal("matching SPKI rejected", err)
	}
	if err := configured.VerifyConnection(state); !errors.Is(err, ErrMismatch) {
		t.Fatal("matching digest accepted by wrong pin", err)
	}
	if err := verify(tls.ConnectionState{}); err == nil {
		t.Fatal("empty certificate accepted")
	}
}
