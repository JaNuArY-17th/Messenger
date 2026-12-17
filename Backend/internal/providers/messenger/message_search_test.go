//go:build sqlite_fts5

package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestEnsureMessageSearchBackfillsAndTracksMessageChanges(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0); INSERT INTO messages VALUES ('m1', 'thread-1', 'user-1', 'hello there', 1, 0)`); err != nil {
		t.Fatal(err)
	}
	if err := schema.EnsureMessageSearch(context.Background(), db); err != nil {
		t.Fatalf("initialize search index: %v", err)
	}
	assertSearchCount := func(term string, want int) {
		t.Helper()
		var got int
		if err := db.QueryRow(`SELECT count(*) FROM message_search WHERE message_search MATCH ?`, `"`+term+`"*`).Scan(&got); err != nil {
			t.Fatalf("search %q: %v", term, err)
		}
		if got != want {
			t.Fatalf("search count for %q = %d, want %d", term, got, want)
		}
	}
	assertSearchCount("hel", 1) // Existing rows are backfilled and token-prefix searchable.
	if _, err := db.Exec(`UPDATE messages SET body='world' WHERE id='m1'`); err != nil {
		t.Fatal(err)
	}
	assertSearchCount("hel", 0)
	assertSearchCount("wor", 1) // The update trigger indexes the new body.
	if _, err := db.Exec(`DELETE FROM messages WHERE id='m1'`); err != nil {
		t.Fatal(err)
	}
	assertSearchCount("wor", 0) // The delete trigger removes stale terms.
}

func TestThreadSearchRouteUsesIndexWithoutScanningMessageBodiesForShortQueries(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT ''); CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, snippet TEXT, avatar_url TEXT NOT NULL DEFAULT '', updated_at INTEGER); CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0); INSERT INTO threads VALUES ('t1', 'Alice', '', '', 1); INSERT INTO messages VALUES ('m1', 't1', 'u1', 'hello there', 1, 0)`); err != nil {
		t.Fatal(err)
	}
	if err := schema.EnsureMessageSearch(context.Background(), db); err != nil {
		t.Fatalf("initialize search index: %v", err)
	}
	mux := http.NewServeMux()
	registerThreadSearchRoute(mux, db)
	search := func(query string) []map[string]any {
		t.Helper()
		recorder := httptest.NewRecorder()
		mux.ServeHTTP(recorder, httptest.NewRequest("GET", "/v1/search/threads?q="+query, nil))
		if recorder.Code != 200 {
			t.Fatalf("search %q status = %d, response %s", query, recorder.Code, recorder.Body.String())
		}
		var rows []map[string]any
		if err := json.Unmarshal(recorder.Body.Bytes(), &rows); err != nil {
			t.Fatalf("decode search %q: %v", query, err)
		}
		return rows
	}
	if got := search("hel"); len(got) != 1 || got[0]["threadID"] != "t1" {
		t.Fatalf("indexed token-prefix search = %v, want thread t1", got)
	}
	if got := search("ell"); len(got) != 0 {
		t.Fatalf("message search must not fall back to a full table scan: %v", got)
	}
	if got := search("he"); len(got) != 0 {
		t.Fatalf("short query scanned message bodies: %v", got)
	}
	if got := search("li"); len(got) != 1 || got[0]["threadID"] != "t1" {
		t.Fatalf("short query should still search thread titles: %v", got)
	}
}
