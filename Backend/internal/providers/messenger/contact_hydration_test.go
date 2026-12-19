package messenger

import (
	"context"
	"database/sql"
	"fmt"
	"testing"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	_ "modernc.org/sqlite"
)

func TestQueryPendingContactIDsDoesNotStarvePastFirst20CooldownIDs(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	for _, stmt := range []string{
		`CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, is_group INTEGER NOT NULL DEFAULT 0)`,
		`CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE thread_participants (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '', PRIMARY KEY(thread_id, contact_id))`,
		`CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL)`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}

	now := time.Now()
	cooldown := make(map[int64]time.Time)
	// Insert 25 unhydrated 1:1 threads ordered by updated_at DESC; first 20 are already in cooldown.
	for i := 1; i <= 25; i++ {
		id := int64(1000 + i)
		updatedAt := int64(30000 - i*100)
		if _, err := db.Exec(`INSERT INTO threads (id, title, avatar_url, updated_at, is_group) VALUES (?, '', '', ?, 0)`, fmt.Sprintf("%d", id), updatedAt); err != nil {
			t.Fatal(err)
		}
		if i <= 20 {
			cooldown[id] = now
		}
	}

	pending, err := queryPendingContactIDs(context.Background(), db, cooldown, now, 25)
	if err != nil {
		t.Fatal(err)
	}
	if len(pending) != 5 {
		t.Fatalf("pending count = %d, want 5 (threads 1021..1025); got %v", len(pending), pending)
	}
	if pending[0] != 1021 || pending[4] != 1025 {
		t.Fatalf("unexpected pending IDs: %v", pending)
	}
}

func TestPersistContactsAndParticipantsHandlesVerifyParticipantAndFillsAvatar(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	for _, stmt := range []string{
		`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`,
		`INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '7')`,
		`CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', snippet TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, unread INTEGER NOT NULL DEFAULT 0, folder TEXT NOT NULL DEFAULT 'inbox', last_read_at INTEGER NOT NULL DEFAULT 0, is_group INTEGER NOT NULL DEFAULT 0, is_e2ee INTEGER NOT NULL DEFAULT 1, unread_message_count INTEGER, unread_snapshot_at INTEGER NOT NULL DEFAULT 0, custom_emoji TEXT NOT NULL DEFAULT '', custom_emoji_image_url TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE thread_mutes (thread_id TEXT PRIMARY KEY, muted INTEGER NOT NULL)`,
		`CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE thread_participants (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '', PRIMARY KEY(thread_id, contact_id))`,
		`CREATE TABLE thread_message_ranges (thread_id TEXT PRIMARY KEY, has_more_before INTEGER NOT NULL, updated_at INTEGER NOT NULL)`,
		`CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL)`,
		`INSERT INTO threads (id, title, avatar_url, is_group, is_e2ee) VALUES ('9501', '', '', 0, 1)`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}

	batch := &table.LSTable{
		LSVerifyContactParticipantExist: []*table.LSVerifyContactParticipantExist{{
			ThreadKey: 9501,
			ContactID: 555,
			Name:      "Le Minh",
		}},
		LSDeleteThenInsertContact: []*table.LSDeleteThenInsertContact{{
			Id:                     555,
			Name:                   "Le Minh",
			ProfilePictureLargeUrl: "https://scontent.fbcdn.net/leminh_large.jpg",
		}},
	}
	if err := persistTable(context.Background(), db, batch); err != nil {
		t.Fatalf("persistTable: %v", err)
	}

	var title, avatar string
	if err := db.QueryRow(`SELECT title, avatar_url FROM threads WHERE id='9501'`).Scan(&title, &avatar); err != nil {
		t.Fatal(err)
	}
	if title != "Le Minh" || avatar != "https://scontent.fbcdn.net/leminh_large.jpg" {
		t.Fatalf("resolved thread = (%q, %q), want (Le Minh, large jpg)", title, avatar)
	}
}

func TestQueryPendingContactIDsSkipsE2EEThreadJIDsAndUsesHybridMapping(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	for _, stmt := range []string{
		`CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, is_group INTEGER NOT NULL DEFAULT 0, is_e2ee INTEGER NOT NULL DEFAULT 0, unread_message_count INTEGER, unread_snapshot_at INTEGER NOT NULL DEFAULT 0, custom_emoji TEXT NOT NULL DEFAULT '', custom_emoji_image_url TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE thread_participants (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '', PRIMARY KEY(thread_id, contact_id))`,
		`CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL)`,
		`CREATE TABLE hybrid_thread_mappings (fb_thread_key TEXT PRIMARY KEY, wa_thread_jid TEXT NOT NULL, thread_type INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL DEFAULT 0)`,
		`INSERT INTO threads (id, title, avatar_url, updated_at, is_group, is_e2ee) VALUES ('7230421387078851', '', '', 5000, 0, 1)`,
		`INSERT INTO hybrid_thread_mappings (fb_thread_key, wa_thread_jid, thread_type, updated_at) VALUES ('1000123456789', '7230421387078851', 15, 5000)`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}

	pending, err := queryPendingContactIDs(context.Background(), db, nil, time.Now(), 25)
	if err != nil {
		t.Fatal(err)
	}
	if len(pending) != 1 || pending[0] != 1000123456789 {
		t.Fatalf("pending = %v, want [1000123456789] (must skip Armadillo JID 7230421387078851)", pending)
	}
}

func TestHybridRemapPopulatesOneToOneParticipantAndResolvesTitleAndAvatar(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	for _, stmt := range []string{
		`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`,
		`INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '7')`,
		`CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', snippet TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, unread INTEGER NOT NULL DEFAULT 0, folder TEXT NOT NULL DEFAULT 'inbox', last_read_at INTEGER NOT NULL DEFAULT 0, is_group INTEGER NOT NULL DEFAULT 0, is_e2ee INTEGER NOT NULL DEFAULT 0, unread_message_count INTEGER, unread_snapshot_at INTEGER NOT NULL DEFAULT 0, custom_emoji TEXT NOT NULL DEFAULT '', custom_emoji_image_url TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE thread_mutes (thread_id TEXT PRIMARY KEY, muted INTEGER NOT NULL)`,
		`CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE thread_participants (thread_id TEXT PRIMARY KEY, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL)`,
		`CREATE TABLE thread_message_ranges (thread_id TEXT PRIMARY KEY, has_more_before INTEGER NOT NULL, updated_at INTEGER NOT NULL)`,
		`CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL)`,
		`CREATE TABLE hybrid_thread_mappings (fb_thread_key TEXT PRIMARY KEY, wa_thread_jid TEXT NOT NULL, thread_type INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL DEFAULT 0)`,
		`INSERT INTO contacts (id, name, avatar_url) VALUES ('1000123456789', 'Nguyen Van A', 'https://scontent.fbcdn.net/a.jpg')`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}

	batch := &table.LSTable{
		LSVerifyHybridThreadExists: []*table.LSVerifyHybridThreadExists{{
			ThreadKey:     1000123456789,
			ThreadJID:     7230421387078851,
			ThreadType:    table.ENCRYPTED_OVER_WA_ONE_TO_ONE,
			IsGroupThread: false,
		}},
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{{
			ThreadKey:               1000123456789,
			ThreadType:              table.ENCRYPTED_OVER_WA_ONE_TO_ONE,
			FolderName:              "inbox",
			LastActivityTimestampMs: 9000,
		}},
	}
	if err := persistTable(context.Background(), db, batch); err != nil {
		t.Fatalf("persistTable: %v", err)
	}

	var participantID, title, avatar string
	if err := db.QueryRow(`SELECT contact_id FROM thread_participants WHERE thread_id='7230421387078851'`).Scan(&participantID); err != nil {
		t.Fatalf("missing participant row: %v", err)
	}
	if participantID != "1000123456789" {
		t.Fatalf("participant contact_id = %q, want 1000123456789", participantID)
	}
	if err := db.QueryRow(`SELECT title, avatar_url FROM threads WHERE id='7230421387078851'`).Scan(&title, &avatar); err != nil {
		t.Fatal(err)
	}
	if title != "Nguyen Van A" || avatar != "https://scontent.fbcdn.net/a.jpg" {
		t.Fatalf("resolved thread = (%q, %q), want (Nguyen Van A, https://scontent.fbcdn.net/a.jpg)", title, avatar)
	}
}
