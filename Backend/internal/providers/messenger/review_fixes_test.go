//go:build sqlite_fts5

package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"messenger-native/backend/internal/infrastructure/httpapi"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"net/http"
	"net/http/httptest"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

func TestSearchThreadsExcludesUnsentAndEscapesWildcards(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`
		CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
		CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '');
		CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, snippet TEXT, avatar_url TEXT NOT NULL DEFAULT '', updated_at INTEGER);
		CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0, unsent INTEGER NOT NULL DEFAULT 0);
		INSERT INTO threads VALUES ('t1', 'Alice', '50% off', '', 10), ('t2', 'Bob', '500 off', '', 20), ('t3', 'Carol', '', '', 30);
		INSERT INTO messages VALUES ('m1', 't3', 'u3', 'secretword', 30, 0, 1);
	`); err != nil {
		t.Fatal(err)
	}
	if err := schema.EnsureMessageSearch(context.Background(), db); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	registerThreadSearchRoute(mux, db)
	search := func(query string) []map[string]any {
		t.Helper()
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/v1/search/threads?q="+query, nil))
		if rec.Code != 200 {
			t.Fatalf("search %q status=%d body=%s", query, rec.Code, rec.Body.String())
		}
		var rows []map[string]any
		if err := json.Unmarshal(rec.Body.Bytes(), &rows); err != nil {
			t.Fatal(err)
		}
		return rows
	}
	if got := search("secretword"); len(got) != 0 {
		t.Fatalf("unsent message leaked into thread search: %v", got)
	}
	if got := search("50%25"); len(got) != 1 || got[0]["threadID"] != "t1" {
		t.Fatalf("expected literal percent search to match only t1, got %v", got)
	}
}

func TestErrorEnvelopeHandlerPreservesFlusher(t *testing.T) {
	handler := httpapi.ErrorEnvelopeHandler(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		flusher, ok := w.(http.Flusher)
		if !ok {
			t.Fatal("expected errorEnvelopeWriter to implement http.Flusher")
		}
		flusher.Flush()
		w.WriteHeader(http.StatusOK)
	}))
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/events", nil))
	if rec.Code != http.StatusOK || !rec.Flushed {
		t.Fatalf("expected flushed 200 response, got code=%d flushed=%v", rec.Code, rec.Flushed)
	}
}

func TestHybridThreadMigrationPreservesMetadata(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if err := schema.EnsureBaseSchema(db); err != nil {
		t.Fatal(err)
	}
	if err := schema.MigrateDatabaseSchema(context.Background(), db); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`
		INSERT INTO backend_meta VALUES ('messenger_user_id', '1');
		INSERT INTO threads (id, title, snippet, updated_at, unread, folder, is_group, is_e2ee) VALUES ('100', 'Old', '', 10, 0, 'inbox', 0, 0), ('200', '', '', 20, 0, 'inbox', 0, 1);
		INSERT INTO thread_mutes (thread_id, muted) VALUES ('100', 1);
		INSERT INTO pinned_messages VALUES ('100', 'm1', 50);
		INSERT INTO drafts VALUES ('1', '100', 'unsent draft', 60);
		INSERT INTO thread_message_ranges VALUES ('100', 1, 70);
		INSERT INTO hybrid_thread_mappings VALUES ('100', '200', 1, 80);
	`); err != nil {
		t.Fatal(err)
	}
	ctx := context.WithValue(context.Background(), accountIDContextKey{}, "1")
	if err := persistTable(ctx, db, &table.LSTable{}); err != nil {
		t.Fatal(err)
	}
	var muted int
	if err := db.QueryRow(`SELECT muted FROM thread_mutes WHERE thread_id='200'`).Scan(&muted); err != nil || muted != 1 {
		t.Fatalf("expected migrated mute=1, got %d err=%v", muted, err)
	}
	var pinnedMsg string
	if err := db.QueryRow(`SELECT message_id FROM pinned_messages WHERE thread_id='200'`).Scan(&pinnedMsg); err != nil || pinnedMsg != "m1" {
		t.Fatalf("expected migrated pin m1, got %q err=%v", pinnedMsg, err)
	}
	var draft string
	if err := db.QueryRow(`SELECT body FROM drafts WHERE thread_id='200'`).Scan(&draft); err != nil || draft != "unsent draft" {
		t.Fatalf("expected migrated draft, got %q err=%v", draft, err)
	}
	var hasMore int
	if err := db.QueryRow(`SELECT has_more_before FROM thread_message_ranges WHERE thread_id='200'`).Scan(&hasMore); err != nil || hasMore != 1 {
		t.Fatalf("expected migrated range has_more_before=1, got %d err=%v", hasMore, err)
	}
}
