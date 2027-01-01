package messenger

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/binary"
	"hash/crc32"
	"net/http"
	"net/http/httptest"
	"testing"

	_ "github.com/mutecomm/go-sqlcipher/v4"
	"messenger-native/backend/internal/providers/messenger/media"
	"go.mau.fi/whatsmeow/store/sqlstore"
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
		`CREATE TABLE messages (id TEXT PRIMARY KEY)`,
		`CREATE TABLE polls (id TEXT PRIMARY KEY)`,
		`CREATE TABLE pinned_messages (id TEXT PRIMARY KEY)`,
		`CREATE TABLE whatsmeow_device (jid TEXT PRIMARY KEY)`,
		`CREATE TABLE whatsmeow_version (version INTEGER, compat INTEGER)`,
		`INSERT INTO backend_meta VALUES ('messenger_user_id', '111')`,
		`INSERT INTO backend_meta VALUES ('secure_history_backfill:111:t1', '{"complete":true}')`,
		`INSERT INTO backend_meta VALUES ('whatsmeow_device_id:111', '42')`,
		`INSERT INTO threads VALUES ('t1')`,
		`INSERT INTO messages VALUES ('m1')`,
		`INSERT INTO polls VALUES ('p1')`,
		`INSERT INTO pinned_messages VALUES ('pm1')`,
		`INSERT INTO whatsmeow_device VALUES ('j1')`,
		`INSERT INTO whatsmeow_version VALUES (16, 16)`,
	}
	for _, stmt := range stmts {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}

	if err := accounts.Prepare(context.Background(), db, "222"); err != nil {
		t.Fatal(err)
	}

	for _, table := range []string{"threads", "messages", "polls", "pinned_messages", "whatsmeow_device"} {
		var count int
		if err := db.QueryRow(`SELECT count(*) FROM ` + table).Scan(&count); err != nil {
			t.Fatal(err)
		}
		if count != 0 {
			t.Fatalf("expected %s to be cleared on account switch, got %d rows", table, count)
		}
	}
	var metaCount int
	if err := db.QueryRow(`SELECT count(*) FROM backend_meta WHERE key IN ('secure_history_backfill:111:t1', 'whatsmeow_device_id:111')`).Scan(&metaCount); err != nil {
		t.Fatal(err)
	}
	if metaCount != 0 {
		t.Fatalf("expected E2EE backfill/device meta keys to be cleared on account switch, got %d", metaCount)
	}
	var versionCount int
	if err := db.QueryRow(`SELECT count(*) FROM whatsmeow_version`).Scan(&versionCount); err != nil {
		t.Fatal(err)
	}
	if versionCount != 1 {
		t.Fatalf("expected whatsmeow_version to be preserved on account switch, got %d rows", versionCount)
	}
}

func TestRepairWhatsmeowSchemaIfVersionMissing(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:?_foreign_keys=on")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)

	for _, stmt := range []string{
		`CREATE TABLE whatsmeow_device (jid TEXT PRIMARY KEY)`,
		`CREATE TABLE whatsmeow_version (version INTEGER, compat INTEGER)`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}

	if err := repairWhatsmeowSchemaIfVersionMissing(context.Background(), db); err != nil {
		t.Fatalf("repairWhatsmeowSchemaIfVersionMissing: %v", err)
	}

	waStore := sqlstore.NewWithDB(db, "sqlite3", nil)
	if err := waStore.Upgrade(context.Background()); err != nil {
		t.Fatalf("waStore.Upgrade after repair: %v", err)
	}
}

func TestLogoutPreservesE2EEDataUnlessWipeRequested(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	for _, stmt := range []string{
		`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`,
		`CREATE TABLE threads (id TEXT PRIMARY KEY)`,
		`CREATE TABLE whatsmeow_device (jid TEXT PRIMARY KEY)`,
		`INSERT INTO backend_meta VALUES ('messenger_user_id', '111')`,
		`INSERT INTO threads VALUES ('t1')`,
		`INSERT INTO whatsmeow_device VALUES ('j1')`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}

	state := &messengerRuntime{db: db, backfill: newBackfillCoordinator()}
	mux := http.NewServeMux()
	registerLogoutRoute(mux, state, db)

	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/v1/logout", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("logout status = %d, want 200", rec.Code)
	}
	var deviceCount int
	if err := db.QueryRow(`SELECT count(*) FROM whatsmeow_device`).Scan(&deviceCount); err != nil || deviceCount != 1 {
		t.Fatalf("expected whatsmeow_device to be preserved on standard logout, got count=%d err=%v", deviceCount, err)
	}

	recWipe := httptest.NewRecorder()
	mux.ServeHTTP(recWipe, httptest.NewRequest(http.MethodPost, "/v1/logout?wipe=1", nil))
	if recWipe.Code != http.StatusOK {
		t.Fatalf("logout?wipe=1 status = %d, want 200", recWipe.Code)
	}
	if err := db.QueryRow(`SELECT count(*) FROM whatsmeow_device`).Scan(&deviceCount); err != nil || deviceCount != 0 {
		t.Fatalf("expected whatsmeow_device to be cleared on logout?wipe=1, got count=%d err=%v", deviceCount, err)
	}
}
