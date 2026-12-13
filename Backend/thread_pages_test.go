package main

import (
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	_ "modernc.org/sqlite"
)

func newThreadPageTestMux(t *testing.T) *http.ServeMux {
	t.Helper()
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, snippet TEXT, updated_at INTEGER, unread INTEGER, folder TEXT); CREATE TABLE thread_mutes (thread_id TEXT PRIMARY KEY, muted INTEGER); INSERT INTO threads VALUES ('c', 'C', '', 100, 1, 'inbox'), ('b', 'B', '', 100, 0, 'inbox'), ('a', 'A', '', 100, 1, 'inbox'), ('older', 'Older', '', 90, 1, 'inbox'), ('archive', 'Archive', '', 200, 1, 'archived')`); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	registerThreadPageRoute(mux, db)
	return mux
}

func TestThreadPagesUseStableUpdatedAtAndIDCursor(t *testing.T) {
	mux := newThreadPageTestMux(t)
	first := httptest.NewRecorder()
	mux.ServeHTTP(first, httptest.NewRequest("GET", "/v1/threads/page?folder=chats&limit=2", nil))
	if first.Code != http.StatusOK {
		t.Fatalf("first page status = %d: %s", first.Code, first.Body.String())
	}
	var firstPage backendThreadPage
	if err := json.Unmarshal(first.Body.Bytes(), &firstPage); err != nil {
		t.Fatal(err)
	}
	if len(firstPage.Threads) != 2 || firstPage.Threads[0].ID != "c" || firstPage.Threads[1].ID != "b" || !firstPage.HasMore || firstPage.NextCursor == nil {
		t.Fatalf("first page = %#v", firstPage)
	}
	if firstPage.UnreadCount != 4 {
		t.Fatalf("unread count = %d, want total across folders of 4", firstPage.UnreadCount)
	}
	secondURL := "/v1/threads/page?folder=chats&limit=2&beforeUpdatedAt=100&beforeID=b"
	second := httptest.NewRecorder()
	mux.ServeHTTP(second, httptest.NewRequest("GET", secondURL, nil))
	var secondPage backendThreadPage
	if err := json.Unmarshal(second.Body.Bytes(), &secondPage); err != nil {
		t.Fatal(err)
	}
	if second.Code != http.StatusOK || len(secondPage.Threads) != 2 || secondPage.Threads[0].ID != "a" || secondPage.Threads[1].ID != "older" || secondPage.HasMore {
		t.Fatalf("second page status=%d page=%#v", second.Code, secondPage)
	}
}

func TestThreadPagesFilterUnreadAndRejectPartialCursor(t *testing.T) {
	mux := newThreadPageTestMux(t)
	unread := httptest.NewRecorder()
	mux.ServeHTTP(unread, httptest.NewRequest("GET", "/v1/threads/page?folder=chats&limit=10&unreadOnly=true", nil))
	var unreadPage backendThreadPage
	if err := json.Unmarshal(unread.Body.Bytes(), &unreadPage); err != nil {
		t.Fatal(err)
	}
	if unread.Code != http.StatusOK || len(unreadPage.Threads) != 3 {
		t.Fatalf("unread filter status=%d threads=%#v", unread.Code, unreadPage.Threads)
	}
	partial := httptest.NewRecorder()
	mux.ServeHTTP(partial, httptest.NewRequest("GET", "/v1/threads/page?beforeID=b", nil))
	if partial.Code != http.StatusBadRequest {
		t.Fatalf("partial cursor status=%d, want %d", partial.Code, http.StatusBadRequest)
	}
}
