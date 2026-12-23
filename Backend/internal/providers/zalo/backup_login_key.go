package zalo

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/md5"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/amrakk/zcago/config"
	"github.com/amrakk/zcago/session"
)

const (
	zaloPCType  uint = 23
	zaloWebType uint = 30
)

func splitEvenOdd(s string) (even, odd string) {
	var e, o strings.Builder
	for i := 0; i < len(s); i++ {
		if i%2 == 0 {
			e.WriteByte(s[i])
		} else {
			o.WriteByte(s[i])
		}
	}
	return e.String(), o.String()
}

func reverseString(s string) string {
	b := []byte(s)
	for i, j := 0, len(b)-1; i < j; i, j = i+1, j-1 {
		b[i], b[j] = b[j], b[i]
	}
	return string(b)
}

func deriveLoginEncKey(zcid, zcidExt string) (string, bool) {
	sum := md5.Sum([]byte(zcidExt))
	extUpper := strings.ToUpper(hex.EncodeToString(sum[:]))
	evenE, _ := splitEvenOdd(extUpper)
	evenI, oddI := splitEvenOdd(zcid)
	if len(evenE) < 8 || len(evenI) < 12 || len(oddI) < 12 {
		return "", false
	}
	revOdd := reverseString(oddI)
	return evenE[:8] + evenI[:12] + revOdd[:12], true
}

func aesCBCHex(key, plain []byte) (string, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return "", err
	}
	pad := aes.BlockSize - len(plain)%aes.BlockSize
	buf := make([]byte, len(plain)+pad)
	copy(buf, plain)
	for i := len(plain); i < len(buf); i++ {
		buf[i] = byte(pad)
	}
	cipher.NewCBCEncrypter(block, make([]byte, aes.BlockSize)).CryptBlocks(buf, buf)
	return strings.ToUpper(hex.EncodeToString(buf)), nil
}

func signLoginParams(typeStr string, params map[string]any) string {
	keys := make([]string, 0, len(params))
	for k := range params {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var b strings.Builder
	b.WriteString("zsecure")
	b.WriteString(typeStr)
	for _, k := range keys {
		b.WriteString(fmt.Sprint(params[k]))
	}
	sum := md5.Sum([]byte(b.String()))
	return hex.EncodeToString(sum[:])
}

// fetchLoginInfoDKey calls GET /api/login/getLoginInfo with an explicit client
// type (23 for Zalo PC export key, 30 for web fallback), matching
// zalolite re-notes/71_pc_export_key_from_login_info.md.
func fetchLoginInfoDKey(ctx context.Context, sc session.Context, apiType uint) (string, error) {
	now := time.Now().UnixMilli()
	zcidPlain := fmt.Sprintf("%d,%s,%d", apiType, sc.IMEI(), now)
	zcid, err := aesCBCHex([]byte(config.DefaultZCIDKey), []byte(zcidPlain))
	if err != nil {
		return "", err
	}
	extBuf := make([]byte, 5)
	_, _ = rand.Read(extBuf)
	zcidExt := hex.EncodeToString(extBuf)
	encKey, ok := deriveLoginEncKey(zcid, zcidExt)
	if !ok {
		return "", fmt.Errorf("derive_key_failed")
	}
	payload, err := json.Marshal(map[string]any{
		"computer_name": config.DefaultComputerName,
		"imei":          sc.IMEI(),
		"language":      sc.Language(),
		"ts":            now,
	})
	if err != nil {
		return "", err
	}
	encParams, err := sealParams([]byte(encKey), payload)
	if err != nil {
		return "", err
	}
	qMap := map[string]any{
		"zcid":           zcid,
		"zcid_ext":       zcidExt,
		"enc_ver":        "v2",
		"params":         encParams,
		"type":           apiType,
		"client_version": sc.APIVersion(),
	}
	qMap["signkey"] = signLoginParams("getlogininfo", qMap)

	hosts := []string{"https://wpa.chat.zalo.me", "https://wpa.zaloapp.com"}
	if auth := sc.GetZpwService("auth"); len(auth) > 0 {
		hosts = append([]string{strings.TrimRight(auth[0], "/")}, hosts...)
	}
	client := &http.Client{
		Jar:           sc.CookieJar(),
		Timeout:       15 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	var lastErr error
	for _, host := range hosts {
		u, err := url.Parse(host + "/api/login/getLoginInfo")
		if err != nil || u.Scheme != "https" || !trustedZaloService(u.Hostname()) {
			continue
		}
		q := u.Query()
		for k, v := range qMap {
			q.Set(k, fmt.Sprint(v))
		}
		q.Set("nretry", "0")
		u.RawQuery = q.Encode()
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
		if err != nil {
			lastErr = err
			continue
		}
		req.Header.Set("User-Agent", sc.UserAgent())
		req.Header.Set("Referer", "https://chat.zalo.me/")
		req.Header.Set("Origin", "https://chat.zalo.me")
		resp, err := client.Do(req)
		if err != nil {
			lastErr = err
			continue
		}
		body, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
		resp.Body.Close()
		if err != nil || resp.StatusCode != 200 {
			lastErr = fmt.Errorf("status_%s", strconv.Itoa(resp.StatusCode))
			continue
		}
		var outer responseEnvelope
		if json.Unmarshal(body, &outer) != nil || outer.Code != 0 {
			lastErr = fmt.Errorf("code_%d", outer.Code)
			continue
		}
		var encrypted string
		var innerBytes []byte
		if json.Unmarshal(outer.Data, &encrypted) == nil && encrypted != "" {
			innerBytes, err = openPayload([]byte(encKey), encrypted)
			if err != nil {
				lastErr = err
				continue
			}
		} else {
			innerBytes = outer.Data
		}
		var inner struct {
			ErrorCode int `json:"error_code"`
			Data      struct {
				DKey string `json:"dkey"`
				UIN  string `json:"uin"`
			} `json:"data"`
			DKey string `json:"dkey"`
		}
		if json.Unmarshal(innerBytes, &inner) != nil {
			lastErr = fmt.Errorf("invalid_inner")
			continue
		}
		dkey := strings.TrimSpace(inner.Data.DKey)
		if dkey == "" {
			dkey = strings.TrimSpace(inner.DKey)
		}
		if len(dkey) >= 13 {
			return dkey, nil
		}
		lastErr = fmt.Errorf("missing_dkey")
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("login_info_failed")
	}
	return "", lastErr
}
