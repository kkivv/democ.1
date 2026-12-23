package auth

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strconv"
	"strings"
)

const challengeSalt = "OrHWuJz7gku5awmVb5w1sKTmfeCWHmzokBxmn0sn0faIcv1G10PdrbbRGKBrrZ3m"
const signatureSalt = "3uW5IEy8KwDaOMK8uw1TmNr50U3aK1Qdu8b6vopXxGstzan3AJXxVNR6piuKi5Nq"

func verifyAntiMITM(data antiMITM) error {
	if data.DevicePubKeyMod == "" || data.DevicePubKeyExp == "" || data.Challenge == "" || data.EncryptedChallenge == "" {
		return errors.New("ANTI_MITM_INCOMPLETE")
	}
	material := sha256.Sum256([]byte(data.DevicePubKeyMod + data.DevicePubKeyExp + challengeSalt))
	block, err := aes.NewCipher(material[:aes.BlockSize])
	if err != nil {
		return err
	}
	padded := pkcs7([]byte(data.Challenge), aes.BlockSize)
	actual := make([]byte, len(padded))
	cipher.NewCBCEncrypter(block, material[aes.BlockSize:]).CryptBlocks(actual, padded)
	if subtle.ConstantTimeCompare([]byte(strings.ToUpper(hex.EncodeToString(actual))), []byte(data.EncryptedChallenge)) != 1 {
		return errors.New("ANTI_MITM_CHALLENGE")
	}
	if data.MITMSignature == "" || len(data.raw) == 0 {
		return errors.New("ANTI_MITM_SIGNATURE")
	}
	keys := signatureKey(data)
	raw, err := originData(data.raw)
	if err != nil {
		return err
	}
	mac := hmac.New(sha256.New, keys)
	mac.Write([]byte(raw))
	if subtle.ConstantTimeCompare([]byte(strings.ToUpper(hex.EncodeToString(mac.Sum(nil)))), []byte(strings.ToUpper(data.MITMSignature))) != 1 {
		return errors.New("ANTI_MITM_SIGNATURE")
	}
	if data.Enable != 1 {
		return nil
	}
	if data.AntiMITMRequest {
		return errors.New("ANTI_MITM_REQUEST_UNSUPPORTED")
	}
	return errors.New("ANTI_MITM_CERTIFICATE_REQUIRES_TLS_PEER")
}

func signatureKey(data antiMITM) []byte {
	first := sha256.Sum256([]byte(data.DevicePubKeyMod + data.DevicePubKeyExp + signatureSalt))
	second := sha256.Sum256([]byte(strings.ToUpper(hex.EncodeToString(first[:])) + data.Challenge))
	key := make([]byte, 32)
	for i := range key {
		key[i] = first[i] ^ second[i]
	}
	return key
}
func originData(raw []byte) (string, error) {
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	var value any
	if dec.Decode(&value) != nil {
		return "", errors.New("ANTI_MITM_JSON")
	}
	fields := map[string]string{}
	walk(value, fields)
	keys := make([]string, 0, len(fields))
	for k := range fields {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	parts := make([]string, 0, len(keys))
	for _, k := range keys {
		parts = append(parts, k+":"+fields[k])
	}
	return strings.Join(parts, "&"), nil
}
func walk(value any, fields map[string]string) {
	switch v := value.(type) {
	case map[string]any:
		for k, child := range v {
			if k == "mitmSig" {
				continue
			}
			switch child.(type) {
			case map[string]any, []any:
				walk(child, fields)
			default:
				fields[k] = scalar(child)
			}
		}
	case []any:
		for _, child := range v {
			walk(child, fields)
		}
	}
}
func scalar(v any) string {
	switch x := v.(type) {
	case string:
		return x
	case bool:
		return strconv.FormatBool(x)
	case json.Number:
		return x.String()
	case nil:
		return "null"
	default:
		return fmt.Sprint(x)
	}
}
func pkcs7(plain []byte, block int) []byte {
	n := block - len(plain)%block
	out := make([]byte, len(plain)+n)
	copy(out, plain)
	for i := len(plain); i < len(out); i++ {
		out[i] = byte(n)
	}
	return out
}
