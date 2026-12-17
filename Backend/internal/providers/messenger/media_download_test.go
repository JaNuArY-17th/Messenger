package messenger

import (
	"net/http"
	"testing"
	"time"
)

func TestAddMediaCDNHeadersAppliesBrowserHeadersAndOmitsReferer(t *testing.T) {
	hdr := make(http.Header)
	hdr.Set("Referer", "https://www.messenger.com/")
	addMediaCDNHeaders(hdr, "image/jpeg")

	if got := hdr.Get("Referer"); got != "" {
		t.Fatalf("Referer header must be omitted, got %q", got)
	}
	if got := hdr.Get("Sec-Fetch-Dest"); got != "image" {
		t.Fatalf("Sec-Fetch-Dest = %q, want image", got)
	}
	if got := hdr.Get("Sec-Fetch-Mode"); got != "no-cors" {
		t.Fatalf("Sec-Fetch-Mode = %q, want no-cors", got)
	}
	if got := hdr.Get("Sec-Fetch-Site"); got != "cross-site" {
		t.Fatalf("Sec-Fetch-Site = %q, want cross-site", got)
	}
	if hdr.Get("User-Agent") == "" || hdr.Get("sec-ch-ua") == "" {
		t.Fatalf("expected non-empty User-Agent and sec-ch-ua headers: %v", hdr)
	}
}

func TestMediaExpiryAndStatusHelpers(t *testing.T) {
	now := time.UnixMilli(1_700_000_000_000)
	if isAttachmentURLExpired(0, now) {
		t.Fatal("zero expiration should not be marked expired")
	}
	if !isAttachmentURLExpired(now.Add(2*time.Minute).UnixMilli(), now) {
		t.Fatal("expiration within 5-minute buffer should trigger refresh")
	}
	if isAttachmentURLExpired(now.Add(20*time.Minute).UnixMilli(), now) {
		t.Fatal("expiration 20m in future should not be marked expired")
	}

	if !isMediaExpiredHTTPStatus(mediaHTTPStatusError{StatusCode: http.StatusForbidden}) {
		t.Fatal("403 must be treated as expired media HTTP status")
	}
	if !isMediaExpiredHTTPStatus(mediaHTTPStatusError{StatusCode: http.StatusGone}) {
		t.Fatal("410 must be treated as expired media HTTP status")
	}
	if isMediaExpiredHTTPStatus(mediaHTTPStatusError{StatusCode: http.StatusBadGateway}) {
		t.Fatal("502 should not trigger URL expiry refresh")
	}
	if requiresAuthenticatedMediaCookies("scontent-hkg1-1.xx.fbcdn.net") {
		t.Fatal("fbcdn.net CDN hosts should not send session cookies")
	}
	if !requiresAuthenticatedMediaCookies("www.facebook.com") {
		t.Fatal("facebook.com host may require session cookies")
	}
}
