package zalo

import (
	"context"
	"crypto/md5"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"sort"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/amrakk/zcago"
	"github.com/amrakk/zcago/config"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

const passwordLoginURL = "https://wpa.zaloapp.com/api/login/loginByPasswv2"
const passwordParamKey = "3FC4F0D2AB50057BCE0D90D9187A22B1"

func passwordEncrypt(phone, imei, password, salt string) (string, error) {
	digest := sha256.Sum256([]byte("9fc5vEW3-" + phone + "-" + imei + "-" + salt))
	hash := strings.ToUpper(hex.EncodeToString(digest[:]))
	var even, odd []byte
	for i := 0; i < len(hash); i += 2 {
		even = append(even, hash[i])
		odd = append(odd, hash[i+1])
	}
	for i, j := 0, len(odd)-1; i < j; i, j = i+1, j-1 {
		odd[i], odd[j] = odd[j], odd[i]
	}
	chars := []rune(password)
	for i, j := 0, len(chars)-1; i < j; i, j = i+1, j-1 {
		chars[i], chars[j] = chars[j], chars[i]
	}
	return sealParams(append(even[:16], odd[:16]...), []byte(salt+string(chars)))
}

func passwordParamCipher(imei string, launch int64, ext string, payload any) (url.Values, []byte, error) {
	encoded, err := sealParams([]byte(passwordParamKey), []byte(fmt.Sprintf("30,%s,%d", imei, launch)))
	if err != nil {
		return nil, nil, err
	}
	cipherBytes, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		return nil, nil, err
	}
	zcid := strings.ToUpper(hex.EncodeToString(cipherBytes))
	md := md5.Sum([]byte(ext))
	hash := strings.ToUpper(hex.EncodeToString(md[:]))
	var n, a, odd []byte
	for i := 0; i < len(hash); i += 2 {
		n = append(n, hash[i])
	}
	for i := 0; i < len(zcid); i += 2 {
		a = append(a, zcid[i])
		odd = append(odd, zcid[i+1])
	}
	if len(a) < 12 || len(odd) < 12 {
		return nil, nil, errors.New("invalid cipher")
	}
	for i, j := 0, len(odd)-1; i < j; i, j = i+1, j-1 {
		odd[i], odd[j] = odd[j], odd[i]
	}
	key := []byte(string(n[:8]) + string(a[:12]) + string(odd[:12]))
	raw, err := json.Marshal(payload)
	if err != nil {
		return nil, nil, err
	}
	encrypted, err := sealParams(key, raw)
	if err != nil {
		return nil, nil, err
	}
	fields := map[string]string{"client_version": "694", "enc_ver": "v2", "params": encrypted, "type": "30", "zcid": zcid, "zcid_ext": ext}
	keys := make([]string, 0, len(fields))
	for k := range fields {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var signed strings.Builder
	signed.WriteString("zsecureloginbypasswv2")
	q := url.Values{}
	for _, k := range keys {
		signed.WriteString(fields[k])
		q.Set(k, fields[k])
	}
	sig := md5.Sum([]byte(signed.String()))
	q.Set("signkey", hex.EncodeToString(sig[:]))
	q.Set("ref", "https://chat.zalo.me")
	return q, key, nil
}

func passwordRandomHex(n int) (string, error) {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}
func passwordIMEI(userAgent string) (string, error) {
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	hash := md5.Sum([]byte(userAgent))
	return fmt.Sprintf("%x-%x-%x-%x-%x-%x", b[:4], b[4:6], b[6:8], b[8:10], b[10:], hash), nil
}

type passwordLoginError struct{ code int }

func (e passwordLoginError) Error() string { return fmt.Sprintf("Zalo login rejected (%d)", e.code) }

// Only the caller's explicit sign-in action invokes this request. No password,
// encrypted payload, or cookie is written to logs or the local database.
func requestPasswordLogin(ctx context.Context, client *http.Client, endpoint, ua, imei, phone, password, iso string) error {
	salt, err := passwordRandomHex(4)
	if err != nil {
		return err
	}
	ext, err := passwordRandomHex(5)
	if err != nil {
		return err
	}
	encrypted, err := passwordEncrypt(phone, imei, password, salt)
	if err != nil {
		return err
	}
	payload := map[string]any{"phone_num": phone, "iso_country_code": iso, "password": encrypted, "salt": salt,
		"cptch_token": "", "cptch_answer": "", "make_answer": 0, "language": "en", "logged_uids": nil,
		"computer_name": "DESKTOP", "imei": imei}
	query, key, err := passwordParamCipher(imei, time.Now().Unix(), ext, payload)
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, "POST", endpoint+"?"+query.Encode(), nil)
	if err != nil {
		return err
	}
	req.Header.Set("User-Agent", ua)
	req.Header.Set("Origin", "https://chat.zalo.me")
	req.Header.Set("Referer", "https://chat.zalo.me/")
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := client.Do(req)
	if err != nil {
		return errors.New("Zalo login connection failed")
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return errors.New("Zalo login unavailable")
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, (1<<20)+1))
	if err != nil || len(raw) > 1<<20 {
		return errors.New("Invalid Zalo login response")
	}
	var outer responseEnvelope
	if json.Unmarshal(raw, &outer) != nil {
		return errors.New("Invalid Zalo login response")
	}
	if outer.Code != 0 {
		return passwordLoginError{outer.Code}
	}
	configData := outer.Data
	var data string
	if json.Unmarshal(outer.Data, &data) == nil && data != "" {
		plain, e := openPayload(key, data)
		if e != nil {
			return e
		}
		var inner responseEnvelope
		if json.Unmarshal(plain, &inner) != nil {
			return errors.New("Invalid Zalo login response")
		}
		if inner.Code != 0 {
			return passwordLoginError{inner.Code}
		}
		configData = inner.Data
	}
	// Password login can return zpw_sek in the response instead of setting
	// it on the web domains used by the SDK. Zalolite installs this token
	// as a host-only cookie for each Zalo service before getLoginInfo.
	var cfg struct {
		Sek     string `json:"zpw_sek"`
		Account struct {
			Sek string `json:"zpw_sek"`
		} `json:"account"`
	}
	if json.Unmarshal(configData, &cfg) == nil && client.Jar != nil {
		sek := cfg.Sek
		if sek == "" {
			sek = cfg.Account.Sek
		}
		if sek != "" && !strings.ContainsAny(sek, "\r\n;") {
			for _, host := range []string{
				"https://chat.zalo.me", "https://wpa.zaloapp.com", "https://wpa.chat.zalo.me",
				"https://tt-sticker-wpa.chat.zalo.me", "https://tt-sticker-wpa.zaloapp.com",
				"https://sticker-wpa.chat.zalo.me",
			} {
				u, _ := url.Parse(host)
				client.Jar.SetCookies(u, []*http.Cookie{{Name: "zpw_sek", Value: sek, Path: "/", Secure: true}})
			}
		}
	}
	return nil
}

func (s *state) startPasswordLogin(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Phone    string `json:"phone"`
		Password string `json:"password"`
		ISO      string `json:"iso"`
	}
	if !decode(w, r, &in) {
		return
	}
	in.Phone = strings.TrimSpace(in.Phone)
	in.ISO = strings.ToUpper(strings.TrimSpace(in.ISO))
	if len(in.Phone) < 8 || len(in.Phone) > 16 || strings.Trim(in.Phone, "0123456789") != "" ||
		len(in.Password) == 0 || utf8.RuneCountInString(in.Password) > 256 || len(in.ISO) != 2 ||
		in.ISO[0] < 'A' || in.ISO[0] > 'Z' || in.ISO[1] < 'A' || in.ISO[1] > 'Z' {
		http.Error(w, "Invalid login fields", 400)
		return
	}
	s.authMu.Lock()
	defer s.authMu.Unlock()
	s.mu.Lock()
	if s.client != nil || s.qrCancel != nil {
		s.mu.Unlock()
		http.Error(w, "Login already active", 409)
		return
	}
	ctx, cancel := context.WithTimeout(s.ctx, 90*time.Second)
	s.attempt++
	attempt := s.attempt
	s.qrCancel = cancel
	s.qrState = "password_pending"
	s.qrImage = ""
	s.authFailure = ""
	s.mu.Unlock()
	go func() {
		defer cancel()
		var loginErr error
		ua := config.DefaultUserAgent
		imei, e := passwordIMEI(ua)
		if e != nil {
			loginErr = e
		}
		sdk, jar := newSDK()
		if loginErr == nil {
			client := &http.Client{Jar: jar, Timeout: 30 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
			loginErr = requestPasswordLogin(ctx, client, passwordLoginURL, ua, imei, in.Phone, in.Password, in.ISO)
		}
		if loginErr == nil && ctx.Err() == nil {
			cred := zcago.Credentials{IMEI: imei, UserAgent: ua}
			var client zcago.API
			client, loginErr = sdk.Login(ctx, cred)
			if loginErr == nil {
				cookies := jar.Snapshot()
				if len(cookies) == 0 {
					loginErr = errors.New("No session cookies")
				} else {
					saved := zcago.NewCredentials(imei, zcago.NewCookieArray(cookies), ua, nil)
					var raw []byte
					raw, loginErr = json.Marshal(saved)
					if loginErr == nil {
						loginErr = s.activate(ctx, client, raw)
					}
				}
			}
		}
		s.mu.Lock()
		if s.attempt == attempt {
			s.qrCancel = nil
			if s.client == nil {
				s.qrState = "password_failed"
				s.authFailure = "Không thể đăng nhập bằng mật khẩu. Hãy kiểm tra thông tin hoặc dùng QR."
				var rejected passwordLoginError
				if errors.Is(loginErr, errAccountMismatch) || errors.Is(loginErr, errAccountDuplicate) {
					s.authFailure = loginErr.Error()
				} else if errors.As(loginErr, &rejected) {
					s.authFailure = fmt.Sprintf("Zalo từ chối đăng nhập (mã %d). Nếu cần CAPTCHA, hãy dùng QR.", rejected.code)
				}
			}
		}
		s.mu.Unlock()
	}()
	httpapi.WriteJSON(w, map[string]string{"state": "starting"})
}
