//go:build sqlite_fts5

package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"messenger-native/backend/internal/providers/messenger/storage/accounts"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/whatsmeow/types"
	waEvents "go.mau.fi/whatsmeow/types/events"
	_ "modernc.org/sqlite"
)

func openTestMessengerDB(t *testing.T) *sql.DB {
	t.Helper()
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	db.SetMaxOpenConns(1)
	t.Cleanup(func() { _ = db.Close() })
	if err := schema.EnsureBaseSchema(db); err != nil {
		t.Fatal(err)
	}
	if err := schema.MigrateDatabaseSchema(context.Background(), db); err != nil {
		t.Fatal(err)
	}
	return db
}

func TestPersistSyncTableStoresLightspeedDeliveryReceiptsAndIgnoresSelf(t *testing.T) {
	db := openTestMessengerDB(t)
	ctx := context.Background()
	const selfID int64 = 100
	if _, err := db.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '100')`); err != nil {
		t.Fatal(err)
	}

	batch := &table.LSTable{
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{{
			ThreadKey:               2001,
			ThreadName:              "Chat",
			LastActivityTimestampMs: 5000,
			ThreadType:              table.ONE_TO_ONE,
		}},
		LSUpdateDeliveryReceipt: []*table.LSUpdateDeliveryReceipt{
			{ThreadKey: 2001, ContactId: selfID, DeliveredWatermarkTimestampMs: 9000},
			{ThreadKey: 2001, ContactId: 202, DeliveredWatermarkTimestampMs: 4200},
			{ThreadKey: 2001, ContactId: 202, DeliveredWatermarkTimestampMs: 3900}, // older must not regress
		},
		LSAddParticipantIdToGroupThread: []*table.LSAddParticipantIdToGroupThread{
			{ThreadKey: 2001, ContactId: 203, DeliveredWatermarkTimestampMs: 4500},
			{ThreadKey: 2001, ContactId: selfID, DeliveredWatermarkTimestampMs: 9999},
		},
	}

	if err := persistTable(ctx, db, batch); err != nil {
		t.Fatalf("persistTable: %v", err)
	}

	var count int
	if err := db.QueryRowContext(ctx, `SELECT COUNT(*) FROM thread_delivery_receipts WHERE thread_id='2001' AND contact_id='100'`).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 0 {
		t.Fatalf("self delivery receipt should be ignored, got count=%d", count)
	}

	var wm202, wm203 int64
	if err := db.QueryRowContext(ctx, `SELECT delivered_at FROM thread_delivery_receipts WHERE thread_id='2001' AND contact_id='202'`).Scan(&wm202); err != nil {
		t.Fatal(err)
	}
	if wm202 != 4200 {
		t.Fatalf("contact 202 delivered_at = %d, want 4200", wm202)
	}
	if err := db.QueryRowContext(ctx, `SELECT delivered_at FROM thread_delivery_receipts WHERE thread_id='2001' AND contact_id='203'`).Scan(&wm203); err != nil {
		t.Fatal(err)
	}
	if wm203 != 4500 {
		t.Fatalf("contact 203 delivered_at = %d, want 4500", wm203)
	}
}

func TestHandleRealtimeE2EEDeliveryReceiptUpdatesMessageWithoutTouchingReadReceipts(t *testing.T) {
	db := openTestMessengerDB(t)
	ctx := context.Background()
	if _, err := db.ExecContext(ctx, `INSERT INTO threads (id, title, is_e2ee) VALUES ('9001', 'E2EE', 1)`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, `INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('wa_1', '9001', '100', 'hi', 1000, 1, 2), ('wa_2', '9001', '100', 'later', 2000, 1, 2), ('wa_in', '9001', '202', 'reply', 2500, 0, 0)`); err != nil {
		t.Fatal(err)
	}

	state := &messengerRuntime{db: db}
	// Self delivery receipt must be ignored.
	handleRealtimeE2EEReceipt(state, 100, &waEvents.Receipt{
		MessageSource: types.MessageSource{
			Chat:   types.NewJID("9001", types.MessengerServer),
			Sender: types.NewJID("100", types.MessengerServer),
		},
		Type:       types.ReceiptTypeDelivered,
		Timestamp:  time.UnixMilli(3000),
		MessageIDs: []types.MessageID{"wa_2"},
	})
	// Peer delivery receipt for wa_1 only.
	handleRealtimeE2EEReceipt(state, 100, &waEvents.Receipt{
		MessageSource: types.MessageSource{
			Chat:   types.NewJID("9001", types.MessengerServer),
			Sender: types.NewJID("202", types.MessengerServer),
		},
		Type:       types.ReceiptTypeDelivered,
		Timestamp:  time.UnixMilli(3100),
		MessageIDs: []types.MessageID{"wa_1", "wa_in"},
	})

	var d1, d2, din int64
	_ = db.QueryRowContext(ctx, `SELECT delivered_at FROM messages WHERE id='wa_1'`).Scan(&d1)
	_ = db.QueryRowContext(ctx, `SELECT delivered_at FROM messages WHERE id='wa_2'`).Scan(&d2)
	_ = db.QueryRowContext(ctx, `SELECT delivered_at FROM messages WHERE id='wa_in'`).Scan(&din)
	if d1 != 3100 || d2 != 0 || din != 0 {
		t.Fatalf("unexpected delivered_at values: wa_1=%d wa_2=%d wa_in=%d", d1, d2, din)
	}

	var readCount int
	_ = db.QueryRowContext(ctx, `SELECT COUNT(*) FROM thread_read_receipts WHERE thread_id='9001'`).Scan(&readCount)
	if readCount != 0 {
		t.Fatalf("delivery receipt should not create read receipts, got %d", readCount)
	}
}

func TestThreadMessagesRouteSeparatesSentAndDelivered(t *testing.T) {
	db := openTestMessengerDB(t)
	ctx := context.Background()
	if _, err := db.ExecContext(ctx, `INSERT INTO threads (id, title) VALUES ('3001', 'Test Thread')`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, `INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status, delivered_at) VALUES
		('m_sending', '3001', '100', 'sending', 4000, 1, 1, 0),
		('m_sent_only', '3001', '100', 'sent', 3000, 1, 2, 0),
		('m_e2ee_delivered', '3001', '100', 'e2ee', 2500, 1, 2, 2600),
		('m_ls_delivered', '3001', '100', 'ls', 1000, 1, 2, 0),
		('m_send_status3_no_receipt', '3001', '100', 'no_receipt', 3500, 1, 3, 0)`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, `INSERT INTO thread_delivery_receipts (thread_id, contact_id, delivered_at) VALUES ('3001', '202', 2000)`); err != nil {
		t.Fatal(err)
	}

	state := &messengerRuntime{db: db, userID: 100, status: "connected"}
	mux := http.NewServeMux()
	registerThreadMessagesRoute(mux, state)

	req := httptest.NewRequest(http.MethodGet, "/v1/threads/3001/messages", nil)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200 (%s)", rec.Code, rec.Body.String())
	}

	var payload struct {
		Messages []struct {
			ID             string `json:"id"`
			DeliveryStatus string `json:"deliveryStatus"`
		} `json:"messages"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &payload); err != nil {
		t.Fatalf("decode response: %v", err)
	}

	statuses := make(map[string]string, len(payload.Messages))
	for _, msg := range payload.Messages {
		statuses[msg.ID] = msg.DeliveryStatus
	}

	want := map[string]string{
		"m_sending":                 "sending",
		"m_sent_only":               "sent",
		"m_send_status3_no_receipt": "sent",
		"m_e2ee_delivered":          "delivered",
		"m_ls_delivered":            "delivered",
	}
	for id, expected := range want {
		if statuses[id] != expected {
			t.Fatalf("message %s deliveryStatus = %q, want %q", id, statuses[id], expected)
		}
	}
}

func TestAccountsPrepareClearsDeliveryReceiptsOnAccountSwitch(t *testing.T) {
	db := openTestMessengerDB(t)
	ctx := context.Background()
	if _, err := db.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS conversation_themes (fbid TEXT PRIMARY KEY); CREATE TABLE IF NOT EXISTS thread_themes (thread_id TEXT PRIMARY KEY)`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '100')`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, `INSERT INTO thread_delivery_receipts (thread_id, contact_id, delivered_at) VALUES ('2001', '202', 5000)`); err != nil {
		t.Fatal(err)
	}

	if err := accounts.Prepare(ctx, db, "999"); err != nil {
		t.Fatalf("accounts.Prepare: %v", err)
	}
	var count int
	if err := db.QueryRowContext(ctx, `SELECT COUNT(*) FROM thread_delivery_receipts`).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 0 {
		t.Fatalf("expected thread_delivery_receipts cleared on account switch, got %d", count)
	}
}

func TestOutgoingMessageClearsUnreadAndAdvancesLastReadAt(t *testing.T) {
	db := openTestMessengerDB(t)
	ctx := context.Background()
	if _, err := db.ExecContext(ctx, `INSERT INTO threads (id, title, snippet, updated_at, unread, last_read_at) VALUES ('5001', 'Peer', 'hey', 1000, 1, 500)`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, `INSERT INTO outbox (request_id, thread_id, body, state, created_at) VALUES ('req1', '5001', 'reply', 'queued', 2000)`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, `ALTER TABLE outbox ADD COLUMN message_id TEXT NOT NULL DEFAULT ''`); err != nil {
		t.Fatal(err)
	}

	s := textSend{request: "req1", body: "reply", thread: 5001, self: 100}
	if err := s.save(ctx, db, sendAck{state: "sent", id: "m_out", timestamp: 2000}); err != nil {
		t.Fatalf("textSend.save: %v", err)
	}

	var unread int
	var lastReadAt int64
	if err := db.QueryRowContext(ctx, `SELECT unread, last_read_at FROM threads WHERE id='5001'`).Scan(&unread, &lastReadAt); err != nil {
		t.Fatal(err)
	}
	if unread != 0 || lastReadAt != 2000 {
		t.Fatalf("after outgoing send: unread=%d last_read_at=%d, want 0 and 2000", unread, lastReadAt)
	}
}

func TestE2EEReadReceiptWithSecondPrecisionMatchesNewestMillisecondMessage(t *testing.T) {
	db := openTestMessengerDB(t)
	ctx := context.Background()
	if _, err := db.ExecContext(ctx, `INSERT INTO threads (id, title, is_e2ee) VALUES ('9002', 'E2EE', 1)`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, `INSERT INTO contacts (id, name) VALUES ('202', 'Peer')`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, `INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status, delivered_at) VALUES
		('wa_old', '9002', '100', 'older', 2000, 1, 2, 2100),
		('wa_new', '9002', '100', 'newest', 3456, 1, 2, 3500)`); err != nil {
		t.Fatal(err)
	}

	state := &messengerRuntime{db: db, userID: 100, status: "connected"}
	// WhatsApp receipt timestamp is truncated to whole seconds (3000 ms < 3456 ms).
	handleRealtimeE2EEReceipt(state, 100, &waEvents.Receipt{
		MessageSource: types.MessageSource{
			Chat:   types.NewJID("9002", types.MessengerServer),
			Sender: types.NewJID("202", types.MessengerServer),
		},
		Type:       types.ReceiptTypeRead,
		Timestamp:  time.UnixMilli(3000),
		MessageIDs: []types.MessageID{"wa_new"},
	})

	var readAt int64
	if err := db.QueryRowContext(ctx, `SELECT read_at FROM thread_read_receipts WHERE thread_id='9002' AND contact_id='202'`).Scan(&readAt); err != nil {
		t.Fatal(err)
	}
	if readAt != 3456 {
		t.Fatalf("read_at = %d, want 3456", readAt)
	}

	mux := http.NewServeMux()
	registerThreadMessagesRoute(mux, state)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/v1/threads/9002/messages", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d (%s)", rec.Code, rec.Body.String())
	}
	var payload struct {
		Messages []struct {
			ID           string           `json:"id"`
			ReadReceipts []map[string]any `json:"readReceipts"`
		} `json:"messages"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &payload); err != nil {
		t.Fatal(err)
	}
	if len(payload.Messages) != 2 || payload.Messages[0].ID != "wa_new" || len(payload.Messages[0].ReadReceipts) != 1 || len(payload.Messages[1].ReadReceipts) != 0 {
		t.Fatalf("expected read receipt on wa_new only, got %+v", payload.Messages)
	}
}

func TestLightspeedReadReceiptFallbackAndImplicitReadReceipts(t *testing.T) {
	db := openTestMessengerDB(t)
	ctx := context.Background()
	if _, err := db.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '100')`); err != nil {
		t.Fatal(err)
	}
	batch := &table.LSTable{
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{{
			ThreadKey:               6001,
			ThreadName:              "Peer",
			LastActivityTimestampMs: 5000,
			ThreadType:              table.ONE_TO_ONE,
		}},
		LSInsertMessage: []*table.LSInsertMessage{
			{MessageId: "m_out", ThreadKey: 6001, SenderId: 100, Text: "hi", TimestampMs: 1000, SendStatus: 2},
			{MessageId: "m_in", ThreadKey: 6001, SenderId: 202, Text: "reply", TimestampMs: 2000, SendStatus: 0},
			{MessageId: "m_out2", ThreadKey: 6001, SenderId: 100, Text: "react target", TimestampMs: 3000, SendStatus: 2},
		},
		LSUpsertReaction: []*table.LSUpsertReaction{
			{MessageId: "m_out2", ActorId: 202, Reaction: "😆"},
		},
		LSUpdateReadReceipt: []*table.LSUpdateReadReceipt{
			{ThreadKey: 6001, ContactId: 202, ReadWatermarkTimestampMs: 0, ReadActionTimestampMs: 2500},
		},
	}
	if err := persistTable(ctx, db, batch); err != nil {
		t.Fatalf("persistTable: %v", err)
	}
	var readAt int64
	if err := db.QueryRowContext(ctx, `SELECT read_at FROM thread_read_receipts WHERE thread_id='6001' AND contact_id='202'`).Scan(&readAt); err != nil {
		t.Fatal(err)
	}
	// Reaction on m_out2 (ts=3000) advances read_at past 2500 to 3000.
	if readAt != 3000 {
		t.Fatalf("read_at = %d, want 3000", readAt)
	}
}

func TestApplyRealtimeE2EEReactionAdvancesReadReceipt(t *testing.T) {
	db := openTestMessengerDB(t)
	ctx := context.Background()
	if _, err := db.ExecContext(ctx, `INSERT INTO threads (id, title, is_e2ee) VALUES ('9003', 'E2EE', 1)`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, `INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status, delivered_at) VALUES
		('wa_r1', '9003', '100', 'hi', 2000, 1, 2, 2100),
		('wa_r2', '9003', '100', 'funny', 4000, 1, 2, 4100)`); err != nil {
		t.Fatal(err)
	}
	state := &messengerRuntime{db: db, userID: 100, status: "connected"}
	// Self reaction must not advance peer read receipt.
	applyRealtimeE2EEReaction(state, 100, "9003", "wa_r2", "100", "👍")
	var count int
	_ = db.QueryRowContext(ctx, `SELECT COUNT(*) FROM thread_read_receipts WHERE thread_id='9003'`).Scan(&count)
	if count != 0 {
		t.Fatalf("self reaction should not create read receipt, got %d", count)
	}
	// Peer reaction on wa_r2 advances read_at to 4000.
	applyRealtimeE2EEReaction(state, 100, "9003", "wa_r2", "202", "😆")
	var readAt int64
	if err := db.QueryRowContext(ctx, `SELECT read_at FROM thread_read_receipts WHERE thread_id='9003' AND contact_id='202'`).Scan(&readAt); err != nil {
		t.Fatal(err)
	}
	if readAt != 4000 {
		t.Fatalf("read_at = %d, want 4000", readAt)
	}
}
