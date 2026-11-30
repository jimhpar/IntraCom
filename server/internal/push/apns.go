package push

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"log"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"
)

var (
	tokenMu     sync.Mutex
	cachedJWT   string
	cachedJWTAt time.Time
	httpClient  = &http.Client{Timeout: 8 * time.Second}
)

// IsAPNSConfigured returns true when Apple APNs VoIP push credentials are present in env.
func IsAPNSConfigured() bool {
	keyID := strings.TrimSpace(os.Getenv("APNS_KEY_ID"))
	teamID := strings.TrimSpace(os.Getenv("APNS_TEAM_ID"))
	keyPath := strings.TrimSpace(os.Getenv("APNS_KEY_PATH"))
	keyB64 := strings.TrimSpace(os.Getenv("APNS_KEY_BASE64"))
	return keyID != "" && teamID != "" && (keyPath != "" || keyB64 != "")
}

func loadPrivateKey() (*ecdsa.PrivateKey, error) {
	var pemBytes []byte
	if b64 := strings.TrimSpace(os.Getenv("APNS_KEY_BASE64")); b64 != "" {
		decoded, err := base64.StdEncoding.DecodeString(b64)
		if err != nil {
			return nil, err
		}
		pemBytes = decoded
	} else if p := strings.TrimSpace(os.Getenv("APNS_KEY_PATH")); p != "" {
		b, err := os.ReadFile(p)
		if err != nil {
			return nil, err
		}
		pemBytes = b
	} else {
		return nil, fmt.Errorf("no APNs key configured")
	}

	block, _ := pem.Decode(pemBytes)
	if block == nil {
		return nil, fmt.Errorf("invalid APNs PEM key")
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, err
	}
	ecKey, ok := parsed.(*ecdsa.PrivateKey)
	if !ok {
		return nil, fmt.Errorf("APNs key is not ECDSA")
	}
	return ecKey, nil
}

func getAPNSJWT() (string, error) {
	tokenMu.Lock()
	defer tokenMu.Unlock()

	if cachedJWT != "" && time.Since(cachedJWTAt) < 45*time.Minute {
		return cachedJWT, nil
	}

	key, err := loadPrivateKey()
	if err != nil {
		return "", err
	}

	headerJSON, _ := json.Marshal(map[string]string{
		"alg": "ES256",
		"kid": strings.TrimSpace(os.Getenv("APNS_KEY_ID")),
	})
	claimsJSON, _ := json.Marshal(map[string]interface{}{
		"iss": strings.TrimSpace(os.Getenv("APNS_TEAM_ID")),
		"iat": time.Now().Unix(),
	})

	enc := base64.RawURLEncoding
	unsigned := enc.EncodeToString(headerJSON) + "." + enc.EncodeToString(claimsJSON)
	hash := sha256.Sum256([]byte(unsigned))

	r, s, err := ecdsa.Sign(rand.Reader, key, hash[:])
	if err != nil {
		return "", err
	}
	sig := make([]byte, 64)
	rBytes := r.Bytes()
	sBytes := s.Bytes()
	copy(sig[32-len(rBytes):32], rBytes)
	copy(sig[64-len(sBytes):64], sBytes)

	cachedJWT = unsigned + "." + enc.EncodeToString(sig)
	cachedJWTAt = time.Now()
	return cachedJWT, nil
}

// SendVoipPush sends an APNs VoIP PushKit notification to wake an iOS device for an incoming call.
func SendVoipPush(deviceToken, callerName, callerNumber, callType string) error {
	if !IsAPNSConfigured() || strings.TrimSpace(deviceToken) == "" {
		return fmt.Errorf("apns not configured or empty token")
	}
	jwtTok, err := getAPNSJWT()
	if err != nil {
		return err
	}

	bundleID := strings.TrimSpace(os.Getenv("APNS_BUNDLE_ID"))
	if bundleID == "" {
		bundleID = "com.intracom.intracomApp"
	}
	host := "https://api.sandbox.push.apple.com"
	if strings.EqualFold(strings.TrimSpace(os.Getenv("APNS_PRODUCTION")), "true") {
		host = "https://api.push.apple.com"
	}

	payload, _ := json.Marshal(map[string]interface{}{
		"aps":         map[string]interface{}{"content-available": 1},
		"caller_name": callerName,
		"from":        callerNumber,
		"call_type":   callType,
	})

	url := fmt.Sprintf("%s/3/device/%s", host, strings.TrimSpace(deviceToken))
	req, err := http.NewRequest(http.MethodPost, url, bytes.NewReader(payload))
	if err != nil {
		return err
	}
	req.Header.Set("authorization", "bearer "+jwtTok)
	req.Header.Set("apns-topic", bundleID+".voip")
	req.Header.Set("apns-push-type", "voip")
	req.Header.Set("apns-priority", "10")
	req.Header.Set("apns-expiration", "0")
	req.Header.Set("content-type", "application/json")

	resp, err := httpClient.Do(req)
	if err != nil {
		log.Printf("[APNs] VoIP push request failed: %v", err)
		return err
	}
	defer resp.Body.Close()

	if resp.StatusCode >= 300 {
		log.Printf("[APNs] VoIP push rejected (%d) for %s", resp.StatusCode, callerNumber)
		return fmt.Errorf("apns status %d", resp.StatusCode)
	}
	log.Printf("[APNs] Sent VoIP push to wake %s", callerNumber)
	return nil
}
