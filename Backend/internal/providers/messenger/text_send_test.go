package messenger

import (
	"context"
	"database/sql"
	"go.mau.fi/whatsmeow"
	"messenger-native/backend/internal/providers/messenger/mapping"
	"testing"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/whatsmeow/types"
)

func TestTextLightspeedConfirmation(t *testing.T) {
	mid := (&methods.MetaMessageID{ChatType: 'c', Time: time.Now(), TxnID: 42}).String()
	response := &table.LSTable{LSReplaceOptimsiticMessage: []*table.LSReplaceOptimsiticMessage{{OfflineThreadingId: "42", MessageId: mid}}, LSMarkOptimisticMessageFailed: []*table.LSMarkOptimisticMessageFailed{{OTID: "43"}}, LSHandleFailedTask: []*table.LSHandleFailedTask{{OTID: "44"}}}
	for id, want := range map[int64]string{42: "sent", 43: "failed", 44: "uncertain", 45: "uncertain"} {
		ack := lightspeedAck(response, id)
		if ack.state != want || (id == 42 && ack.id != mid) {
			t.Fatal(id, ack)
		}
	}
	response.LSReplaceOptimsiticMessage[0].MessageId = "invalid"
	if lightspeedAck(response, 42).state != "uncertain" || lightspeedAck(nil, 42).state != "uncertain" {
		t.Fatal("invalid confirmation")
	}
}
func TestEncryptedTextSelfGroupAndQuote(t *testing.T) {
	s := textSend{thread: 12, self: 12, body: "Tiếng Việt 🧪", replyID: "123", replySender: 45}
	for group, server := range map[bool]string{false: types.MessengerServer, true: types.GroupServer} {
		jid, app, md := s.encryptedPayload(group)
		if jid.User != "12" || jid.Server != server || app.GetPayload().GetContent().GetMessageText().GetText() != s.body || md.GetQuotedMessage().GetStanzaID() != "123" || md.GetQuotedMessage().GetParticipant() != "45@msgr" {
			t.Fatal(jid, app, md)
		}
	}
	if s.sendEncrypted(t.Context(), nil, false).state != "failed" {
		t.Fatal("disconnected send")
	}
}
func TestTextAckPersistenceAndEcho(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	_, err = db.Exec(`CREATE TABLE messages(id TEXT PRIMARY KEY,thread_id TEXT,sender_id TEXT,body TEXT,timestamp INTEGER,outgoing INTEGER,send_status INTEGER,reply_to_id TEXT,reply_to_sender_id TEXT,reply_to_snippet TEXT);
 CREATE TABLE threads(id TEXT PRIMARY KEY,snippet TEXT,updated_at INTEGER,unread INTEGER NOT NULL DEFAULT 0,last_read_at INTEGER NOT NULL DEFAULT 0);
 INSERT INTO threads VALUES ('2','',0,0,0);
 CREATE TABLE outbox(request_id TEXT PRIMARY KEY,state TEXT,message_id TEXT);
 INSERT INTO outbox VALUES('r','sending','');
 CREATE TABLE sync_events(thread_id TEXT);`)
	if err != nil {
		t.Fatal(err)
	}
	s := textSend{request: "r", thread: 2, self: 1, body: "body"}
	for range 2 {
		if err = s.save(t.Context(), db, sendAck{"sent", "123", 42}); err != nil {
			t.Fatal(err)
		}
	}
	var n int
	if err = db.QueryRow(`SELECT count(*) FROM messages m JOIN outbox o ON o.message_id=m.id WHERE o.state='sent' AND m.send_status=2 AND m.outgoing=1`).Scan(&n); err != nil || n != 1 {
		t.Fatal(n, err)
	}
}

func TestTextAckUpdatesSnippetWhenE2EETimestampIsSecondTruncated(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	_, err = db.Exec(`CREATE TABLE messages(id TEXT PRIMARY KEY,thread_id TEXT,sender_id TEXT,body TEXT,timestamp INTEGER,outgoing INTEGER,send_status INTEGER,reply_to_id TEXT,reply_to_sender_id TEXT,reply_to_snippet TEXT);
 CREATE TABLE threads(id TEXT PRIMARY KEY,snippet TEXT,updated_at INTEGER,unread INTEGER NOT NULL DEFAULT 0,last_read_at INTEGER NOT NULL DEFAULT 0);
 INSERT INTO threads VALUES ('2','Thấy chưa c',1798303405789,0,1798303405789);
 CREATE TABLE outbox(request_id TEXT PRIMARY KEY,state TEXT,message_id TEXT);
 INSERT INTO outbox VALUES('r2','sending','');
 CREATE TABLE sync_events(thread_id TEXT);`)
	if err != nil {
		t.Fatal(err)
	}
	s := textSend{request: "r2", thread: 2, self: 1, body: "Hẹn cả c nữa"}
	if err = s.save(t.Context(), db, sendAck{"sent", "m2", 1798303405000}); err != nil {
		t.Fatal(err)
	}
	var snippet string
	var updatedAt int64
	if err = db.QueryRow(`SELECT snippet, updated_at FROM threads WHERE id='2'`).Scan(&snippet, &updatedAt); err != nil {
		t.Fatal(err)
	}
	if snippet != "Hẹn cả c nữa" {
		t.Fatalf("snippet=%q want %q", snippet, "Hẹn cả c nữa")
	}
	if updatedAt != 1798303405789 {
		t.Fatalf("updated_at=%d want 1798303405789", updatedAt)
	}
}
func TestRepairAvatarFallbackAndHybrid(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	_, err = db.Exec(`CREATE TABLE backend_meta(key TEXT,value TEXT);
 INSERT INTO backend_meta VALUES ('messenger_user_id','self');
 CREATE TABLE contacts(id TEXT PRIMARY KEY,avatar_url TEXT);
 INSERT INTO contacts VALUES('self','https://self'),('peer','https://peer'),('bad','/messaging/lightspeed/media_fallback/?x');
 CREATE TABLE threads(id TEXT PRIMARY KEY,is_group INTEGER,avatar_url TEXT);
 INSERT INTO threads VALUES('self',0,'/messaging/lightspeed/media_fallback/?x'),('wa',0,'/messaging/lightspeed/media_fallback/?x'),('g',1,'/messaging/lightspeed/media_fallback/?x'),('g2',1,'https://group'),('dm',0,'/messaging/lightspeed/media_fallback/?x');
 CREATE TABLE thread_participants(thread_id TEXT,contact_id TEXT);
 INSERT INTO thread_participants VALUES('g','peer'),('dm','self'),('dm','peer');
 CREATE TABLE hybrid_thread_mappings(fb_thread_key TEXT,wa_thread_jid TEXT,updated_at INTEGER);
 INSERT INTO hybrid_thread_mappings VALUES('peer','wa',1);`)
	if err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if err = mapping.RepairAvatarURLs(t.Context(), db); err != nil {
			t.Fatal(err)
		}
	}
	for id, want := range map[string]string{"self": "https://self", "wa": "https://peer", "g": "", "g2": "https://group", "dm": "https://peer"} {
		var got string
		if err = db.QueryRow("SELECT avatar_url FROM threads WHERE id=?", id).Scan(&got); err != nil || got != want {
			t.Fatal(id, got, err)
		}
	}
	if mapping.AvatarURLForDisplay("/messaging/lightspeed/media_fallback/?x", "https://peer") != "https://peer" {
		t.Fatal("invalid fallback won")
	}
}

func TestEncryptedTextConfirmation(t *testing.T) {
	resp := whatsmeow.SendResponse{ID: "ack", Timestamp: time.Now()}
	for _, tc := range []struct {
		id   string
		err  error
		want string
	}{
		{"ack", nil, "sent"}, {"wrong", nil, "uncertain"}, {"ack", context.DeadlineExceeded, "uncertain"}, {"ack", whatsmeow.ErrServerReturnedError, "failed"},
	} {
		if got := encryptedAck(tc.id, resp, tc.err); got.state != tc.want {
			t.Fatal(tc, got)
		}
	}
}
