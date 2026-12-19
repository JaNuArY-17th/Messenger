package zalo

import (
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/amrakk/zcago"
	"github.com/amrakk/zcago/config"
)

type cookieKey struct {
	domain string
	path   string
	name   string
}

// trackingCookieJar wraps net/http/cookiejar.Jar so every Set-Cookie header
// retains its Domain, Path, HostOnly, Secure, HttpOnly, SameSite, and Expires
// metadata across process restarts. Standard cookiejar.Jar.Cookies(u) strips
// all attributes except Name and Value, which turned .zalo.me cookies into
// host-only chat.zalo.me cookies that were never sent to wpa.chat.zalo.me.
type trackingCookieJar struct {
	jar     *cookiejar.Jar
	mu      sync.Mutex
	entries map[cookieKey]zcago.Cookie
}

func newTrackingCookieJar() *trackingCookieJar {
	jar, _ := cookiejar.New(nil)
	return &trackingCookieJar{
		jar:     jar,
		entries: make(map[cookieKey]zcago.Cookie),
	}
}

func (t *trackingCookieJar) SetCookies(u *url.URL, cookies []*http.Cookie) {
	t.jar.SetCookies(u, cookies)
	if u == nil || len(cookies) == 0 {
		return
	}
	now := time.Now()
	t.mu.Lock()
	defer t.mu.Unlock()
	for _, hc := range cookies {
		if hc == nil || hc.Name == "" {
			continue
		}
		rawDomain := strings.TrimSpace(strings.ToLower(hc.Domain))
		hostOnly := false
		domain := rawDomain
		if domain == "" {
			hostOnly = true
			domain = strings.ToLower(u.Hostname())
		} else if !strings.HasPrefix(domain, ".") {
			domain = "." + domain
		}
		path := hc.Path
		if path == "" {
			path = "/"
		}
		key := cookieKey{domain: domain, path: path, name: hc.Name}
		if hc.MaxAge < 0 || (hc.MaxAge == 0 && !hc.Expires.IsZero() && hc.Expires.Before(now)) {
			delete(t.entries, key)
			continue
		}
		var ck zcago.Cookie
		ck.FromHTTPCookie(hc)
		ck.Domain = domain
		ck.Path = path
		ck.HostOnly = hostOnly
		ck.HTTPOnly = hc.HttpOnly
		t.entries[key] = ck
	}
}

func (t *trackingCookieJar) Cookies(u *url.URL) []*http.Cookie {
	return t.jar.Cookies(u)
}

func (t *trackingCookieJar) Snapshot() []zcago.Cookie {
	now := time.Now()
	t.mu.Lock()
	defer t.mu.Unlock()
	out := make([]zcago.Cookie, 0, len(t.entries))
	for key, ck := range t.entries {
		if !ck.Session && ck.ExpirationDate > 0 && time.Unix(int64(ck.ExpirationDate), 0).Before(now) {
			delete(t.entries, key)
			continue
		}
		out = append(out, ck)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Domain != out[j].Domain {
			return out[i].Domain < out[j].Domain
		}
		if out[i].Path != out[j].Path {
			return out[i].Path < out[j].Path
		}
		return out[i].Name < out[j].Name
	})
	return out
}

func (t *trackingCookieJar) Restore(cookies []zcago.Cookie) {
	now := time.Now()
	t.mu.Lock()
	defer t.mu.Unlock()
	for _, raw := range cookies {
		if raw.Name == "" {
			continue
		}
		if !raw.Session && raw.ExpirationDate > 0 && time.Unix(int64(raw.ExpirationDate), 0).Before(now) {
			continue
		}
		ck := raw
		ck.Domain = strings.TrimSpace(strings.ToLower(ck.Domain))
		if ck.Domain == "" {
			// Migrate legacy sessions saved with stripped domains from jar.Cookies().
			ck.Domain = ".zalo.me"
			ck.HostOnly = false
		} else if !ck.HostOnly && !strings.HasPrefix(ck.Domain, ".") {
			ck.Domain = "." + ck.Domain
		}
		if ck.Path == "" {
			ck.Path = "/"
		}

		host := strings.TrimPrefix(ck.Domain, ".")
		var targetURL *url.URL
		if host == "" || host == "zalo.me" {
			u := config.DefaultURL
			targetURL = &u
		} else {
			targetURL = &url.URL{Scheme: "https", Host: host, Path: "/"}
		}

		hc := ck.ToHTTPCookie()
		if ck.HostOnly {
			hc.Domain = ""
		} else {
			hc.Domain = host
		}
		t.jar.SetCookies(targetURL, []*http.Cookie{hc})
		t.entries[cookieKey{domain: ck.Domain, path: ck.Path, name: ck.Name}] = ck
	}
}
