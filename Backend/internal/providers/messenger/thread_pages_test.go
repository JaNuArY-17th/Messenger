package messenger

import (
	"database/sql"
	"encoding/json"
	"messenger-native/backend/internal/providers/messenger/inbox"
	"net/http"
	"net/http/httptest"
	"testing"

	_ "github.com/mutecomm/go-sqlcipher/v4"
	_ "modernc.org/sqlite"
)

func newThreadPageTestMux(t *testing.T) *http.ServeMux {
	return newThreadPageTestMuxWithDriver(t, "sqlite")
}

func newThreadPageTestMuxWithDriver(t *testing.T, driver string) *http.ServeMux {
	t.Helper()
	db, err := sql.Open(driver, ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT ''); CREATE TABLE thread_participants (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '', PRIMARY KEY(thread_id, contact_id)); CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, snippet TEXT, avatar_url TEXT NOT NULL DEFAULT '', updated_at INTEGER, unread INTEGER, folder TEXT, last_read_at INTEGER NOT NULL DEFAULT 0, unread_message_count INTEGER, unread_snapshot_at INTEGER NOT NULL DEFAULT 0, is_group INTEGER NOT NULL DEFAULT 0, is_e2ee INTEGER NOT NULL DEFAULT 0, custom_emoji TEXT NOT NULL DEFAULT '', custom_emoji_image_url TEXT NOT NULL DEFAULT ''); CREATE TABLE thread_mutes (thread_id TEXT PRIMARY KEY, muted INTEGER); CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT, outgoing INTEGER, timestamp INTEGER); INSERT INTO threads (id, title, snippet, updated_at, unread, folder) VALUES ('c', 'C', '', 100, 1, 'inbox'), ('b', 'B', '', 100, 0, 'inbox'), ('a', 'A', '', 100, 1, 'inbox'), ('older', 'Older', '', 90, 1, 'inbox'), ('archive', 'Archive', '', 200, 1, 'archived')`); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	if _, err := db.Exec(`INSERT INTO threads (id, title, snippet, updated_at, unread, folder) VALUES ('42', 'Pinned', '', 50, 0, 'pending'), ('43', 'Other', '', 40, 0, 'pending')`); err != nil {
		t.Fatal(err)
	}
	inbox.RegisterThreadPageRoute(mux, db)
	return mux
}

func TestThreadPagesWithProductionSQLCipherDriver(t *testing.T) {
	mux := newThreadPageTestMuxWithDriver(t, "sqlite3")
	for _, tc := range []struct {
		url   string
		count int
	}{
		{"/v1/threads/page?folder=chats", 4},
		{"/v1/threads/page?folder=requests&ids=42,99", 1},
	} {
		recorder := httptest.NewRecorder()
		mux.ServeHTTP(recorder, httptest.NewRequest("GET", tc.url, nil))
		var page inbox.ThreadPage
		if recorder.Code != http.StatusOK {
			t.Fatalf("%s: status=%d body=%s", tc.url, recorder.Code, recorder.Body.String())
		}
		if err := json.Unmarshal(recorder.Body.Bytes(), &page); err != nil || len(page.Threads) != tc.count {
			t.Fatalf("%s: page=%+v error=%v", tc.url, page, err)
		}
	}
}

func TestThreadLookupForPinnedIDsRespectsFolder(t *testing.T) {
	mux := newThreadPageTestMux(t)
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest("GET", "/v1/threads/page?folder=requests&ids=42,99&limit=200", nil))
	var page inbox.ThreadPage
	if err := json.Unmarshal(recorder.Body.Bytes(), &page); err != nil {
		t.Fatal(err)
	}
	if recorder.Code != http.StatusOK || len(page.Threads) != 1 || page.Threads[0].ID != "42" {
		t.Fatalf("status=%d page=%+v", recorder.Code, page)
	}
	for _, query := range []string{"ids=42,invalid", "ids=0", "ids=42&beforeUpdatedAt=10&beforeID=42"} {
		recorder := httptest.NewRecorder()
		mux.ServeHTTP(recorder, httptest.NewRequest("GET", "/v1/threads/page?"+query, nil))
		if recorder.Code != http.StatusBadRequest {
			t.Fatalf("%s: %d", query, recorder.Code)
		}
	}
}

func TestThreadPagesUseStableUpdatedAtAndIDCursor(t *testing.T) {
	mux := newThreadPageTestMux(t)
	first := httptest.NewRecorder()
	mux.ServeHTTP(first, httptest.NewRequest("GET", "/v1/threads/page?folder=chats&limit=2", nil))
	if first.Code != http.StatusOK {
		t.Fatalf("first page status = %d: %s", first.Code, first.Body.String())
	}
	var firstPage inbox.ThreadPage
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
	var secondPage inbox.ThreadPage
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
	var unreadPage inbox.ThreadPage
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
