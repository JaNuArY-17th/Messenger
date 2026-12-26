package messenger

import (
	"context"
	"database/sql"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	searchstore "messenger-native/backend/internal/providers/messenger/storage/search"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	waTypes "go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
)

func newThreadAuditTestDB(t *testing.T) *sql.DB {
	t.Helper()
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	stmts := []string{
		`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`,
		`INSERT INTO backend_meta VALUES ('messenger_user_id', '100')`,
		`CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', snippet TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, unread INTEGER NOT NULL DEFAULT 0, folder TEXT NOT NULL DEFAULT 'inbox', last_read_at INTEGER NOT NULL DEFAULT 0, is_group INTEGER NOT NULL DEFAULT 0, is_e2ee INTEGER NOT NULL DEFAULT 0, custom_emoji TEXT NOT NULL DEFAULT '', custom_emoji_image_url TEXT NOT NULL DEFAULT '', unread_message_count INTEGER, unread_snapshot_at INTEGER NOT NULL DEFAULT 0)`,
		`CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0, send_status INTEGER NOT NULL DEFAULT 0, delivered_at INTEGER NOT NULL DEFAULT 0, unsent INTEGER NOT NULL DEFAULT 0, is_edited INTEGER NOT NULL DEFAULT 0, is_admin INTEGER NOT NULL DEFAULT 0, reply_to_id TEXT NOT NULL DEFAULT '', reply_to_sender_id TEXT NOT NULL DEFAULT '', reply_to_snippet TEXT NOT NULL DEFAULT '', sticker_id INTEGER NOT NULL DEFAULT 0, mentions TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE message_attachments (attachment_id TEXT PRIMARY KEY, message_id TEXT NOT NULL, filename TEXT NOT NULL DEFAULT '', mime_type TEXT NOT NULL DEFAULT '', attachment_kind TEXT NOT NULL DEFAULT '', playable_url TEXT NOT NULL DEFAULT '', preview_url TEXT NOT NULL DEFAULT '', preview_width INTEGER NOT NULL DEFAULT 0, preview_height INTEGER NOT NULL DEFAULT 0, file_size INTEGER NOT NULL DEFAULT 0, duration_ms INTEGER NOT NULL DEFAULT 0, url_expires_at INTEGER NOT NULL DEFAULT 0, local_data BLOB)`,
		`CREATE TABLE reactions (message_id TEXT NOT NULL, actor_id TEXT NOT NULL, emoji TEXT NOT NULL, count INTEGER NOT NULL DEFAULT 1, PRIMARY KEY (message_id, actor_id))`,
		`CREATE TABLE pinned_messages (thread_id TEXT NOT NULL, message_id TEXT NOT NULL, pinned_at INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (thread_id, message_id))`,
		`CREATE TABLE drafts (thread_id TEXT PRIMARY KEY, body TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE thread_participants (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '', is_admin INTEGER, PRIMARY KEY (thread_id, contact_id))`,
		`CREATE TABLE thread_mutes (thread_id TEXT PRIMARY KEY, muted INTEGER NOT NULL DEFAULT 0)`,
		`CREATE TABLE thread_themes (thread_id TEXT PRIMARY KEY, theme_id INTEGER NOT NULL DEFAULT 0, outgoing_color INTEGER NOT NULL DEFAULT 0)`,
		`CREATE TABLE thread_read_receipts (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, read_at INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (thread_id, contact_id))`,
		`CREATE TABLE thread_delivery_receipts (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, delivered_at INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (thread_id, contact_id))`,
		`CREATE TABLE thread_message_ranges (thread_id TEXT PRIMARY KEY, has_more_before INTEGER NOT NULL DEFAULT 1, updated_at INTEGER NOT NULL DEFAULT 0)`,
		`CREATE TABLE typing_indicators (thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, expires_at INTEGER NOT NULL, PRIMARY KEY (thread_id, sender_id))`,
		`CREATE TABLE hybrid_thread_mappings (fb_thread_key TEXT PRIMARY KEY, wa_thread_jid TEXT NOT NULL, thread_type INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL DEFAULT 0)`,
		`CREATE TABLE outbox (request_id TEXT PRIMARY KEY, state TEXT NOT NULL, message_id TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL)`,
	}
	for _, stmt := range stmts {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatalf("schema %q: %v", stmt, err)
		}
	}
	return db
}

func TestHybridRemapPreservesIsE2EEAndStaleSnapshotGuards(t *testing.T) {
	ctx := context.Background()
	db := newThreadAuditTestDB(t)
	if _, err := db.Exec(`
		INSERT INTO hybrid_thread_mappings (fb_thread_key, wa_thread_jid, thread_type, updated_at) VALUES ('500', '9001', 15, 5000);
		INSERT INTO threads (id, title, snippet, updated_at, unread, folder, last_read_at, is_group, is_e2ee)
		VALUES ('9001', 'Peer', 'Newest E2EE', 2000, 1, 'archived', 1500, 0, 1);
	`); err != nil {
		t.Fatal(err)
	}
	// Open Lightspeed snapshot (ThreadType ONE_TO_ONE => !IsWhatsApp) remaps 500 -> 9001
	// with older timestamp, unread=0, and empty FolderName. It must NOT downgrade is_e2ee,
	// clobber unread, overwrite snippet, or pull the archived thread back to inbox.
	batch := &table.LSTable{
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{{
			ThreadKey:               500,
			ThreadType:              table.ONE_TO_ONE,
			ThreadName:              "Peer",
			Snippet:                 "Old open snippet",
			LastActivityTimestampMs: 1000,
			UnreadMessageCount:      0,
			FolderName:              "",
		}},
		LSUpdateOrInsertThread: []*table.LSUpdateOrInsertThread{{
			ThreadKey:               500,
			ThreadType:              table.ONE_TO_ONE,
			Snippet:                 "Old partial",
			LastActivityTimestampMs: 1200,
			FolderName:              "",
		}},
	}
	if err := persistTable(ctx, db, batch); err != nil {
		t.Fatal(err)
	}
	var snippet, folder string
	var unread, isE2EE int
	if err := db.QueryRow(`SELECT snippet, folder, unread, is_e2ee FROM threads WHERE id='9001'`).Scan(&snippet, &folder, &unread, &isE2EE); err != nil {
		t.Fatal(err)
	}
	if isE2EE != 1 || unread != 1 || folder != "archived" || snippet != "Newest E2EE" {
		t.Fatalf("got is_e2ee=%d unread=%d folder=%q snippet=%q", isE2EE, unread, folder, snippet)
	}
}

func TestE2EESameSecondPrecisionClearsUnreadAndPreventsResurrection(t *testing.T) {
	ctx := context.Background()
	db := newThreadAuditTestDB(t)
	if _, err := db.Exec(`
		INSERT INTO threads (id, snippet, updated_at, unread, last_read_at, is_e2ee) VALUES
			('9001', 'hi', 1798303405789, 1, 0, 1),
			('9002', 'hey', 1798303405789, 1, 0, 1),
			('9003', 'yo', 1798303405789, 1, 0, 1);
		INSERT INTO outbox VALUES ('req1', 'sending', '');
	`); err != nil {
		t.Fatal(err)
	}
	// 1) Sending an E2EE text with second-truncated timestamp clears unread and bumps last_read_at >= updated_at.
	s := textSend{request: "req1", thread: 9001, self: 100, body: "reply"}
	if err := s.save(ctx, db, sendAck{"sent", "m-sent", 1798303405000}); err != nil {
		t.Fatal(err)
	}
	var unread int
	var lastRead int64
	if err := db.QueryRow(`SELECT unread, last_read_at FROM threads WHERE id='9001'`).Scan(&unread, &lastRead); err != nil {
		t.Fatal(err)
	}
	if unread != 0 || lastRead < 1798303405789 {
		t.Fatalf("textSend: unread=%d last_read_at=%d", unread, lastRead)
	}

	// 2) persistLocalReadState with same-second watermark prevents Lightspeed unread resurrection.
	if err := persistLocalReadState(ctx, db, nil, "9002", 1798303405000); err != nil {
		t.Fatal(err)
	}
	if err := persistTable(ctx, db, &table.LSTable{
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{{
			ThreadKey:               9002,
			ThreadType:              table.ENCRYPTED_OVER_WA_ONE_TO_ONE,
			LastActivityTimestampMs: 1798303405789,
			UnreadMessageCount:      1,
			FolderName:              "inbox",
		}},
	}); err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRow(`SELECT unread, last_read_at FROM threads WHERE id='9002'`).Scan(&unread, &lastRead); err != nil {
		t.Fatal(err)
	}
	if unread != 0 || lastRead < 1798303405789 {
		t.Fatalf("persistLocalReadState resurrected: unread=%d last_read_at=%d", unread, lastRead)
	}

	// 3) ReceiptTypeReadSelf with same-second timestamp clears unread and bumps last_read_at >= updated_at.
	state := &messengerRuntime{db: db, events: eventstore.New()}
	handleRealtimeE2EEReceipt(state, 100, &events.Receipt{
		MessageSource: waTypes.MessageSource{
			Chat:   waTypes.JID{User: "9003", Server: waTypes.MessengerServer},
			Sender: waTypes.JID{User: "100", Server: waTypes.MessengerServer},
		},
		Type:      waTypes.ReceiptTypeReadSelf,
		Timestamp: time.Unix(1798303405, 0),
	})
	if err := db.QueryRow(`SELECT unread, last_read_at FROM threads WHERE id='9003'`).Scan(&unread, &lastRead); err != nil {
		t.Fatal(err)
	}
	if unread != 0 || lastRead < 1798303405789 {
		t.Fatalf("ReceiptTypeReadSelf: unread=%d last_read_at=%d", unread, lastRead)
	}
}

func TestBackfillOlderIncomingMessageDoesNotMarkReadThreadUnread(t *testing.T) {
	ctx := context.Background()
	db := newThreadAuditTestDB(t)
	if _, err := db.Exec(`INSERT INTO threads (id, snippet, updated_at, unread, last_read_at) VALUES ('42', 'latest', 5000, 0, 0)`); err != nil {
		t.Fatal(err)
	}
	if err := persistTable(ctx, db, &table.LSTable{
		LSInsertMessage: []*table.LSInsertMessage{{
			ThreadKey:   42,
			MessageId:   "old-msg",
			SenderId:    200,
			Text:        "historical message",
			TimestampMs: 3000,
		}},
	}); err != nil {
		t.Fatal(err)
	}
	var unread int
	if err := db.QueryRow(`SELECT unread FROM threads WHERE id='42'`).Scan(&unread); err != nil {
		t.Fatal(err)
	}
	if unread != 0 {
		t.Fatalf("backfilled older message marked read thread unread=%d", unread)
	}
}

func TestEditAndUnsendLatestMessageUpdatesThreadSnippet(t *testing.T) {
	ctx := context.Background()
	db := newThreadAuditTestDB(t)
	state := &messengerRuntime{db: db, events: eventstore.New()}
	if _, err := db.Exec(`
		INSERT INTO threads (id, snippet, updated_at) VALUES ('42', 'original', 1000), ('43', 'e2ee orig', 1798303405789);
		INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing) VALUES
			('m1', '42', '100', 'original', 1000, 1),
			('m2', '43', '200', 'e2ee orig', 1798303405000, 0);
	`); err != nil {
		t.Fatal(err)
	}

	if err := applyLocalEdit(ctx, db, state.events, "m1", "edited latest"); err != nil {
		t.Fatal(err)
	}
	var snippet string
	if err := db.QueryRow(`SELECT snippet FROM threads WHERE id='42'`).Scan(&snippet); err != nil || snippet != "edited latest" {
		t.Fatalf("after local edit snippet=%q err=%v", snippet, err)
	}
	if err := applyLocalUnsend(ctx, db, state.events, "m1"); err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRow(`SELECT snippet FROM threads WHERE id='42'`).Scan(&snippet); err != nil || snippet != "[Message unsent]" {
		t.Fatalf("after local unsend snippet=%q err=%v", snippet, err)
	}

	applyRealtimeE2EEEdit(state, 100, "43", "m2", "e2ee edited")
	if err := db.QueryRow(`SELECT snippet FROM threads WHERE id='43'`).Scan(&snippet); err != nil || snippet != "e2ee edited" {
		t.Fatalf("after e2ee edit snippet=%q err=%v", snippet, err)
	}
	applyRealtimeE2EERevoke(state, 100, "43", "m2")
	if err := db.QueryRow(`SELECT snippet FROM threads WHERE id='43'`).Scan(&snippet); err != nil || snippet != "[Message unsent]" {
		t.Fatalf("after e2ee revoke snippet=%q err=%v", snippet, err)
	}
}

func TestThreadManagementSyncEventsHybridKeysAndCascadeDelete(t *testing.T) {
	ctx := context.Background()
	db := newThreadAuditTestDB(t)
	if _, err := db.Exec(`
		INSERT INTO hybrid_thread_mappings (fb_thread_key, wa_thread_jid, thread_type, updated_at) VALUES ('500', '9001', 15, 5000);
		INSERT INTO threads (id, title, folder, is_group, is_e2ee) VALUES ('9001', 'Old Name', 'pending', 0, 1);
		INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing) VALUES ('m1', '9001', '500', 'hello', 1000, 0);
		INSERT INTO message_attachments (attachment_id, message_id, attachment_kind) VALUES ('a1', 'm1', 'image');
		INSERT INTO reactions (message_id, actor_id, emoji) VALUES ('m1', '100', '👍');
		INSERT INTO drafts (thread_id, body) VALUES ('9001', 'draft');
		INSERT INTO thread_mutes (thread_id, muted) VALUES ('9001', 1);
	`); err != nil {
		t.Fatal(err)
	}
	state := &messengerRuntime{db: db, status: "connected", userID: 100, client: &messagix.Client{}, events: eventstore.New()}
	mgmtExec := &captureThreadMgmtExecutor{}
	readExec := &captureReadExecutor{}
	state.threadMgmtTaskExecutor = mgmtExec
	state.readTaskExecutor = readExec
	mux := http.NewServeMux()
	registerThreadManagementRoutes(mux, state)
	registerThreadReadRoute(mux, state)

	// directThreadPeer resolves hybrid peer via hybrid_thread_mappings even when thread_participants is empty.
	peer, err := directThreadPeer(ctx, state, "9001")
	if err != nil || peer != 500 {
		t.Fatalf("directThreadPeer=%d err=%v want 500", peer, err)
	}

	// Mark read resolves hybrid fb_thread_key 500 for ThreadMarkReadTask.
	rec := postThreadRead(t, mux, "9001")
	if rec.Code != http.StatusOK || len(readExec.tasks) != 1 || readExec.tasks[0].(*socket.ThreadMarkReadTask).ThreadId != 500 {
		t.Fatalf("mark read status=%d tasks=%+v", rec.Code, readExec.tasks)
	}

	// Accept request resolves hybrid key, moves local folder to inbox, and emits sync_events.
	rec = httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/v1/threads/9001/accept-request", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("accept status=%d", rec.Code)
	}
	var folder string
	if err := db.QueryRow(`SELECT folder FROM threads WHERE id='9001'`).Scan(&folder); err != nil || folder != "inbox" {
		t.Fatalf("accept folder=%q err=%v", folder, err)
	}
	if mgmtExec.tasks[0].(*socket.AcceptMessageRequestTask).ThreadKey != 500 {
		t.Fatalf("accept upstream key=%d want 500", mgmtExec.tasks[0].(*socket.AcceptMessageRequestTask).ThreadKey)
	}

	// Rename resolves hybrid key and emits sync_events.
	rec = httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodPut, "/v1/threads/9001/name", strings.NewReader(`{"name":"Renamed"}`)))
	if rec.Code != http.StatusOK || mgmtExec.tasks[1].(*socket.RenameThreadTask).ThreadKey != 500 {
		t.Fatalf("rename status=%d task=%+v", rec.Code, mgmtExec.tasks[1])
	}

	// LSUpdateThreadMuteSetting emits sync_events.
	var beforeMuteSeq int
	_ = db.QueryRow(`SELECT COALESCE(MAX(sequence), 0) FROM sync_events`).Scan(&beforeMuteSeq)
	if err := persistTable(ctx, db, &table.LSTable{
		LSUpdateThreadMuteSetting: []*table.LSUpdateThreadMuteSetting{{
			ThreadKey:        500,
			MuteExpireTimeMS: time.Now().Add(time.Hour).UnixMilli(),
		}},
	}); err != nil {
		t.Fatal(err)
	}
	var afterMuteSeq int
	_ = db.QueryRow(`SELECT COALESCE(MAX(sequence), 0) FROM sync_events`).Scan(&afterMuteSeq)
	if afterMuteSeq <= beforeMuteSeq {
		t.Fatalf("LSUpdateThreadMuteSetting did not emit sync_events: before=%d after=%d", beforeMuteSeq, afterMuteSeq)
	}

	// Permanent delete (removeType=2) cascades child tables and emits sync_events.
	rec = httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodDelete, "/v1/threads/9001", strings.NewReader(`{"removeType":2}`)))
	if rec.Code != http.StatusOK || mgmtExec.tasks[2].(*socket.DeleteThreadTask).ThreadKey != 500 {
		t.Fatalf("delete status=%d task=%+v", rec.Code, mgmtExec.tasks[2])
	}
	for _, tbl := range []string{"threads", "messages", "message_attachments", "reactions", "drafts", "thread_mutes"} {
		var count int
		if err := db.QueryRow(`SELECT COUNT(*) FROM ` + tbl).Scan(&count); err != nil || count != 0 {
			t.Fatalf("table %s count=%d err=%v (expected cascade delete)", tbl, count, err)
		}
	}
}

func TestSearchThreadsResolvesHybridContacts(t *testing.T) {
	db := newThreadAuditTestDB(t)
	if _, err := db.Exec(`
		INSERT INTO contacts (id, name, avatar_url) VALUES ('500', 'Thanh Thủy', 'https://example.com/tt.jpg');
		INSERT INTO hybrid_thread_mappings (fb_thread_key, wa_thread_jid, thread_type, updated_at) VALUES ('500', '9001', 15, 5000);
		INSERT INTO threads (id, title, snippet, updated_at, is_e2ee) VALUES ('9001', '', 'hi', 5000, 1);
	`); err != nil {
		t.Fatal(err)
	}
	results, err := (searchstore.Store{DB: db}).SearchThreads(context.Background(), "Th")
	if err != nil {
		t.Fatal(err)
	}
	if len(results) != 1 || results[0]["threadID"] != "9001" || results[0]["title"] != "Thanh Thủy" || results[0]["avatarURL"] != "https://example.com/tt.jpg" {
		t.Fatalf("unexpected search results: %+v", results)
	}
}
