//go:build sqlite_fts5

package messenger

import (
	"context"
	"database/sql"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"strings"
	"testing"

	_ "modernc.org/sqlite"
)

func TestMigrateDatabaseSchemaUpgradesLegacyDatabaseAndIsRepeatable(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	db.SetMaxOpenConns(1)
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL); CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0); CREATE TABLE outbox (request_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, body TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'queued', created_at INTEGER NOT NULL); INSERT INTO threads VALUES ('thread-1', 'Preserved thread'); INSERT INTO messages VALUES ('message-1', 'thread-1', 'user-1', 'searchable archived text', 100, 0); INSERT INTO outbox VALUES ('send-1', 'thread-1', 'preserved outgoing', 'sent', 90)`); err != nil {
		t.Fatal(err)
	}

	if err := schema.MigrateDatabaseSchema(context.Background(), db); err != nil {
		t.Fatalf("migrate legacy DB: %v", err)
	}
	if err := schema.MigrateDatabaseSchema(context.Background(), db); err != nil {
		t.Fatalf("repeat migration: %v", err)
	}
	var version int
	if err := db.QueryRow(`PRAGMA user_version`).Scan(&version); err != nil {
		t.Fatal(err)
	}
	if version != schema.CurrentDatabaseSchemaVersion {
		t.Fatalf("schema version = %d, want %d", version, schema.CurrentDatabaseSchemaVersion)
	}
	for _, column := range []string{"folder", "last_read_at", "is_group", "is_e2ee", "custom_emoji", "custom_emoji_image_url"} {
		if !hasThreadColumn(t, db, column) {
			t.Errorf("thread column %q was not migrated", column)
		}
	}
	if !hasTableColumn(t, db, "outbox", "payload_hash") {
		t.Fatal("outbox payload fingerprint column was not migrated")
	}
	if !hasTableColumn(t, db, "typing_indicators", "expires_at") {
		t.Fatal("typing indicator storage was not migrated")
	}
	if !hasTableColumn(t, db, "drafts", "updated_at") {
		t.Fatal("account-scoped draft storage was not migrated")
	}
	if !hasTableColumn(t, db, "hybrid_thread_mappings", "wa_thread_jid") {
		t.Fatal("hybrid thread mappings storage was not migrated")
	}
	if !hasTableColumn(t, db, "thread_cutovers", "open_thread_id") {
		t.Fatal("thread cutovers storage was not migrated")
	}
	var outboxBody, outboxState, outboxHash string
	if err := db.QueryRow(`SELECT body, state, payload_hash FROM outbox WHERE request_id='send-1'`).Scan(&outboxBody, &outboxState, &outboxHash); err != nil {
		t.Fatalf("read migrated outbox row: %v", err)
	}
	if outboxBody != "preserved outgoing" || outboxState != "sent" || outboxHash != "" {
		t.Fatalf("outbox data changed during migration: body=%q state=%q hash=%q", outboxBody, outboxState, outboxHash)
	}
	var title, indexedBody string
	if err := db.QueryRow(`SELECT title FROM threads WHERE id='thread-1'`).Scan(&title); err != nil {
		t.Fatal(err)
	}
	if title != "Preserved thread" {
		t.Fatalf("thread data changed during migration: %q", title)
	}
	if err := db.QueryRow(`SELECT body FROM message_search WHERE message_search MATCH 'searchable'`).Scan(&indexedBody); err != nil {
		t.Fatalf("legacy message was not backfilled into FTS: %v", err)
	}
	if indexedBody != "searchable archived text" {
		t.Fatalf("indexed body = %q", indexedBody)
	}
}

func TestCheckDatabaseSchemaVersionRejectsFutureSchema(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	db.SetMaxOpenConns(1)
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`PRAGMA user_version = 999`); err != nil {
		t.Fatal(err)
	}
	err = schema.CheckDatabaseSchemaVersion(db)
	if err == nil || !strings.Contains(err.Error(), "newer than supported") {
		t.Fatalf("check future schema error = %v", err)
	}
}

func hasThreadColumn(t *testing.T, db *sql.DB, wanted string) bool {
	return hasTableColumn(t, db, "threads", wanted)
}

func hasTableColumn(t *testing.T, db *sql.DB, table, wanted string) bool {
	t.Helper()
	rows, err := db.Query(`PRAGMA table_info("` + table + `")`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	for rows.Next() {
		var cid, notNull, primaryKey int
		var name, dataType string
		var defaultValue any
		if err := rows.Scan(&cid, &name, &dataType, &notNull, &defaultValue, &primaryKey); err != nil {
			t.Fatal(err)
		}
		if name == wanted {
			return true
		}
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	return false
}
