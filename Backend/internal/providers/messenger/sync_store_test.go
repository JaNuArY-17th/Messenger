package messenger

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	messengermessages "messenger-native/backend/internal/providers/messenger/storage/messages"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	_ "modernc.org/sqlite"
)

func TestEnsureThreadColumnsUpgradesExistingDatabase(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL)`); err != nil {
		t.Fatal(err)
	}
	if err := schema.EnsureThreadColumns(db); err != nil {
		t.Fatalf("first schema upgrade: %v", err)
	}
	if err := schema.EnsureThreadColumns(db); err != nil {
		t.Fatalf("repeat schema check: %v", err)
	}
	if _, err := db.Exec(`INSERT INTO threads (id, title) VALUES ('thread-1', 'Legacy thread')`); err != nil {
		t.Fatal(err)
	}
	var folder string
	if err := db.QueryRow(`SELECT folder FROM threads WHERE id='thread-1'`).Scan(&folder); err != nil {
		t.Fatal(err)
	}
	if folder != "inbox" {
		t.Fatalf("legacy thread folder = %q, want inbox", folder)
	}
	var lastRead int64
	if err := db.QueryRow(`SELECT last_read_at FROM threads WHERE id='thread-1'`).Scan(&lastRead); err != nil {
		t.Fatal(err)
	}
	if lastRead != 0 {
		t.Fatalf("legacy read watermark = %d, want 0", lastRead)
	}
	var isGroup, isE2EE bool
	if err := db.QueryRow(`SELECT is_group, is_e2ee FROM threads WHERE id='thread-1'`).Scan(&isGroup, &isE2EE); err != nil {
		t.Fatal(err)
	}
	if isGroup || isE2EE {
		t.Fatalf("legacy E2EE flags = group:%t encrypted:%t, want false/false", isGroup, isE2EE)
	}
}

func TestPersistTableWritesDurableDelta(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	statements := []string{
		`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`,
		`INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '7')`,
		`CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL, snippet TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, unread INTEGER NOT NULL DEFAULT 0, folder TEXT NOT NULL DEFAULT 'inbox', last_read_at INTEGER NOT NULL DEFAULT 0, unread_message_count INTEGER, unread_snapshot_at INTEGER NOT NULL DEFAULT 0, custom_emoji TEXT NOT NULL DEFAULT '', custom_emoji_image_url TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE thread_mutes (thread_id TEXT PRIMARY KEY, muted INTEGER NOT NULL)`,
		`CREATE TABLE thread_read_receipts (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, read_at INTEGER NOT NULL, PRIMARY KEY(thread_id, contact_id))`,
		`CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0, send_status INTEGER NOT NULL DEFAULT 0, reply_to_id TEXT NOT NULL DEFAULT '', reply_to_sender_id TEXT NOT NULL DEFAULT '', reply_to_snippet TEXT NOT NULL DEFAULT '')`,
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
	batch := &table.LSTable{
		LSUpdateThreadSnippet: []*table.LSUpdateThreadSnippet{{ThreadKey: 42, Snippet: "New message"}},
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{{
			ThreadKey:                    42,
			ThreadName:                   "Test thread",
			Snippet:                      "New message",
			LastActivityTimestampMs:      1234,
			LastReadWatermarkTimestampMs: 100,
			UnreadMessageCount:           2,
			FolderName:                   "inbox",
		}},
		LSInsertMessage: []*table.LSInsertMessage{
			{ThreadKey: 42, MessageId: "incoming-1", SenderId: 8, Text: "hello", TimestampMs: 120},
			{ThreadKey: 42, MessageId: "outgoing-1", SenderId: 7, Text: "hi", TimestampMs: 130},
		},
		LSInsertNewMessageRange: []*table.LSInsertNewMessageRange{{ThreadKey: 42, HasMoreBefore: true}},
		LSUpdateTypingIndicator: []*table.LSUpdateTypingIndicator{{ThreadKey: 42, SenderId: 8, IsTyping: true}},
	}
	notifier := eventstore.New()
	firstWaiter := notifier.Snapshot()
	if err := persistTable(context.Background(), db, batch, notifier); err != nil {
		t.Fatalf("persist sync table: %v", err)
	}
	var unreadCount, snapshotAt int64
	if err := db.QueryRow(`SELECT unread_message_count, unread_snapshot_at FROM threads WHERE id='42'`).Scan(&unreadCount, &snapshotAt); err != nil || unreadCount != 2 || snapshotAt != 1234 {
		t.Fatalf("unread snapshot: count=%d timestamp=%d err=%v", unreadCount, snapshotAt, err)
	}
	select {
	case <-firstWaiter:
	default:
		t.Fatal("persisted sync delta did not wake event subscribers")
	}
	var threadID string
	if err := db.QueryRow(`SELECT thread_id FROM sync_events ORDER BY sequence DESC LIMIT 1`).Scan(&threadID); err != nil {
		t.Fatal(err)
	}
	if threadID != "42" {
		t.Fatalf("sync event thread ID = %q, want 42", threadID)
	}
	var typingExpiry int64
	if err := db.QueryRow(`SELECT expires_at FROM typing_indicators WHERE thread_id='42' AND sender_id='8'`).Scan(&typingExpiry); err != nil {
		t.Fatalf("persist typing indicator: %v", err)
	}
	if typingExpiry <= time.Now().UnixMilli() || typingExpiry > time.Now().Add(9*time.Second).UnixMilli() {
		t.Fatalf("typing indicator expiry = %d, want within the next 8 seconds", typingExpiry)
	}
	var unread bool
	if err := db.QueryRow(`SELECT unread FROM threads WHERE id='42'`).Scan(&unread); err != nil {
		t.Fatal(err)
	}
	if !unread {
		t.Fatal("thread with unread messages was persisted as read")
	}
	var hasMoreBefore bool
	if err := db.QueryRow(`SELECT has_more_before FROM thread_message_ranges WHERE thread_id='42'`).Scan(&hasMoreBefore); err != nil {
		t.Fatal(err)
	}
	if !hasMoreBefore {
		t.Fatal("upstream message range did not persist has_more_before=true")
	}
	// HasMoreAfter-clearing updates (UnknownBool2=false, UnknownBool3=false) must NOT exhaust HasMoreBefore.
	if err := persistTable(context.Background(), db, &table.LSTable{LSUpdateExistingMessageRange: []*table.LSUpdateExistingMessageRange{{ThreadKey: 42, UnknownBool2: false, UnknownBool3: false}}}); err != nil {
		t.Fatalf("persist HasMoreAfter message range: %v", err)
	}
	if err := db.QueryRow(`SELECT has_more_before FROM thread_message_ranges WHERE thread_id='42'`).Scan(&hasMoreBefore); err != nil {
		t.Fatal(err)
	}
	if !hasMoreBefore {
		t.Fatal("HasMoreAfter message range unexpectedly exhausted has_more_before")
	}
	// UnknownBool2 && !UnknownBool3 clears HasMoreBefore per mautrix-meta backfill.go.
	if err := persistTable(context.Background(), db, &table.LSTable{LSUpdateExistingMessageRange: []*table.LSUpdateExistingMessageRange{{ThreadKey: 42, UnknownBool2: true, UnknownBool3: false}}}); err != nil {
		t.Fatalf("persist exhausted message range: %v", err)
	}
	if err := db.QueryRow(`SELECT has_more_before FROM thread_message_ranges WHERE thread_id='42'`).Scan(&hasMoreBefore); err != nil {
		t.Fatal(err)
	}
	if hasMoreBefore {
		t.Fatal("upstream message range exhaustion was not persisted")
	}
	var incomingOutgoing, outgoingOutgoing bool
	if err := db.QueryRow(`SELECT outgoing FROM messages WHERE id='incoming-1'`).Scan(&incomingOutgoing); err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRow(`SELECT outgoing FROM messages WHERE id='outgoing-1'`).Scan(&outgoingOutgoing); err != nil {
		t.Fatal(err)
	}
	if incomingOutgoing || !outgoingOutgoing {
		t.Fatalf("message ownership flags = incoming:%t outgoing:%t, want false/true", incomingOutgoing, outgoingOutgoing)
	}

	reactionWaiter := notifier.Snapshot()
	if err := persistTable(context.Background(), db, &table.LSTable{
		LSUpsertReaction: []*table.LSUpsertReaction{{MessageId: "incoming-1", ActorId: 8, Reaction: "👍"}},
	}, notifier); err != nil {
		t.Fatalf("persist reaction sync delta: %v", err)
	}
	select {
	case <-reactionWaiter:
	default:
		t.Fatal("reaction-only sync delta did not wake event subscribers")
	}
	if err := db.QueryRow(`SELECT thread_id FROM sync_events ORDER BY sequence DESC LIMIT 1`).Scan(&threadID); err != nil {
		t.Fatal(err)
	}
	if threadID != "42" {
		t.Fatalf("reaction sync event thread ID = %q, want 42", threadID)
	}
	typingWaiter := notifier.Snapshot()
	if err := persistTable(context.Background(), db, &table.LSTable{
		LSUpdateTypingIndicator: []*table.LSUpdateTypingIndicator{{ThreadKey: 42, SenderId: 8, IsTyping: false}},
	}, notifier); err != nil {
		t.Fatalf("clear typing indicator: %v", err)
	}
	select {
	case <-typingWaiter:
	default:
		t.Fatal("typing-only sync delta did not wake event subscribers")
	}
	var typingRows int
	if err := db.QueryRow(`SELECT COUNT(*) FROM typing_indicators WHERE thread_id='42' AND sender_id='8'`).Scan(&typingRows); err != nil || typingRows != 0 {
		t.Fatalf("typing rows after stop = %d, err=%v; want 0", typingRows, err)
	}
}

func TestPersistTableRejectsDeltaFromPreviousAccount(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	for _, statement := range []string{
		`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`,
		`INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '8')`,
		`CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL, snippet TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, unread INTEGER NOT NULL DEFAULT 0, folder TEXT NOT NULL DEFAULT 'inbox', last_read_at INTEGER NOT NULL DEFAULT 0, unread_message_count INTEGER, unread_snapshot_at INTEGER NOT NULL DEFAULT 0, custom_emoji TEXT NOT NULL DEFAULT '', custom_emoji_image_url TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE thread_mutes (thread_id TEXT PRIMARY KEY, muted INTEGER NOT NULL)`,
		`CREATE TABLE thread_read_receipts (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, read_at INTEGER NOT NULL, PRIMARY KEY(thread_id, contact_id))`,
		`CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0, send_status INTEGER NOT NULL DEFAULT 0, reply_to_id TEXT NOT NULL DEFAULT '', reply_to_sender_id TEXT NOT NULL DEFAULT '', reply_to_snippet TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE thread_message_ranges (thread_id TEXT PRIMARY KEY, has_more_before INTEGER NOT NULL, updated_at INTEGER NOT NULL)`,
		`CREATE TABLE message_attachments (attachment_id TEXT PRIMARY KEY, message_id TEXT NOT NULL, filename TEXT, mime_type TEXT, attachment_kind TEXT NOT NULL DEFAULT '', playable_url TEXT, preview_url TEXT, preview_width INTEGER, preview_height INTEGER, file_size INTEGER NOT NULL DEFAULT 0, duration_ms INTEGER NOT NULL DEFAULT 0, object_id TEXT NOT NULL DEFAULT '', server_media_type TEXT NOT NULL DEFAULT '', url_expires_at INTEGER NOT NULL DEFAULT 0, local_data BLOB)`,
		`CREATE TABLE reactions (message_id TEXT NOT NULL, actor_id TEXT NOT NULL, emoji TEXT NOT NULL, count INTEGER, PRIMARY KEY(message_id, actor_id))`,
		`CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL)`,
		`INSERT INTO threads (id, title, snippet) VALUES ('42', 'Current account', 'unchanged')`,
	} {
		if _, err := db.Exec(statement); err != nil {
			t.Fatal(err)
		}
	}

	ctx := context.WithValue(context.Background(), accountIDContextKey{}, "7")
	batch := &table.LSTable{LSUpdateThreadSnippet: []*table.LSUpdateThreadSnippet{{ThreadKey: 42, Snippet: "stale data"}}}
	if err := persistTable(ctx, db, batch); err == nil {
		t.Fatal("stale account delta was persisted")
	}
	var snippet string
	if err := db.QueryRow(`SELECT snippet FROM threads WHERE id='42'`).Scan(&snippet); err != nil {
		t.Fatal(err)
	}
	if snippet != "unchanged" {
		t.Fatalf("thread snippet = %q, want unchanged", snippet)
	}
}

func TestLocalThreadMutationsCommitBeforeNotifyingSubscribers(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE threads (id TEXT PRIMARY KEY, unread INTEGER NOT NULL, last_read_at INTEGER NOT NULL); CREATE TABLE thread_mutes (thread_id TEXT PRIMARY KEY, muted INTEGER NOT NULL); CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL); INSERT INTO threads VALUES ('42', 1, 10);`); err != nil {
		t.Fatal(err)
	}
	notifier := eventstore.New()
	firstWaiter := notifier.Snapshot()
	if err := persistLocalReadState(context.Background(), db, notifier, "42", 20); err != nil {
		t.Fatalf("persist local read state: %v", err)
	}
	select {
	case <-firstWaiter:
	default:
		t.Fatal("committed read state did not wake subscribers")
	}
	var unread bool
	var watermark int64
	var readEventThread string
	if err := db.QueryRow(`SELECT unread, last_read_at FROM threads WHERE id='42'`).Scan(&unread, &watermark); err != nil {
		t.Fatal(err)
	}
	if unread || watermark != 20 {
		t.Fatalf("read state = unread:%t watermark:%d, want false/20", unread, watermark)
	}
	if err := db.QueryRow(`SELECT thread_id FROM sync_events ORDER BY sequence DESC LIMIT 1`).Scan(&readEventThread); err != nil || readEventThread != "42" {
		t.Fatalf("read sync event thread = %q, err=%v", readEventThread, err)
	}
	secondWaiter := notifier.Snapshot()
	if err := persistLocalMuteState(context.Background(), db, notifier, "42", true); err != nil {
		t.Fatalf("persist local mute state: %v", err)
	}
	select {
	case <-secondWaiter:
	default:
		t.Fatal("committed mute state did not wake subscribers")
	}
	var muted bool
	if err := db.QueryRow(`SELECT muted FROM thread_mutes WHERE thread_id='42'`).Scan(&muted); err != nil || !muted {
		t.Fatalf("muted = %t, err=%v; want true", muted, err)
	}
}

func TestNormalizeFolder(t *testing.T) {
	cases := map[string]string{
		"INBOX":       "inbox",
		"pending":     "pending",
		"Marketplace": "marketplace",
		"archived":    "archived",
		"":            "inbox",
	}
	for input, want := range cases {
		if got := schema.NormalizeFolder(input); got != want {
			t.Errorf("schema.NormalizeFolder(%q) = %q, want %q", input, got, want)
		}
	}
}

func TestQueryMessagePageUsesStableTimestampAndIDCursor(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT ''); CREATE TABLE thread_participants (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '', PRIMARY KEY(thread_id, contact_id)); CREATE TABLE messages (id TEXT, thread_id TEXT, sender_id TEXT, body TEXT, timestamp INTEGER, outgoing INTEGER, send_status INTEGER NOT NULL DEFAULT 0, delivered_at INTEGER NOT NULL DEFAULT 0, reply_to_id TEXT NOT NULL DEFAULT '', reply_to_sender_id TEXT NOT NULL DEFAULT '', reply_to_snippet TEXT NOT NULL DEFAULT '', unsent INTEGER NOT NULL DEFAULT 0, is_edited INTEGER NOT NULL DEFAULT 0, is_admin INTEGER NOT NULL DEFAULT 0, mentions TEXT NOT NULL DEFAULT '')`); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"a", "b", "c", "d"} {
		if _, err := db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing) VALUES (?, 'thread', 'user', ?, 1000, 0)`, id, id); err != nil {
			t.Fatal(err)
		}
	}
	rows, err := messengermessages.QueryPage(context.Background(), db, "thread", 1000, "c", 2)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var got []string
	for rows.Next() {
		var id, threadID, senderID, senderName, senderAvatar, body, replyToID, replyToSender, replyToSnippet, mentions string
		var timestamp, sendStatus, deliveredAt, isEdited, isAdmin, unsent int64
		var outgoing bool
		if err := rows.Scan(&id, &threadID, &senderID, &senderName, &senderAvatar, &body, &timestamp, &outgoing, &sendStatus, &deliveredAt, &isEdited, &isAdmin, &replyToID, &replyToSender, &replyToSnippet, &mentions, &unsent); err != nil {
			t.Fatal(err)
		}
		got = append(got, id)
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	if len(got) != 2 || got[0] != "b" || got[1] != "a" {
		t.Fatalf("page after (1000, c) = %v, want [b a]", got)
	}
}

func TestValidateMetaMediaURL(t *testing.T) {
	cases := []struct {
		name    string
		url     string
		allowed bool
	}{
		{name: "Meta CDN", url: "https://cdn.fbsbx.com/image.jpg?sig=abc", allowed: true},
		{name: "Facebook media", url: "https://lookaside.facebook.com/picture", allowed: true},
		{name: "HTTP rejected", url: "http://cdn.fbsbx.com/image.jpg", allowed: false},
		{name: "suffix spoof rejected", url: "https://fbsbx.com.attacker.example/image.jpg", allowed: false},
		{name: "local host rejected", url: "https://127.0.0.1/admin", allowed: false},
		{name: "credential URL rejected", url: "https://user:pass@cdn.fbsbx.com/image.jpg", allowed: false},
	}
	for _, test := range cases {
		t.Run(test.name, func(t *testing.T) {
			_, err := validateMetaMediaURL(test.url)
			if (err == nil) != test.allowed {
				t.Fatalf("validateMetaMediaURL(%q) error = %v, allowed = %t", test.url, err, test.allowed)
			}
		})
	}
}

func TestWriteMediaLengthDelimitsBinaryBody(t *testing.T) {
	payload := bytes.Repeat([]byte{0, 1, 2, 255}, 16*1024)
	response := httptest.NewRecorder()
	writeMedia(response, payload, "application/octet-stream")
	if got := response.Header().Get("Content-Length"); got != "65536" {
		t.Fatalf("Content-Length = %q, want 65536", got)
	}
	if !bytes.Equal(response.Body.Bytes(), payload) {
		t.Fatal("media response body changed binary data")
	}
}

func TestPersistTableResolvesOneToOneContactTitleAndPreservesNonEmptyFields(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	for _, stmt := range []string{
		`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`,
		`INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '7')`,
		`CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL, snippet TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, unread INTEGER NOT NULL DEFAULT 0, folder TEXT NOT NULL DEFAULT 'inbox', last_read_at INTEGER NOT NULL DEFAULT 0, is_group INTEGER NOT NULL DEFAULT 0, is_e2ee INTEGER NOT NULL DEFAULT 0, unread_message_count INTEGER, unread_snapshot_at INTEGER NOT NULL DEFAULT 0, custom_emoji TEXT NOT NULL DEFAULT '', custom_emoji_image_url TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE thread_mutes (thread_id TEXT PRIMARY KEY, muted INTEGER NOT NULL)`,
		`CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE thread_participants (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '', PRIMARY KEY(thread_id, contact_id))`,
		`CREATE TABLE thread_message_ranges (thread_id TEXT PRIMARY KEY, has_more_before INTEGER NOT NULL, updated_at INTEGER NOT NULL)`,
		`CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL)`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}

	batch := &table.LSTable{
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{{
			ThreadKey:               1001,
			ThreadName:              "",
			Snippet:                 "Hello",
			LastActivityTimestampMs: 5000,
			FolderName:              "inbox",
		}},
		LSDeleteThenInsertContact: []*table.LSDeleteThenInsertContact{{
			Id:   1001,
			Name: "Alice Nguyen",
		}},
	}
	if err := persistTable(context.Background(), db, batch); err != nil {
		t.Fatalf("persist initial batch: %v", err)
	}
	var title, snippet string
	var updatedAt int64
	if err := db.QueryRow(`SELECT title, snippet, updated_at FROM threads WHERE id='1001'`).Scan(&title, &snippet, &updatedAt); err != nil {
		t.Fatal(err)
	}
	if title != "Alice Nguyen" || snippet != "Hello" || updatedAt != 5000 {
		t.Fatalf("got (%q, %q, %d), want (Alice Nguyen, Hello, 5000)", title, snippet, updatedAt)
	}

	// Empty update must preserve resolved title, snippet, and newer timestamp.
	emptyUpdate := &table.LSTable{
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{{
			ThreadKey:               1001,
			ThreadName:              "",
			Snippet:                 "",
			LastActivityTimestampMs: 4000,
			FolderName:              "inbox",
		}},
	}
	if err := persistTable(context.Background(), db, emptyUpdate); err != nil {
		t.Fatalf("persist empty update: %v", err)
	}
	if err := db.QueryRow(`SELECT title, snippet, updated_at FROM threads WHERE id='1001'`).Scan(&title, &snippet, &updatedAt); err != nil {
		t.Fatal(err)
	}
	if title != "Alice Nguyen" || snippet != "Hello" || updatedAt != 5000 {
		t.Fatalf("after empty update got (%q, %q, %d), want (Alice Nguyen, Hello, 5000)", title, snippet, updatedAt)
	}
}

func TestPersistDeleteThenInsertMessageMarksUnsent(t *testing.T) {
	db := newHeadGapTestDB(t)
	if _, err := db.Exec(`
		INSERT INTO threads (id, title, updated_at, is_group, is_e2ee) VALUES ('42', 'Group', 1000, 1, 0);
		INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, unsent) VALUES
			('m1', '42', '200', 'secret text', 1000, 0, 0),
			('m2', '42', '200', 'keep me', 900, 0, 0);
	`); err != nil {
		t.Fatal(err)
	}
	batch := &table.LSTable{
		LSDeleteThenInsertMessage: []*table.LSDeleteThenInsertMessage{
			{ThreadKey: 0, MessageId: "m1", IsUnsent: true, Text: "should clear"},
			{ThreadKey: 42, MessageId: "m3", SenderId: 200, Text: "normal msg", TimestampMs: 1100},
		},
	}
	if err := persistTable(context.Background(), db, batch); err != nil {
		t.Fatalf("persistTable: %v", err)
	}
	var unsent int
	var body string
	if err := db.QueryRow(`SELECT unsent, body FROM messages WHERE id='m1'`).Scan(&unsent, &body); err != nil {
		t.Fatal(err)
	}
	if unsent != 1 || body != "" {
		t.Fatalf("m1: got (unsent=%d, body=%q), want (1, \"\")", unsent, body)
	}
	var zeroEventCount int
	if err := db.QueryRow(`SELECT COUNT(*) FROM sync_events WHERE thread_id='0'`).Scan(&zeroEventCount); err != nil {
		t.Fatal(err)
	}
	if zeroEventCount != 0 {
		t.Fatalf("expected no sync_event for thread_id='0', got %d", zeroEventCount)
	}
	var m3Body string
	if err := db.QueryRow(`SELECT body FROM messages WHERE id='m3'`).Scan(&m3Body); err != nil || m3Body != "normal msg" {
		t.Fatalf("m3: got body=%q err=%v, want %q", m3Body, err, "normal msg")
	}
}

func TestPersistAdminMessageFlagAndMessagesRoute(t *testing.T) {
	db := newHeadGapTestDB(t)
	if _, err := db.Exec(`
		INSERT INTO threads (id, title, updated_at, is_group, is_e2ee) VALUES ('42', 'Group 42', 1200, 1, 0);
		INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, is_admin) VALUES
			('m_old', '42', '100', 'Bạn đã đặt biệt danh cho A là B.', 900, 1, 0);
	`); err != nil {
		t.Fatal(err)
	}
	batch := &table.LSTable{
		LSInsertMessage: []*table.LSInsertMessage{
			{ThreadKey: 0, MessageId: ""},
		},
		LSUpsertMessage: []*table.LSUpsertMessage{
			{ThreadKey: 42, MessageId: "m_admin_upsert", SenderId: 100, Text: "Renamed group", TimestampMs: 1100, IsAdminMessage: true},
		},
		LSDeleteThenInsertMessage: []*table.LSDeleteThenInsertMessage{
			{ThreadKey: 42, MessageId: "m_admin_dti", SenderId: 100, Text: "Set nickname", TimestampMs: 1200, IsAdminMessage: true},
		},
	}
	// Resync existing message with IsAdminMessage: true -> upgrades is_admin 0 -> 1.
	if err := persistTable(context.Background(), db, &table.LSTable{
		LSInsertMessage: []*table.LSInsertMessage{
			{ThreadKey: 42, MessageId: "m_admin_ins", SenderId: 100, Text: "Changed theme", TimestampMs: 1000, IsAdminMessage: true},
			{ThreadKey: 42, MessageId: "m_normal", SenderId: 100, Text: "Hello", TimestampMs: 1050, IsAdminMessage: false},
		},
	}); err != nil {
		t.Fatalf("persist insert: %v", err)
	}
	if err := persistTable(context.Background(), db, batch); err != nil {
		t.Fatalf("persist upsert/dti: %v", err)
	}

	// Verify resyncing an existing message with IsAdminMessage=true upgrades it.
	if err := persistTable(context.Background(), db, &table.LSTable{
		LSInsertMessage: []*table.LSInsertMessage{
			{ThreadKey: 42, MessageId: "m_old", SenderId: 100, Text: "Bạn đã đặt biệt danh cho A là B.", TimestampMs: 900, IsAdminMessage: true},
		},
	}); err != nil {
		t.Fatalf("persist upgrade: %v", err)
	}

	state := &messengerRuntime{db: db, status: "connected"}
	mux := http.NewServeMux()
	registerThreadMessagesRoute(mux, state)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/v1/threads/42/messages", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d: %s", rec.Code, rec.Body.String())
	}
	var payload struct {
		Messages []map[string]any `json:"messages"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &payload); err != nil {
		t.Fatal(err)
	}
	byID := make(map[string]map[string]any, len(payload.Messages))
	for _, msg := range payload.Messages {
		byID[msg["id"].(string)] = msg
	}
	for _, id := range []string{"m_admin_ins", "m_admin_upsert", "m_admin_dti", "m_old"} {
		msg := byID[id]
		if msg == nil {
			t.Fatalf("missing message %s", id)
		}
		if msg["isAdmin"] != true {
			t.Errorf("%s isAdmin = %v, want true", id, msg["isAdmin"])
		}
		if _, hasForward := msg["canForward"]; hasForward {
			t.Errorf("%s must not be forwardable", id)
		}
	}
	if _, hasAdmin := byID["m_normal"]["isAdmin"]; hasAdmin {
		t.Errorf("m_normal must not set isAdmin")
	}
	if byID["m_normal"]["canForward"] != true {
		t.Errorf("m_normal canForward = %v, want true", byID["m_normal"]["canForward"])
	}
}
