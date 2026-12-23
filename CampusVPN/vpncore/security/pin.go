// Package security contains the certificate pinning used by the VPN protocol.
package security

import (
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"encoding/hex"
	"errors"
	"strings"
	"time"
)

var ErrMismatch = errors.New("SPKI_MISMATCH")

// Pin is an immutable server SPKI policy. An empty Pin keeps the system CA
// validation enabled; a non-empty Pin accepts only the listed leaf SPKIs and
// additionally checks certificate validity.
type Pin struct{ values map[string]struct{} }

func ParsePin(value string) (Pin, error) {
	normalized := strings.FieldsFunc(strings.ToLower(strings.TrimSpace(value)), func(r rune) bool {
		return r == ',' || r == ' ' || r == '\n' || r == '\r' || r == '\t'
	})
	result := Pin{values: make(map[string]struct{}, len(normalized))}
	for _, item := range normalized {
		if len(item) != sha256.Size*2 {
			return Pin{}, errors.New("SPKI_INVALID")
		}
		if _, err := hex.DecodeString(item); err != nil {
			return Pin{}, errors.New("SPKI_INVALID")
		}
		result.values[item] = struct{}{}
	}
	return result, nil
}

func (p Pin) Configured() bool { return len(p.values) != 0 }

func (p Pin) Apply(config *tls.Config) *tls.Config {
	var result *tls.Config
	if config == nil {
		result = &tls.Config{}
	} else {
		result = config.Clone()
	}
	if result.MinVersion < tls.VersionTLS12 {
		result.MinVersion = tls.VersionTLS12
	}
	result.KeyLogWriter = nil
	if len(p.values) == 0 {
		result.InsecureSkipVerify = false
		return result
	}
	result.InsecureSkipVerify = true
	previous := result.VerifyConnection
	result.VerifyConnection = func(state tls.ConnectionState) error {
		if len(state.PeerCertificates) == 0 {
			return errors.New("SPKI_NO_CERTIFICATE")
		}
		certificate := state.PeerCertificates[0]
		digest := sha256.Sum256(certificate.RawSubjectPublicKeyInfo)
		if _, ok := p.values[hex.EncodeToString(digest[:])]; !ok {
			return ErrMismatch
		}
		now := time.Now()
		if result.Time != nil {
			now = result.Time()
		}
		if now.Before(certificate.NotBefore) || now.After(certificate.NotAfter) {
			return ErrMismatch
		}
		if previous != nil {
			return previous(state)
		}
		return nil
	}
	return result
}

func EqualPin(a, b []byte) bool { return subtle.ConstantTimeCompare(a, b) == 1 }
