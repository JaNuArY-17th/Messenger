package zalo

import (
	"crypto/md5"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"sort"
	"strings"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

// Build the desktop login-info request used when Zalo requires a PC session
// for a group call. This is invoked only after a group request returns status 2.
func groupDesktopParams(imei, computer, nonce string, now int64) (url.Values, error) {
	zcid64, err := sealParams([]byte("3FC4F0D2AB50057BCE0D90D9187A22B1"), []byte(fmt.Sprintf("24,%s,%d", imei, now)))
	if err != nil {
		return nil, err
	}
	raw, err := base64.StdEncoding.DecodeString(zcid64)
	if err != nil {
		return nil, err
	}
	zcid := strings.ToUpper(hex.EncodeToString(raw))
	digest := md5.Sum([]byte(nonce))
	hash := strings.ToUpper(hex.EncodeToString(digest[:]))
	even := func(s string) string {
		var b strings.Builder
		for i := 0; i < len(s); i += 2 {
			b.WriteByte(s[i])
		}
		return b.String()
	}
	var odd strings.Builder
	for i := len(zcid) - 1; i >= 1; i-- {
		if i%2 == 1 {
			odd.WriteByte(zcid[i])
		}
	}
	key := []byte(even(hash)[:8] + even(zcid)[:12] + odd.String()[:12])
	payload, err := json.Marshal(map[string]any{"imei": imei, "computer_name": computer, "language": "vi", "ts": now})
	if err != nil {
		return nil, err
	}
	encrypted, err := sealParams(key, payload)
	if err != nil {
		return nil, err
	}
	fields := map[string]string{"client_version": "665", "enc_ver": "v2", "params": encrypted, "type": "24", "zcid": zcid, "zcid_ext": nonce}
	keys := make([]string, 0, len(fields))
	for k := range fields {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	sign := "zsecuregetlogininfo"
	for _, k := range keys {
		sign += fields[k]
	}
	sum := md5.Sum([]byte(sign))
	fields["signkey"] = hex.EncodeToString(sum[:])
	q := url.Values{}
	for k, v := range fields {
		q.Set(k, v)
	}
	q.Set("nretry", "0")
	return q, nil
}

func (s *state) groupDesktopSession(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	sc, err := c.GetContext()
	if err != nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	nonce := make([]byte, 5)
	if _, err = rand.Read(nonce); err != nil {
		http.Error(w, "Cannot prepare session", 500)
		return
	}
	computer, _ := os.Hostname()
	params, err := groupDesktopParams(sc.IMEI(), computer, hex.EncodeToString(nonce), time.Now().Unix())
	if err != nil {
		http.Error(w, "Cannot prepare session", 500)
		return
	}
	client := &http.Client{Jar: sc.CookieJar(), Timeout: 20 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	for _, host := range []string{"https://wpa.zaloapp.com", "https://wpa.chat.zalo.me"} {
		req, err := http.NewRequestWithContext(r.Context(), "GET", host+"/api/login/getLoginInfo?"+params.Encode(), nil)
		if err != nil {
			continue
		}
		req.Header.Set("User-Agent", sc.UserAgent())
		resp, err := client.Do(req)
		if err != nil {
			continue
		}
		body, readErr := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
		resp.Body.Close()
		var envelope responseEnvelope
		if resp.StatusCode == 200 && readErr == nil && json.Unmarshal(body, &envelope) == nil && envelope.Code == 0 {
			httpapi.WriteJSON(w, map[string]bool{"ready": true})
			return
		}
	}
	http.Error(w, "Desktop session unavailable", 502)
}
