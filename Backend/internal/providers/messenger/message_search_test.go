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

func TestSearchMessagesInThreadMatchesVietnameseAndFiltersUnsent(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`
		CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
		CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '');
		CREATE TABLE thread_participants (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '', PRIMARY KEY(thread_id, contact_id));
		CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, snippet TEXT, avatar_url TEXT NOT NULL DEFAULT '', updated_at INTEGER);
		CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0, unsent INTEGER NOT NULL DEFAULT 0);
		INSERT INTO contacts VALUES ('u1', 'Alice', 'https://example.com/alice.jpg');
		INSERT INTO threads VALUES ('t1', 'Alice', '', '', 100), ('t2', 'Bob', '', '', 100);
		INSERT INTO messages VALUES
			('m1', 't1', 'u1', 'Chào buổi sáng nhé', 100, 0, 0),
			('m2', 't1', 'u1', 'Tin đã thu hồi', 200, 1, 1),
			('m3', 't2', 'u1', 'Chào từ thread khác', 300, 0, 0),
			('m4', 't1', 'u1', 'ok', 400, 1, 0);
	`); err != nil {
		t.Fatal(err)
	}
	if err := schema.EnsureMessageSearch(context.Background(), db); err != nil {
		t.Fatalf("initialize search index: %v", err)
	}

	mux := http.NewServeMux()
	registerThreadSearchRoute(mux, db)

	searchInThread := func(threadID, query string) []map[string]any {
		t.Helper()
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest("GET", "/v1/threads/"+threadID+"/messages/search?q="+query, nil))
		if rec.Code != 200 {
			t.Fatalf("status=%d body=%s", rec.Code, rec.Body.String())
		}
		var rows []map[string]any
		if err := json.Unmarshal(rec.Body.Bytes(), &rows); err != nil {
			t.Fatal(err)
		}
		return rows
	}

	// Diacritic-insensitive FTS5 search in thread t1
	got := searchInThread("t1", "buoi")
	if len(got) != 1 || got[0]["id"] != "m1" || got[0]["senderAvatarURL"] != "https://example.com/alice.jpg" {
		t.Fatalf("diacritic-insensitive search = %v, want m1 with avatar", got)
	}
	// Unsent messages must be excluded
	if got := searchInThread("t1", "thu"); len(got) != 0 {
		t.Fatalf("unsent message returned: %v", got)
	}
	// Short query (2 chars) scoped to thread t1
	if got := searchInThread("t1", "ok"); len(got) != 1 || got[0]["id"] != "m4" {
		t.Fatalf("short query = %v, want m4", got)
	}
}

func TestThreadMessagesAroundReturnsCenteredSlice(t *testing.T) {
	db := openTestMessengerDB(t)
	ctx := context.Background()
	if _, err := db.ExecContext(ctx, `INSERT INTO threads (id, title) VALUES ('4001', 'Around')`); err != nil {
		t.Fatal(err)
	}
	for i := 1; i <= 7; i++ {
		if _, err := db.ExecContext(ctx,
			`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES (?, '4001', '100', ?, ?, 1, 2)`,
			"m"+string(rune('0'+i)), "msg", int64(i*1000),
		); err != nil {
			t.Fatal(err)
		}
	}
	state := &messengerRuntime{db: db, userID: 100, status: "connected"}
	mux := http.NewServeMux()
	registerThreadMessagesRoute(mux, state)

	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/v1/threads/4001/messages?around=4000&aroundID=m4&limit=4", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d (%s)", rec.Code, rec.Body.String())
	}
	var payload struct {
		Messages      []struct{ ID string `json:"id"` } `json:"messages"`
		HasMoreCached bool                              `json:"hasMoreCached"`
		HasMoreAfter  bool                              `json:"hasMoreAfter"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &payload); err != nil {
		t.Fatal(err)
	}
	gotIDs := make([]string, 0, len(payload.Messages))
	for _, m := range payload.Messages {
		gotIDs = append(gotIDs, m.ID)
	}
	// Ordered newest-first: m6, m5 (after m4), m4, m3 (at/before m4).
	wantIDs := []string{"m6", "m5", "m4", "m3"}
	if len(gotIDs) != len(wantIDs) {
		t.Fatalf("got %v, want %v", gotIDs, wantIDs)
	}
	for i := range wantIDs {
		if gotIDs[i] != wantIDs[i] {
			t.Fatalf("got %v, want %v", gotIDs, wantIDs)
		}
	}
	if !payload.HasMoreCached || !payload.HasMoreAfter {
		t.Fatalf("expected hasMoreCached=true and hasMoreAfter=true, got %v %v", payload.HasMoreCached, payload.HasMoreAfter)
	}
}
