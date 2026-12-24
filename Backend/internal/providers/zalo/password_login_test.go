package zalo

import (
	"context"
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
)

func TestPasswordProtocolVectors(t *testing.T) {
	imei := "12345678-1234-4234-8234-123456789abc-0123456789abcdef0123456789abcdef"
	encrypted, err := passwordEncrypt("0912345678", imei, "Päss123!", "1234abcd")
	if err != nil || encrypted != "2ILIEPMwfYY+ZVMK+wtf6uhTiczEuwLYl4CREP1l2L4=" {
		t.Fatalf("password vector mismatch: %q %v", encrypted, err)
	}
	q, key, err := passwordParamCipher(imei, 1700000000, "0123456789", map[string]any{"a": 1})
	if err != nil {
		t.Fatal(err)
	}
	if string(key) != "715256B6A1C35F99C3EE804804CD9DC2" || q.Get("params") != "3x5jj8NgevjSPIcfOfbtlQ==" || q.Get("signkey") != "9f2d9e9a1a08e45ca4ef112e686eafe6" {
		t.Fatalf("cipher vector mismatch: key %s params %s signature %s", key, q.Get("params"), q.Get("signkey"))
	}
}

func TestPasswordLoginResponses(t *testing.T) {
	for _, tc := range []struct {
		name      string
		code      int
		encrypted bool
		wantError bool
	}{
		{"success", 0, true, false}, {"rejected", 123, false, true}, {"encrypted rejection", 456, true, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Method != "POST" || r.URL.Query().Get("signkey") == "" || strings.Contains(r.URL.RawQuery, "secret-password") {
					t.Error("invalid request")
				}
				q := r.URL.Query()
				var payload map[string]any
				// The launch timestamp only affects zcid. Derive the actual key from it.
				zcid, _ := hex.DecodeString(q.Get("zcid"))
				md := md5.Sum([]byte(q.Get("zcid_ext")))
				hash := strings.ToUpper(hex.EncodeToString(md[:]))
				var n, a, odd []byte
				for i := 0; i < len(hash); i += 2 {
					n = append(n, hash[i])
				}
				z := strings.ToUpper(hex.EncodeToString(zcid))
				for i := 0; i < len(z); i += 2 {
					a = append(a, z[i])
					odd = append(odd, z[i+1])
				}
				for i, j := 0, len(odd)-1; i < j; i, j = i+1, j-1 {
					odd[i], odd[j] = odd[j], odd[i]
				}
				key := []byte(string(n[:8]) + string(a[:12]) + string(odd[:12]))
				plain, err := openPayload(key, q.Get("params"))
				if err != nil || json.Unmarshal(plain, &payload) != nil || payload["phone_num"] != "0912345678" || payload["password"] == "secret-password" {
					t.Error("invalid encrypted payload")
				}
				if tc.encrypted {
					raw, _ := json.Marshal(map[string]any{"error_code": tc.code})
					encoded, _ := sealParams(key, raw)
					fmt.Fprintf(w, `{"error_code":0,"data":%q}`, encoded)
				} else {
					fmt.Fprintf(w, `{"error_code":%d}`, tc.code)
				}
			}))
			defer server.Close()
			err := requestPasswordLogin(context.Background(), server.Client(), server.URL, "test-agent", "test-device-identifier", "0912345678", "secret-password", "VN")
			if (err != nil) != tc.wantError {
				t.Fatalf("unexpected result %v", err)
			}
			if tc.wantError {
				var rejected passwordLoginError
				if !errors.As(err, &rejected) || rejected.code != tc.code {
					t.Fatalf("wrong rejection %v", err)
				}
			}
		})
	}
}

func TestPasswordLoginInstallsSessionCookie(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, `{"error_code":0,"data":{"account":{"zpw_sek":"test-session-token"}}}`)
	}))
	defer server.Close()
	client := server.Client()
	client.Jar = newTrackingCookieJar()
	if err := requestPasswordLogin(context.Background(), client, server.URL, "agent", "device", "0912345678", "password", "VN"); err != nil {
		t.Fatal(err)
	}
	for _, host := range []string{"https://chat.zalo.me", "https://wpa.chat.zalo.me", "https://wpa.zaloapp.com"} {
		u, _ := url.Parse(host)
		cookies := client.Jar.Cookies(u)
		if len(cookies) != 1 || cookies[0].Name != "zpw_sek" || cookies[0].Value != "test-session-token" {
			t.Fatalf("missing session cookie for %s", host)
		}
	}
}
