//go:build sqlite_fts5

package messenger

import (
	"context"
	"database/sql"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

func openStickerFixtureDB(t *testing.T) *sql.DB {
	t.Helper()
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	statements := []string{
		`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`,
		`INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '7')`,
		`CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL, snippet TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, unread INTEGER NOT NULL DEFAULT 0, folder TEXT NOT NULL DEFAULT 'inbox', last_read_at INTEGER NOT NULL DEFAULT 0)`,
		`CREATE TABLE thread_mutes (thread_id TEXT PRIMARY KEY, muted INTEGER NOT NULL)`,
		`CREATE TABLE thread_read_receipts (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, read_at INTEGER NOT NULL, PRIMARY KEY(thread_id, contact_id))`,
		`CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0, send_status INTEGER NOT NULL DEFAULT 0, reply_to_id TEXT NOT NULL DEFAULT '', reply_to_sender_id TEXT NOT NULL DEFAULT '', reply_to_snippet TEXT NOT NULL DEFAULT '', sticker_id INTEGER NOT NULL DEFAULT 0)`,
		`CREATE TABLE thread_message_ranges (thread_id TEXT PRIMARY KEY, has_more_before INTEGER NOT NULL, updated_at INTEGER NOT NULL)`,
		`CREATE TABLE message_attachments (attachment_id TEXT PRIMARY KEY, message_id TEXT NOT NULL, filename TEXT, mime_type TEXT, attachment_kind TEXT NOT NULL DEFAULT '', playable_url TEXT, preview_url TEXT, preview_width INTEGER, preview_height INTEGER, file_size INTEGER NOT NULL DEFAULT 0, duration_ms INTEGER NOT NULL DEFAULT 0, object_id TEXT NOT NULL DEFAULT '', server_media_type TEXT NOT NULL DEFAULT '', url_expires_at INTEGER NOT NULL DEFAULT 0, local_data BLOB)`,
		`CREATE TABLE reactions (message_id TEXT NOT NULL, actor_id TEXT NOT NULL, emoji TEXT NOT NULL, count INTEGER, PRIMARY KEY(message_id, actor_id))`,
		`CREATE TABLE typing_indicators (thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, expires_at INTEGER NOT NULL, PRIMARY KEY(thread_id, sender_id))`,
		`CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL)`,
		`INSERT INTO threads (id, title) VALUES ('42', 'Test thread')`,
	}
	for _, statement := range statements {
		if _, err := db.Exec(statement); err != nil {
			t.Fatal(err)
		}
	}
	if err := schema.EnsureThreadColumns(db); err != nil {
		t.Fatalf("upgrade fixture schema: %v", err)
	}
	return db
}

func TestPersistTableRecordsStickerIDAndCatalogQueries(t *testing.T) {
	db := openStickerFixtureDB(t)
	batch := &table.LSTable{
		LSInsertMessage: []*table.LSInsertMessage{
			{MessageId: "m_stk", ThreadKey: 42, SenderId: 8, TimestampMs: 1000, SendStatus: 2, StickerId: 8877},
			{MessageId: "m_gif", ThreadKey: 42, SenderId: 8, TimestampMs: 2000, SendStatus: 2},
		},
		LSInsertStickerAttachment: []*table.LSInsertStickerAttachment{{
			AttachmentFbid: "stk_1",
			MessageId:      "m_stk",
			ImageUrl:       "https://scontent.fbcdn.net/sticker.webp",
			PreviewWidth:   256,
			PreviewHeight:  256,
		}},
		LSInsertAttachment: []*table.LSInsertAttachment{{
			AttachmentFbid:      "gif_1",
			MessageId:           "m_gif",
			Filename:            "fun.gif",
			PlayableUrlMimeType: "image/gif",
			PlayableUrl:         "https://scontent.fbcdn.net/fun.gif",
			PreviewUrl:          "https://scontent.fbcdn.net/fun_preview.gif",
			PreviewWidth:        480,
			PreviewHeight:       480,
			Filesize:            12345,
		}},
	}
	if err := persistTable(context.Background(), db, batch); err != nil {
		t.Fatalf("persistTable: %v", err)
	}
	var stickerID int64
	if err := db.QueryRow(`SELECT sticker_id FROM messages WHERE id='m_stk'`).Scan(&stickerID); err != nil {
		t.Fatal(err)
	}
	if stickerID != 8877 {
		t.Fatalf("messages.sticker_id = %d, want 8877", stickerID)
	}
	stickers, err := queryStickerCatalog(context.Background(), db)
	if err != nil {
		t.Fatal(err)
	}
	if len(stickers) != 1 || stickers[0].StickerID != "8877" || stickers[0].AttachmentID != "stk_1" {
		t.Fatalf("sticker catalog = %+v, want one entry for sticker 8877", stickers)
	}
	gifs, err := queryGifCatalog(context.Background(), db)
	if err != nil {
		t.Fatal(err)
	}
	if len(gifs) != 1 || gifs[0].AttachmentID != "gif_1" || gifs[0].HasLocalData {
		t.Fatalf("gif catalog = %+v, want one remote entry for gif_1", gifs)
	}
}

func TestStickerCatalogDeduplicatesByStickerIDNewestFirst(t *testing.T) {
	db := openStickerFixtureDB(t)
	batch := &table.LSTable{
		LSInsertMessage: []*table.LSInsertMessage{
			{MessageId: "m_old", ThreadKey: 42, SenderId: 8, TimestampMs: 1000, SendStatus: 2, StickerId: 555},
			{MessageId: "m_new", ThreadKey: 42, SenderId: 8, TimestampMs: 5000, SendStatus: 2, StickerId: 555},
		},
		LSInsertStickerAttachment: []*table.LSInsertStickerAttachment{
			{AttachmentFbid: "stk_old", MessageId: "m_old", ImageUrl: "https://scontent.fbcdn.net/old.webp"},
			{AttachmentFbid: "stk_new", MessageId: "m_new", ImageUrl: "https://scontent.fbcdn.net/new.webp"},
		},
	}
	if err := persistTable(context.Background(), db, batch); err != nil {
		t.Fatalf("persistTable: %v", err)
	}
	stickers, err := queryStickerCatalog(context.Background(), db)
	if err != nil {
		t.Fatal(err)
	}
	if len(stickers) != 1 || stickers[0].StickerID != "555" || stickers[0].AttachmentID != "stk_new" {
		t.Fatalf("sticker catalog = %+v, want deduplicated newest attachment stk_new", stickers)
	}
}

func TestSchemaMigrationNineAddsStickerIDColumn(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL); CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0); CREATE TABLE outbox (request_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, body TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'queued', created_at INTEGER NOT NULL)`); err != nil {
		t.Fatal(err)
	}
	if err := schema.MigrateDatabaseSchema(context.Background(), db); err != nil {
		t.Fatalf("migrate: %v", err)
	}
	if !hasTableColumn(t, db, "messages", "sticker_id") {
		t.Fatal("messages.sticker_id column was not migrated")
	}
	if _, err := db.Exec(`INSERT INTO messages (id, thread_id, sender_id, timestamp, outgoing) VALUES ('m1', 't1', '7', 1, 1)`); err != nil {
		t.Fatal(err)
	}
	var stickerID int64
	if err := db.QueryRow(`SELECT sticker_id FROM messages WHERE id='m1'`).Scan(&stickerID); err != nil {
		t.Fatal(err)
	}
	if stickerID != 0 {
		t.Fatalf("sticker_id default = %d, want 0", stickerID)
	}
}
