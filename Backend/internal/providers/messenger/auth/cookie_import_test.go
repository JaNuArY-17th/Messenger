package auth

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"path/filepath"
	"testing"
)

func TestDeriveChromiumSafeStorageKey(t *testing.T) {
	want, _ := hex.DecodeString("d9a09d499b4e1b7461f28e67972c6dbd")
	got := deriveChromiumSafeStorageKey([]byte("peanuts"))
	if string(got) != string(want) {
		t.Fatal("Safe Storage key derivation did not match the Chromium v10 vector")
	}
}

func TestSelectBestCookiesPrefersMessengerDomain(t *testing.T) {
	cookies := selectBestCookies([]cookieRow{
		{host: ".facebook.com", name: "c_user", value: "fb-user"},
		{host: ".messenger.com", name: "c_user", value: "messenger-user"},
		{host: "www.facebook.com", name: "xs", value: "session"},
		{host: ".messenger.com", name: "datr", value: "device"},
		{host: ".example.com", name: "xs", value: "ignored"},
	})
	if len(cookies) != 3 {
		t.Fatalf("expected required cookies and optional datr, got %d", len(cookies))
	}
	if cookies[0].Name != "c_user" || cookies[0].Value != "messenger-user" {
		t.Fatal("did not prefer the Messenger-domain identity cookie")
	}
	if !hasCookie(cookies, "xs") || !hasCookie(cookies, "datr") {
		t.Fatal("required or optional Messenger cookies were lost")
	}
}

func TestSelectBestCookiesRejectsIncompleteSession(t *testing.T) {
	if cookies := selectBestCookies([]cookieRow{{host: ".messenger.com", name: "c_user", value: "user"}}); len(cookies) != 0 {
		t.Fatal("accepted a cookie set without the session cookie")
	}
}

func TestDecryptChromiumCookieV10WithHostHash(t *testing.T) {
	key := []byte("0123456789abcdef")
	hostHash := sha256.Sum256([]byte(".messenger.com"))
	plaintext := append(hostHash[:], []byte("cookie-value")...)
	padding := aes.BlockSize - len(plaintext)%aes.BlockSize
	for i := 0; i < padding; i++ {
		plaintext = append(plaintext, byte(padding))
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		t.Fatal(err)
	}
	iv := []byte("                ")
	encrypted := make([]byte, len(plaintext))
	cipher.NewCBCEncrypter(block, iv).CryptBlocks(encrypted, plaintext)
	encrypted = append([]byte("v10"), encrypted...)
	if got := decryptChromiumCookie(encrypted, key); got != "cookie-value" {
		t.Fatalf("cookie decrypt mismatch")
	}
	if got := decryptChromiumCookie([]byte("v10broken"), key); got != "" {
		t.Fatal("accepted malformed encrypted cookie")
	}
}

func TestReadChromiumCookiesFromSQLiteDatabase(t *testing.T) {
	dbPath := filepath.Join(t.TempDir(), "Cookies")
	db, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec(`CREATE TABLE cookies (host_key TEXT, name TEXT, value TEXT, encrypted_value BLOB)`)
	if err == nil {
		_, err = db.Exec(`INSERT INTO cookies VALUES (?, ?, ?, ?)`, ".messenger.com", "c_user", "session-owner", []byte(nil))
	}
	if err == nil {
		_, err = db.Exec(`INSERT INTO cookies VALUES (?, ?, ?, ?)`, ".messenger.com", "xs", "session-value", []byte(nil))
	}
	if err != nil {
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	cookies, err := readChromiumCookies(dbPath, "unused-safe-storage-service")
	if err != nil {
		t.Fatal(err)
	}
	if len(cookies) != 2 || !hasCookie(cookies, "c_user") || !hasCookie(cookies, "xs") {
		t.Fatal("failed to read required cookies from the browser database")
	}
}

func TestSelectBestCookiesPrefersNewerCookie(t *testing.T) {
	cookies := selectBestCookies([]cookieRow{
		{host: ".messenger.com", name: "c_user", value: "user", updatedAt: 100},
		{host: ".messenger.com", name: "xs", value: "stale-xs", updatedAt: 100},
		{host: ".facebook.com", name: "xs", value: "fresh-xs", updatedAt: 200},
	})
	if len(cookies) != 2 {
		t.Fatalf("expected 2 cookies, got %d", len(cookies))
	}
	for _, c := range cookies {
		if c.Name == "xs" && c.Value != "fresh-xs" {
			t.Fatalf("expected newer xs cookie, got %q", c.Value)
		}
	}
}
