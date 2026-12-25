package auth

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"math"
	"os"
	"testing"
	"time"
)

type binaryCookieFixture struct {
	host     string
	name     string
	path     string
	value    string
	expireCF float64
	createCF float64
}

func buildBinaryCookiesFixture(pages [][]binaryCookieFixture) []byte {
	var buf bytes.Buffer
	buf.WriteString("cook")
	_ = binary.Write(&buf, binary.BigEndian, uint32(len(pages)))
	pageBytes := make([][]byte, len(pages))
	for i, cookies := range pages {
		var page bytes.Buffer
		page.Write([]byte{0x00, 0x00, 0x01, 0x00})
		_ = binary.Write(&page, binary.LittleEndian, uint32(len(cookies)))

		records := make([][]byte, len(cookies))
		for j, c := range cookies {
			var rec bytes.Buffer
			header := make([]byte, 56)
			urlOff := uint32(len(header))
			nameOff := urlOff + uint32(len(c.host)+1)
			pathOff := nameOff + uint32(len(c.name)+1)
			valOff := pathOff + uint32(len(c.path)+1)
			totalSize := valOff + uint32(len(c.value)+1)

			binary.LittleEndian.PutUint32(header[0:4], totalSize)
			binary.LittleEndian.PutUint32(header[16:20], urlOff)
			binary.LittleEndian.PutUint32(header[20:24], nameOff)
			binary.LittleEndian.PutUint32(header[24:28], pathOff)
			binary.LittleEndian.PutUint32(header[28:32], valOff)
			binary.LittleEndian.PutUint64(header[40:48], math.Float64bits(c.expireCF))
			binary.LittleEndian.PutUint64(header[48:56], math.Float64bits(c.createCF))

			rec.Write(header)
			rec.WriteString(c.host)
			rec.WriteByte(0)
			rec.WriteString(c.name)
			rec.WriteByte(0)
			rec.WriteString(c.path)
			rec.WriteByte(0)
			rec.WriteString(c.value)
			rec.WriteByte(0)
			records[j] = rec.Bytes()
		}

		offset := uint32(8 + len(cookies)*4)
		for _, rec := range records {
			_ = binary.Write(&page, binary.LittleEndian, offset)
			offset += uint32(len(rec))
		}
		for _, rec := range records {
			page.Write(rec)
		}
		pageBytes[i] = page.Bytes()
		_ = binary.Write(&buf, binary.BigEndian, uint32(len(pageBytes[i])))
	}
	for _, p := range pageBytes {
		buf.Write(p)
	}
	return buf.Bytes()
}

func TestParseSafariBinaryCookies(t *testing.T) {
	now := time.Unix(1_760_000_000, 0)
	futureCF := float64(now.Add(24*time.Hour).Unix()) - cfAbsoluteTimeEpochOffset
	pastCF := float64(now.Add(-24*time.Hour).Unix()) - cfAbsoluteTimeEpochOffset
	createCF := float64(now.Add(-time.Hour).Unix()) - cfAbsoluteTimeEpochOffset

	fixture := buildBinaryCookiesFixture([][]binaryCookieFixture{
		{
			{host: ".messenger.com", name: "c_user", path: "/", value: "12345", expireCF: futureCF, createCF: createCF},
			{host: ".facebook.com", name: "xs", path: "/", value: "xs-val", expireCF: futureCF, createCF: createCF},
			{host: ".messenger.com", name: "datr", path: "/", value: "datr-val", expireCF: futureCF, createCF: createCF},
			{host: ".messenger.com", name: "sb", path: "/", value: "expired-sb", expireCF: pastCF, createCF: createCF},
			{host: ".example.com", name: "c_user", path: "/", value: "ignored", expireCF: futureCF, createCF: createCF},
		},
		{
			{host: ".instagram.com", name: "sessionid", path: "/", value: "ig-sess", expireCF: futureCF, createCF: createCF},
			{host: "www.instagram.com", name: "csrftoken", path: "/", value: "ig-csrf", expireCF: futureCF, createCF: createCF},
			{host: ".instagram.com", name: "ds_user_id", path: "/", value: "67890", expireCF: futureCF, createCF: createCF},
			{host: "instagram.com.evil.test", name: "sessionid", path: "/", value: "evil", expireCF: futureCF, createCF: createCF},
		},
	})

	msgRows, err := parseSafariBinaryCookies(fixture, SiteMessenger, now)
	if err != nil {
		t.Fatalf("parse messenger binarycookies: %v", err)
	}
	msgCookies := selectSiteCookies(msgRows, SiteMessenger)
	if len(msgCookies) != 3 || !hasCookie(msgCookies, "c_user") || !hasCookie(msgCookies, "xs") || !hasCookie(msgCookies, "datr") {
		t.Fatalf("unexpected messenger cookies: %+v", msgCookies)
	}

	igRows, err := parseSafariBinaryCookies(fixture, SiteInstagram, now)
	if err != nil {
		t.Fatalf("parse instagram binarycookies: %v", err)
	}
	igCookies := selectSiteCookies(igRows, SiteInstagram)
	if len(igCookies) != 3 || !hasCookie(igCookies, "sessionid") || !hasCookie(igCookies, "csrftoken") || !hasCookie(igCookies, "ds_user_id") {
		t.Fatalf("unexpected instagram cookies: %+v", igCookies)
	}

	if _, err := parseSafariBinaryCookies([]byte("nope"), SiteMessenger, now); err == nil {
		t.Fatal("expected error for invalid binarycookies magic")
	}
}

func TestResolveBrowserTarget(t *testing.T) {
	cases := []struct {
		bundleID string
		wantKind defaultBrowserKind
		wantKey  string
		wantOK   bool
	}{
		{"com.microsoft.edgemac", browserKindChromium, "Microsoft Edge Safe Storage", true},
		{"com.google.Chrome", browserKindChromium, "Chrome Safe Storage", true},
		{"com.brave.Browser", browserKindChromium, "Brave Safe Storage", true},
		{"company.thebrowser.Browser", browserKindChromium, "Arc Safe Storage", true},
		{"com.apple.Safari", browserKindSafari, "", true},
		{"com.example.Unknown", "", "", false},
	}
	for _, tc := range cases {
		target, ok := resolveBrowserTarget(tc.bundleID, "/Applications/Test.app")
		if ok != tc.wantOK {
			t.Fatalf("bundleID %q: got ok=%v, want %v", tc.bundleID, ok, tc.wantOK)
		}
		if !ok {
			continue
		}
		if target.kind != tc.wantKind || target.keychainService != tc.wantKey {
			t.Fatalf("bundleID %q: got %+v", tc.bundleID, target)
		}
	}
}

func TestSelectSiteCookiesRequiresAllRequired(t *testing.T) {
	missingDatr := []cookieRow{
		{host: ".messenger.com", name: "c_user", value: "123"},
		{host: ".messenger.com", name: "xs", value: "xs-val"},
	}
	if got := selectSiteCookies(missingDatr, SiteMessenger); len(got) != 0 {
		t.Fatalf("expected messenger without datr to be rejected, got %+v", got)
	}
	completeMsg := append(missingDatr, cookieRow{host: ".messenger.com", name: "datr", value: "datr-val"})
	if got := selectSiteCookies(completeMsg, SiteMessenger); len(got) != 3 {
		t.Fatalf("expected complete messenger cookies, got %+v", got)
	}

	missingUser := []cookieRow{
		{host: ".instagram.com", name: "sessionid", value: "s"},
		{host: ".instagram.com", name: "csrftoken", value: "c"},
	}
	if got := selectSiteCookies(missingUser, SiteInstagram); len(got) != 0 {
		t.Fatalf("expected instagram without ds_user_id to be rejected, got %+v", got)
	}
	completeIG := append(missingUser, cookieRow{host: ".instagram.com", name: "ds_user_id", value: "42"})
	if got := selectSiteCookies(completeIG, SiteInstagram); len(got) != 3 {
		t.Fatalf("expected complete instagram cookies, got %+v", got)
	}
}

func TestParseDefaultBrowserCookieArgs(t *testing.T) {
	site, app, err := ParseDefaultBrowserCookieArgs([]string{"--from-default-browser", "--site", "messenger", "--browser-app", "/Applications/Microsoft Edge.app"})
	if err != nil || site != SiteMessenger || app != "/Applications/Microsoft Edge.app" {
		t.Fatalf("unexpected parse result: site=%q app=%q err=%v", site, app, err)
	}
	site, app, err = ParseDefaultBrowserCookieArgs([]string{"--from-default-browser", "--site", "instagram"})
	if err != nil || site != SiteInstagram || app != "" {
		t.Fatalf("unexpected parse result: site=%q app=%q err=%v", site, app, err)
	}
	for _, bad := range [][]string{
		{"--site", "messenger"},
		{"--from-default-browser"},
		{"--from-default-browser", "--site", "zalo"},
		{"--from-default-browser", "--site", "messenger", "extra"},
	} {
		if _, _, err := ParseDefaultBrowserCookieArgs(bad); err == nil {
			t.Fatalf("expected error for args %v", bad)
		}
	}
}

func TestClassifyKeychainLookupError(t *testing.T) {
	if err := classifyKeychainLookupError(nil, 0); err != nil {
		t.Fatalf("expected nil for success, got %v", err)
	}
	if err := classifyKeychainLookupError(errors.New("not found"), 44); err != nil {
		t.Fatalf("expected nil for exit 44 (item not found fallback), got %v", err)
	}
	if err := classifyKeychainLookupError(context.DeadlineExceeded, -1); !errors.Is(err, errKeychainTimeout) {
		t.Fatalf("expected errKeychainTimeout, got %v", err)
	}
	if err := classifyKeychainLookupError(errors.New("denied"), 36); !errors.Is(err, errKeychainDenied) {
		t.Fatalf("expected errKeychainDenied, got %v", err)
	}
}

func TestIsFatalCookieImportError(t *testing.T) {
	if isFatalCookieImportError(nil) {
		t.Fatal("nil must not be fatal")
	}
	if isFatalCookieImportError(errors.New("no cookies yet")) {
		t.Fatal("transient missing cookie error must not be fatal")
	}
	for _, fatal := range []error{
		os.ErrPermission,
		errKeychainDenied,
		errKeychainTimeout,
		errors.New("permission_denied: cannot read Edge data"),
		errors.New("keychain_denied: denied"),
	} {
		if !isFatalCookieImportError(fatal) {
			t.Fatalf("expected fatal error for %v", fatal)
		}
	}
}
