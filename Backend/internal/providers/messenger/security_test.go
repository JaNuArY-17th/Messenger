package messenger

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/binary"
	"hash/crc32"
	"testing"

	_ "github.com/mutecomm/go-sqlcipher/v4"
	"messenger-native/backend/internal/providers/messenger/media"
	"messenger-native/backend/internal/providers/messenger/storage/accounts"
)

func TestValidateProxyMediaURLRestrictsToCDNs(t *testing.T) {
	allowed := []string{
		"https://scontent.fsgn5-1.fna.fbcdn.net/v/t39.30808-6/123.jpg",
		"https://lookaside.fbsbx.com/file/abc",
		"https://scontent.cdninstagram.com/v/t51.2885-15/123.jpg",
	}
	for _, raw := range allowed {
		if _, err := validateProxyMediaURL(raw); err != nil {
			t.Fatalf("expected %s to be allowed, got %v", raw, err)
		}
	}

	blocked := []string{
		"https://www.facebook.com/messaging/lightspeed/media_fallback/?id=1",
		"https://www.messenger.com/t/123",
		"https://www.instagram.com/api/v1/users/self/",
		"http://scontent.fsgn5-1.fna.fbcdn.net/v/123.jpg",
	}
	for _, raw := range blocked {
		if _, err := validateProxyMediaURL(raw); err == nil {
			t.Fatalf("expected %s to be blocked", raw)
		}
	}
}

func TestSanitizeMediaContentType(t *testing.T) {
	if got := sanitizeMediaContentType("image/png; charset=utf-8"); got != "image/png" {
		t.Fatalf("got %q, want image/png", got)
	}
	for _, dangerous := range []string{"text/html", "application/javascript", "image/svg+xml"} {
		if got := sanitizeMediaContentType(dangerous); got != "application/octet-stream" {
			t.Fatalf("sanitizeMediaContentType(%q) = %q, want application/octet-stream", dangerous, got)
		}
	}
}

func TestConvertToStickerWebPRejectsOversizedDimensionsBeforeDecode(t *testing.T) {
	// Minimal PNG signature + IHDR chunk claiming 3000x3000 RGBA (triggers dimension cap before full decode).
	var buf bytes.Buffer
	buf.Write([]byte{137, 80, 78, 71, 13, 10, 26, 10})
	ihdr := make([]byte, 13)
	binary.BigEndian.PutUint32(ihdr[0:4], 3000)
	binary.BigEndian.PutUint32(ihdr[4:8], 3000)
	ihdr[8] = 8
	ihdr[9] = 6
	var lenBytes [4]byte
	binary.BigEndian.PutUint32(lenBytes[:], 13)
	buf.Write(lenBytes[:])
	buf.WriteString("IHDR")
	buf.Write(ihdr)
	crc := crc32.ChecksumIEEE(append([]byte("IHDR"), ihdr...))
	var crcBytes [4]byte
	binary.BigEndian.PutUint32(crcBytes[:], crc)
	buf.Write(crcBytes[:])

	if _, _, _, err := media.ConvertToStickerWebP(buf.Bytes()); err == nil {
		t.Fatal("expected oversized PNG dimensions to be rejected")
	}
}

func TestAccountsPrepareClearsAllAccountTables(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	stmts := []string{
		`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`,
		`CREATE TABLE threads (id TEXT PRIMARY KEY)`,
		`CREATE TABLE polls (id TEXT PRIMARY KEY)`,
		`CREATE TABLE pinned_messages (id TEXT PRIMARY KEY)`,
		`CREATE TABLE whatsmeow_device (jid TEXT PRIMARY KEY)`,
		`INSERT INTO backend_meta VALUES ('messenger_user_id', '111')`,
		`INSERT INTO threads VALUES ('t1')`,
		`INSERT INTO polls VALUES ('p1')`,
		`INSERT INTO pinned_messages VALUES ('pm1')`,
		`INSERT INTO whatsmeow_device VALUES ('j1')`,
	}
	for _, stmt := range stmts {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}

	if err := accounts.Prepare(context.Background(), db, "222"); err != nil {
		t.Fatal(err)
	}

	for _, table := range []string{"threads", "polls", "pinned_messages", "whatsmeow_device"} {
		var count int
		if err := db.QueryRow(`SELECT count(*) FROM ` + table).Scan(&count); err != nil {
			t.Fatal(err)
		}
		if count != 0 {
			t.Fatalf("expected %s to be cleared on account switch, got %d rows", table, count)
		}
	}
}
