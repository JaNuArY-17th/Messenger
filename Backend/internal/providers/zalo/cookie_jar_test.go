package zalo

import (
	"encoding/json"
	"net/http"
	"net/url"
	"testing"
	"time"

	"github.com/amrakk/zcago"
)

func TestTrackingCookieJarPreservesDomainForSubdomains(t *testing.T) {
	jar := newTrackingCookieJar()
	loginURL, _ := url.Parse("https://id.zalo.me/account/login")
	jar.SetCookies(loginURL, []*http.Cookie{
		{
			Name:     "zpsid",
			Value:    "secret-zpsid",
			Domain:   ".zalo.me",
			Path:     "/",
			Secure:   true,
			HttpOnly: true,
			Expires:  time.Now().Add(24 * time.Hour),
		},
		{
			Name:     "zpw_sek",
			Value:    "secret-sek",
			Domain:   ".chat.zalo.me",
			Path:     "/",
			Secure:   true,
			HttpOnly: true,
			Expires:  time.Now().Add(24 * time.Hour),
		},
	})

	cred := zcago.NewCredentials("imei-123", zcago.NewCookieArray(jar.Snapshot()), "UA", nil)
	raw, err := json.Marshal(cred)
	if err != nil {
		t.Fatal(err)
	}

	var restoredCred zcago.Credentials
	if err := json.Unmarshal(raw, &restoredCred); err != nil {
		t.Fatal(err)
	}
	restoredJar := newTrackingCookieJar()
	restoredJar.Restore(restoredCred.Cookie.GetCookies())

	wpaURL, _ := url.Parse("https://wpa.chat.zalo.me/api/login/getLoginInfo")
	wpaCookies := restoredJar.Cookies(wpaURL)
	found := map[string]string{}
	for _, c := range wpaCookies {
		found[c.Name] = c.Value
	}
	if found["zpsid"] != "secret-zpsid" {
		t.Fatalf("expected zpsid to be sent to wpa.chat.zalo.me, got %v", found)
	}
	if found["zpw_sek"] != "secret-sek" {
		t.Fatalf("expected zpw_sek to be sent to wpa.chat.zalo.me, got %v", found)
	}
}

func TestTrackingCookieJarMigratesLegacyEmptyDomainCookies(t *testing.T) {
	legacy := []zcago.Cookie{
		{Name: "zpsid", Value: "legacy-sid", Domain: "", Path: "", Session: true},
	}
	jar := newTrackingCookieJar()
	jar.Restore(legacy)

	wpaURL, _ := url.Parse("https://wpa.chat.zalo.me/api/login/getLoginInfo")
	cookies := jar.Cookies(wpaURL)
	if len(cookies) != 1 || cookies[0].Name != "zpsid" || cookies[0].Value != "legacy-sid" {
		t.Fatalf("expected legacy empty-domain cookie to be sent to wpa.chat.zalo.me, got %+v", cookies)
	}
}

func TestTrackingCookieJarDeletesExpiredCookie(t *testing.T) {
	jar := newTrackingCookieJar()
	u, _ := url.Parse("https://chat.zalo.me/")
	jar.SetCookies(u, []*http.Cookie{
		{Name: "temp", Value: "1", Domain: ".zalo.me", Path: "/"},
	})
	if len(jar.Snapshot()) != 1 {
		t.Fatalf("expected 1 cookie before deletion")
	}
	jar.SetCookies(u, []*http.Cookie{
		{Name: "temp", Value: "", Domain: ".zalo.me", Path: "/", MaxAge: -1},
	})
	if len(jar.Snapshot()) != 0 {
		t.Fatalf("expected cookie to be deleted when MaxAge < 0")
	}
}
