package inbox

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	_ "modernc.org/sqlite"
)

func TestUnreadMessageTotalReconcilesSnapshotsAndMessages(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	_, err = db.Exec(`
        CREATE TABLE threads (id TEXT PRIMARY KEY, unread INTEGER, unread_message_count INTEGER, unread_snapshot_at INTEGER, last_read_at INTEGER);
        CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT, outgoing INTEGER, timestamp INTEGER);
        INSERT INTO threads VALUES ('a',1,2,100,20), ('b',1,1,80,10), ('c',0,0,50,50);
        INSERT INTO messages VALUES ('old','a',0,90), ('new','a',0,110), ('sent','a',1,120), ('b1','b',0,70);
    `)
	if err != nil {
		t.Fatal(err)
	}
	check := func(want int64) {
		t.Helper()
		got, err := unreadMessageTotal(context.Background(), db)
		if err != nil || got == nil || *got != want {
			t.Fatalf("count=%v want=%d err=%v", got, want, err)
		}
	}
	check(4)
	// A refreshed snapshot already includes the newly received message.
	if _, err = db.Exec(`UPDATE threads SET unread_message_count=3, unread_snapshot_at=110 WHERE id='a'`); err != nil {
		t.Fatal(err)
	}
	check(4)
	// Reading a thread removes its baseline and does not affect other chats.
	if _, err = db.Exec(`UPDATE threads SET unread=0, last_read_at=110 WHERE id='a'`); err != nil {
		t.Fatal(err)
	}
	check(1)
	if _, err = db.Exec(`UPDATE threads SET unread_message_count=NULL WHERE id='b'`); err != nil {
		t.Fatal(err)
	}
	got, err := unreadMessageTotal(context.Background(), db)
	if err != nil || got != nil {
		t.Fatalf("unknown count=%v err=%v", got, err)
	}
}

func TestThreadPageUnreadCountsScopedByFolder(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	_, err = db.Exec(`
		CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT);
		CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT, avatar_url TEXT);
		CREATE TABLE thread_participants (thread_id TEXT, contact_id TEXT, nickname TEXT);
		CREATE TABLE thread_mutes (thread_id TEXT PRIMARY KEY, muted INTEGER NOT NULL DEFAULT 0);
		CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT, sender_id TEXT, body TEXT, timestamp INTEGER, outgoing INTEGER, unsent INTEGER NOT NULL DEFAULT 0);
		CREATE TABLE threads (
			id TEXT PRIMARY KEY, title TEXT, snippet TEXT, avatar_url TEXT,
			updated_at INTEGER, unread INTEGER, folder TEXT, last_read_at INTEGER,
			is_group INTEGER, is_e2ee INTEGER, custom_emoji TEXT, custom_emoji_image_url TEXT,
			unread_message_count INTEGER, unread_snapshot_at INTEGER
		);
		INSERT INTO threads VALUES
			('1', 'Inbox Read', 'hi', '', 200, 0, 'inbox', 200, 0, 0, '', '', 0, 200),
			('2', 'Request Unread', 'req', '', 300, 1, 'pending', 0, 0, 0, '', '', 5, 300),
			('3', 'Archived Unread', 'arc', '', 250, 1, 'archived', 0, 0, 0, '', '', 2, 250);
	`)
	if err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	RegisterThreadPageRoute(mux, db)

	fetch := func(path string) ThreadPage {
		t.Helper()
		req := httptest.NewRequest(http.MethodGet, path, nil)
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("%s status=%d body=%s", path, rec.Code, rec.Body.String())
		}
		var page ThreadPage
		if err := json.Unmarshal(rec.Body.Bytes(), &page); err != nil {
			t.Fatal(err)
		}
		return page
	}

	chats := fetch("/v1/threads/page?folder=chats")
	if chats.UnreadCount != 0 {
		t.Fatalf("chats unreadCount=%d want 0", chats.UnreadCount)
	}
	if chats.UnreadMessageCount == nil || *chats.UnreadMessageCount != 0 {
		t.Fatalf("chats unreadMessageCount=%v want 0", chats.UnreadMessageCount)
	}

	requests := fetch("/v1/threads/page?folder=requests")
	if requests.UnreadCount != 1 {
		t.Fatalf("requests unreadCount=%d want 1", requests.UnreadCount)
	}
	if requests.UnreadMessageCount == nil || *requests.UnreadMessageCount != 0 {
		t.Fatalf("requests unreadMessageCount=%v want 0 (inbox-only badge)", requests.UnreadMessageCount)
	}
}
