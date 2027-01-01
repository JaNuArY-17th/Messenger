package messenger

import (
	"bytes"
	"context"
	"database/sql"
	"messenger-native/backend/internal/infrastructure/database"
	msgstore "messenger-native/backend/internal/providers/messenger/storage/messages"
	"path/filepath"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/securehistory"
	"go.mau.fi/whatsmeow/proto/waAdv"
	"go.mau.fi/whatsmeow/proto/waArmadilloBackupCommon"
	"go.mau.fi/whatsmeow/proto/waArmadilloBackupMessage"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/proto/waMediaTransport"
	"go.mau.fi/whatsmeow/proto/waMsgApplication"
	"go.mau.fi/whatsmeow/store/sqlstore"
	waTypes "go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"google.golang.org/protobuf/proto"
	_ "modernc.org/sqlite"
)

func TestExpectedEncryptedHistoryMessageCountExcludesOnlyKnownMetadata(t *testing.T) {
	messages := []*securehistory.ArchiveMessage{
		nil,
		{ID: "visibility", Protobufs: &securehistory.ArchiveProtobufs{Tags: []string{"EB_VISIBILITY_METADATA"}}},
		{ID: "text"},
		{ID: "attachment", Protobufs: &securehistory.ArchiveProtobufs{Tags: []string{"ATTACHMENT"}}},
	}
	if got := expectedEncryptedHistoryMessageCount(messages); got != 2 {
		t.Fatalf("expected message count = %d, want 2", got)
	}
}

func TestEncryptedHistoryNextCursorRejectsMissingRange(t *testing.T) {
	if _, _, err := encryptedHistoryNextCursor(nil, 100); err == nil {
		t.Fatal("nil range was accepted")
	}
	if _, _, err := encryptedHistoryNextCursor(&securehistory.MessageRangeInfo{}, 100); err == nil {
		t.Fatal("range without hasMoreBefore was accepted")
	}
}

func TestEncryptedHistoryNextCursorRequiresBackwardProgress(t *testing.T) {
	more := true
	for _, next := range []int64{-1, 100, 101} {
		if _, _, err := encryptedHistoryNextCursor(&securehistory.MessageRangeInfo{Before: next, HasMoreBefore: &more}, 100); err == nil {
			t.Fatalf("cursor %d was accepted", next)
		}
	}
}

func TestEncryptedHistoryNextCursorReportsCompletion(t *testing.T) {
	more := true
	next, complete, err := encryptedHistoryNextCursor(&securehistory.MessageRangeInfo{Before: 50, HasMoreBefore: &more}, 100)
	if err != nil || next != 50 || complete {
		t.Fatalf("more page = (%d, %t, %v), want (50, false, nil)", next, complete, err)
	}

	more = false
	next, complete, err = encryptedHistoryNextCursor(&securehistory.MessageRangeInfo{Before: 0, HasMoreBefore: &more}, 50)
	if err != nil || next != 0 || !complete {
		t.Fatalf("last page = (%d, %t, %v), want (0, true, nil)", next, complete, err)
	}

	// Final/empty page may keep Before == current before when HasMoreBefore is false.
	next, complete, err = encryptedHistoryNextCursor(&securehistory.MessageRangeInfo{Before: 50, HasMoreBefore: &more}, 50)
	if err != nil || next != 50 || !complete {
		t.Fatalf("empty final page = (%d, %t, %v), want (50, true, nil)", next, complete, err)
	}
}

func TestPersistEncryptedHistoryPageRejectsAccountSwitch(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec(`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '200')`); err != nil {
		t.Fatal(err)
	}

	err = persistEncryptedHistoryPage(context.Background(), db, 100, "thread", nil, &securehistory.Device{}, "cursor", encryptedBackfillCursor{Before: 1}, nil)
	if err == nil {
		t.Fatal("backfill page from a previous account was persisted")
	}
	var cursorCount int
	if err := db.QueryRow(`SELECT COUNT(*) FROM backend_meta WHERE key='cursor'`).Scan(&cursorCount); err != nil {
		t.Fatal(err)
	}
	if cursorCount != 0 {
		t.Fatalf("stored cursor rows = %d, want 0", cursorCount)
	}
}

func TestWhatsmeowDeviceSaveWithSQLCipher(t *testing.T) {
	dbPath := filepath.Join(t.TempDir(), "test.sqlite")
	key := make([]byte, database.KeySize)
	for i := range key {
		key[i] = byte(i + 1)
	}
	db, err := sql.Open("sqlite3", database.EncryptedDSN(dbPath, key))
	if err != nil {
		t.Fatalf("open sqlcipher db: %v", err)
	}
	defer db.Close()
	waStore := sqlstore.NewWithDB(db, "sqlite3", nil)
	if err := waStore.Upgrade(context.Background()); err != nil {
		t.Fatalf("upgrade waStore: %v", err)
	}
	dev := waStore.NewDevice()
	dev.ID = &waTypes.JID{User: "12345", Device: 1, Server: waTypes.MessengerServer}
	dev.Account = &waAdv.ADVSignedDeviceIdentity{
		Details:             []byte{},
		AccountSignatureKey: make([]byte, 32),
		AccountSignature:    make([]byte, 64),
		DeviceSignature:     make([]byte, 64),
	}
	if err := dev.Save(context.Background()); err != nil {
		t.Fatalf("save whatsmeow device: %v", err)
	}
	loaded, err := waStore.GetDevice(context.Background(), *dev.ID)
	if err != nil || loaded == nil {
		t.Fatalf("reload whatsmeow device: loaded=%v err=%v", loaded, err)
	}
}

func wrapTestConsumerMessage(t testing.TB, consumer *waConsumerApplication.ConsumerApplication) []byte {
	t.Helper()
	sub := &waMsgApplication.MessageApplication_SubProtocolPayload_ConsumerMessage{}
	if err := sub.Set(consumer); err != nil {
		t.Fatal(err)
	}
	msgApp := &waMsgApplication.MessageApplication{
		Payload: &waMsgApplication.MessageApplication_Payload{
			Content: &waMsgApplication.MessageApplication_Payload_SubProtocol{
				SubProtocol: &waMsgApplication.MessageApplication_SubProtocolPayload{
					SubProtocol: sub,
				},
			},
		},
	}
	msgAppBytes, err := proto.Marshal(msgApp)
	if err != nil {
		t.Fatal(err)
	}
	return msgAppBytes
}

func makeTestBackupTextMessage(t testing.TB, msgID, senderID string, tsMS int64, text string) *securehistory.DecryptedMessage {
	t.Helper()
	consumer := &waConsumerApplication.ConsumerApplication{
		Payload: &waConsumerApplication.ConsumerApplication_Payload{
			Payload: &waConsumerApplication.ConsumerApplication_Payload_Content{
				Content: &waConsumerApplication.ConsumerApplication_Content{
					Content: &waConsumerApplication.ConsumerApplication_Content_MessageText{
						MessageText: &waCommon.MessageText{Text: proto.String(text)},
					},
				},
			},
		},
	}
	msgAppBytes := wrapTestConsumerMessage(t, consumer)
	return &securehistory.DecryptedMessage{
		ID: msgID,
		Message: &securehistory.DecryptedProtobuf{
			TimestampMS: tsMS,
			Message: &waArmadilloBackupMessage.BackupMessage{
				Metadata: &waArmadilloBackupCommon.Metadata{
					MessageID:   proto.String(msgID),
					SenderID:    proto.String(senderID),
					TimestampMS: proto.Int64(tsMS),
				},
				Payload: &waArmadilloBackupMessage.BackupMessage_EncryptedTransportMessage{
					EncryptedTransportMessage: msgAppBytes,
				},
			},
		},
	}
}

func makeTestBackupImageMessage(t *testing.T, msgID, senderID, objectID string, tsMS int64, directPath string, mediaKey []byte) *securehistory.DecryptedMessage {
	t.Helper()
	img := &waConsumerApplication.ConsumerApplication_ImageMessage{}
	if err := img.Set(&waMediaTransport.ImageTransport{
		Integral: &waMediaTransport.ImageTransport_Integral{
			Transport: &waMediaTransport.WAMediaTransport{
				Integral: &waMediaTransport.WAMediaTransport_Integral{
					DirectPath:    proto.String(directPath),
					MediaKey:      mediaKey,
					FileSHA256:    bytes.Repeat([]byte{0x11}, 32),
					FileEncSHA256: bytes.Repeat([]byte{0x22}, 32),
				},
				Ancillary: &waMediaTransport.WAMediaTransport_Ancillary{
					ObjectID: proto.String(objectID),
					Mimetype: proto.String("image/jpeg"),
				},
			},
		},
	}); err != nil {
		t.Fatal(err)
	}
	consumer := &waConsumerApplication.ConsumerApplication{
		Payload: &waConsumerApplication.ConsumerApplication_Payload{
			Payload: &waConsumerApplication.ConsumerApplication_Payload_Content{
				Content: &waConsumerApplication.ConsumerApplication_Content{
					Content: &waConsumerApplication.ConsumerApplication_Content_ImageMessage{
						ImageMessage: img,
					},
				},
			},
		},
	}
	msgAppBytes := wrapTestConsumerMessage(t, consumer)
	return &securehistory.DecryptedMessage{
		ID: msgID,
		Message: &securehistory.DecryptedProtobuf{
			TimestampMS: tsMS,
			Message: &waArmadilloBackupMessage.BackupMessage{
				Metadata: &waArmadilloBackupCommon.Metadata{
					MessageID:   proto.String(msgID),
					SenderID:    proto.String(senderID),
					TimestampMS: proto.Int64(tsMS),
				},
				Payload: &waArmadilloBackupMessage.BackupMessage_EncryptedTransportMessage{
					EncryptedTransportMessage: msgAppBytes,
				},
			},
		},
		Attachments: []securehistory.ArchiveAttachment{{
			ObjectID: objectID,
			URL:      directPath,
		}},
	}
}

func TestPersistEncryptedHistoryPageSkipsAdminEntriesAndStoresRelativeDirectPath(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	for _, stmt := range []string{
		`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`,
		`INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '200')`,
		`CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', snippet TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, unread INTEGER NOT NULL DEFAULT 0, folder TEXT NOT NULL DEFAULT 'inbox', last_read_at INTEGER NOT NULL DEFAULT 0, is_group INTEGER NOT NULL DEFAULT 0, is_e2ee INTEGER NOT NULL DEFAULT 1)`,
		`INSERT INTO threads (id, is_e2ee) VALUES ('9001', 1)`,
		`CREATE TABLE messages (id TEXT PRIMARY KEY, unsent INTEGER NOT NULL DEFAULT 0, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0, reply_to_id TEXT NOT NULL DEFAULT '', reply_to_sender_id TEXT NOT NULL DEFAULT '', reply_to_snippet TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE reactions (message_id TEXT NOT NULL, actor_id TEXT NOT NULL, emoji TEXT NOT NULL, count INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(message_id, actor_id))`,
		`CREATE TABLE thread_message_ranges (thread_id TEXT PRIMARY KEY, has_more_before INTEGER NOT NULL, updated_at INTEGER NOT NULL)`,
		`CREATE TABLE thread_cutovers (e2ee_thread_id TEXT PRIMARY KEY, open_thread_id TEXT NOT NULL, show_open_history INTEGER NOT NULL DEFAULT 1, timestamp_ms INTEGER NOT NULL DEFAULT 0)`,
		`CREATE TABLE thread_participants (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '', PRIMARY KEY(thread_id, contact_id))`,
		`CREATE TABLE message_attachments (attachment_id TEXT PRIMARY KEY, message_id TEXT NOT NULL, filename TEXT NOT NULL DEFAULT '', mime_type TEXT NOT NULL DEFAULT '', attachment_kind TEXT NOT NULL DEFAULT '', playable_url TEXT NOT NULL DEFAULT '', preview_url TEXT NOT NULL DEFAULT '', preview_width INTEGER NOT NULL DEFAULT 0, preview_height INTEGER NOT NULL DEFAULT 0, file_size INTEGER NOT NULL DEFAULT 0, duration_ms INTEGER NOT NULL DEFAULT 0, media_key BLOB, file_sha256 BLOB, file_enc_sha256 BLOB, direct_path TEXT NOT NULL DEFAULT '', media_type TEXT NOT NULL DEFAULT '', object_id TEXT NOT NULL DEFAULT '', server_media_type TEXT NOT NULL DEFAULT '', url_expires_at INTEGER NOT NULL DEFAULT 0, is_encrypted INTEGER NOT NULL DEFAULT 0, local_data BLOB)`,
		`CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL)`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}

	adminEntry := &securehistory.DecryptedMessage{
		ID: "admin_1",
		Message: &securehistory.DecryptedProtobuf{
			TimestampMS: 1000,
			Message: &waArmadilloBackupMessage.BackupMessage{
				Metadata: &waArmadilloBackupCommon.Metadata{
					MessageID:   proto.String("admin_1"),
					SenderID:    proto.String("300"),
					TimestampMS: proto.Int64(1000),
				},
				Payload: &waArmadilloBackupMessage.BackupMessage_MiTransportAdminMessage{
					MiTransportAdminMessage: &waArmadilloBackupCommon.Subprotocol{},
				},
			},
		},
	}
	textEntry := makeTestBackupTextMessage(t, "m_text", "300", 2000, "Xin chao E2EE")
	// Archive replies carry their quote in the application metadata.
	var replyApp waMsgApplication.MessageApplication
	if err := proto.Unmarshal(textEntry.Message.Message.GetEncryptedTransportMessage(), &replyApp); err != nil {
		t.Fatal(err)
	}
	quoted := &waMsgApplication.MessageApplication{}
	if err := proto.Unmarshal(makeTestBackupTextMessage(t, "original", "300", 1000, "Original text").Message.Message.GetEncryptedTransportMessage(), quoted); err != nil {
		t.Fatal(err)
	}
	replyApp.Metadata = &waMsgApplication.MessageApplication_Metadata{
		QuotedMessage: &waMsgApplication.MessageApplication_Metadata_QuotedMessage{
			StanzaID: proto.String("original"), Participant: proto.String("300@msgr"), Payload: quoted.Payload,
		},
	}
	replyBytes, err := proto.Marshal(&replyApp)
	if err != nil {
		t.Fatal(err)
	}
	textEntry.Message.Message.GetPayload().(*waArmadilloBackupMessage.BackupMessage_EncryptedTransportMessage).EncryptedTransportMessage = replyBytes
	mediaEntry := makeTestBackupImageMessage(t, "m_img", "300", "obj_123", 3000, "/v/t62.7118-24/photo.enc?oh=1", bytes.Repeat([]byte{0x42}, 32))

	err = persistEncryptedHistoryPage(
		context.Background(),
		db,
		200,
		"9001",
		[]*securehistory.DecryptedMessage{adminEntry, textEntry, mediaEntry},
		&securehistory.Device{ID: "dev1"},
		encryptedBackfillStateKey(200, "9001"),
		encryptedBackfillCursor{Before: 1000, Complete: false},
		nil,
	)
	if err != nil {
		t.Fatalf("persistEncryptedHistoryPage failed on admin entry: %v", err)
	}

	var replyID, replySender, replySnippet string
	if err := db.QueryRow(`SELECT reply_to_id, reply_to_sender_id, reply_to_snippet FROM messages WHERE id='m_text'`).Scan(&replyID, &replySender, &replySnippet); err != nil {
		t.Fatal(err)
	}
	if replyID != "original" || replySender != "300" || replySnippet != "Original text" {
		t.Fatalf("restored quote = (%q, %q, %q)", replyID, replySender, replySnippet)
	}
	var body string
	if err := db.QueryRow(`SELECT body FROM messages WHERE id='m_text'`).Scan(&body); err != nil || body != "Xin chao E2EE" {
		t.Fatalf("persisted text body = %q (err=%v)", body, err)
	}
	var playableURL, directPath, objID, serverMediaType string
	var isEnc int
	if err := db.QueryRow(`SELECT playable_url, direct_path, object_id, server_media_type, is_encrypted FROM message_attachments WHERE attachment_id='obj_123'`).Scan(&playableURL, &directPath, &objID, &serverMediaType, &isEnc); err != nil {
		t.Fatal(err)
	}
	if playableURL != "" || directPath != "/v/t62.7118-24/photo.enc?oh=1" || objID != "obj_123" || serverMediaType != "image" || isEnc != 1 {
		t.Fatalf("attachment metadata mismatch: playable=%q direct=%q obj=%q srv=%q enc=%d", playableURL, directPath, objID, serverMediaType, isEnc)
	}
	avail, err := msgstore.ReadMessageHistoryAvailability(context.Background(), db, "9001")
	if err != nil || avail.State != "more" || avail.HasMoreBefore == nil || !*avail.HasMoreBefore {
		t.Fatalf("e2ee availability after incomplete page = %#v (err=%v)", avail, err)
	}
	var partCount int
	if err := db.QueryRow(`SELECT COUNT(*) FROM thread_participants WHERE thread_id='9001' AND contact_id='300'`).Scan(&partCount); err != nil || partCount != 1 {
		t.Fatalf("expected sender 300 in thread_participants, count=%d err=%v", partCount, err)
	}
}

func TestHandleRealtimeE2EEChatPresenceAllowsEmptySenderInDM(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	for _, stmt := range []string{
		`CREATE TABLE typing_indicators (thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, expires_at INTEGER NOT NULL, PRIMARY KEY(thread_id, sender_id))`,
		`CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL)`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}

	state := &messengerRuntime{db: db}
	evt := &events.ChatPresence{
		MessageSource: waTypes.MessageSource{
			Chat:   waTypes.JID{User: "9001", Server: waTypes.DefaultUserServer},
			Sender: waTypes.JID{},
		},
		State: waTypes.ChatPresenceComposing,
	}
	handleRealtimeE2EEChatPresence(state, 200, evt)

	var count int
	if err := db.QueryRow(`SELECT COUNT(*) FROM typing_indicators WHERE thread_id='9001' AND sender_id='9001'`).Scan(&count); err != nil || count != 1 {
		t.Fatalf("expected typing indicator for DM peer when Sender.User is empty, count=%d err=%v", count, err)
	}
	var eventThread string
	if err := db.QueryRow(`SELECT thread_id FROM sync_events ORDER BY sequence DESC LIMIT 1`).Scan(&eventThread); err != nil || eventThread != "typing:9001" {
		t.Fatalf("expected typing:9001 sync event, got %q (err=%v)", eventThread, err)
	}

	evt.State = waTypes.ChatPresencePaused
	handleRealtimeE2EEChatPresence(state, 200, evt)
	if err := db.QueryRow(`SELECT COUNT(*) FROM typing_indicators WHERE thread_id='9001'`).Scan(&count); err != nil || count != 0 {
		t.Fatalf("expected typing indicator cleared on pause, count=%d err=%v", count, err)
	}
}

func TestReviewArchivedRevokeRemovesCachedContent(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	_, err = db.Exec(`
 CREATE TABLE backend_meta(key TEXT PRIMARY KEY,value TEXT);
 INSERT INTO backend_meta VALUES ('messenger_user_id','200');
 CREATE TABLE threads(id TEXT PRIMARY KEY,snippet TEXT,updated_at INTEGER);
 INSERT INTO threads VALUES ('9001','private',1000);
 CREATE TABLE messages(id TEXT PRIMARY KEY,thread_id TEXT,body TEXT,timestamp INTEGER,unsent INTEGER);
 INSERT INTO messages VALUES ('m','9001','private',1000,0);
 CREATE TABLE message_attachments(attachment_id TEXT PRIMARY KEY,message_id TEXT);
 INSERT INTO message_attachments VALUES ('a','m');
 CREATE TABLE sync_events(sequence INTEGER PRIMARY KEY,thread_id TEXT);
 `)
	if err != nil {
		t.Fatal(err)
	}
	base := makeTestBackupTextMessage(t, "m", "300", 1000, "private")
	supplement := makeTestBackupTextMessage(t, "revoke", "300", 2000, "")
	supplement.Message.Message.GetPayload().(*waArmadilloBackupMessage.BackupMessage_EncryptedTransportMessage).EncryptedTransportMessage = wrapTestConsumerMessage(t, e2eeRevokeStanza(nil))
	base.Supplementals = map[string]*securehistory.DecryptedProtobuf{"revoke": supplement.Message}
	err = persistEncryptedHistoryPage(t.Context(), db, 200, "9001", []*securehistory.DecryptedMessage{base}, &securehistory.Device{ID: "d"}, "cursor", encryptedBackfillCursor{}, nil)
	if err != nil {
		t.Fatal(err)
	}
	var body, snippet string
	var unsent, attachments int
	if err = db.QueryRow("SELECT body,unsent FROM messages WHERE id='m'").Scan(&body, &unsent); err != nil {
		t.Fatal(err)
	}
	if err = db.QueryRow("SELECT snippet FROM threads WHERE id='9001'").Scan(&snippet); err != nil {
		t.Fatal(err)
	}
	if err = db.QueryRow("SELECT COUNT(*) FROM message_attachments").Scan(&attachments); err != nil {
		t.Fatal(err)
	}
	if body != "" || unsent != 1 || attachments != 0 || snippet == "private" {
		t.Fatalf("revocation not applied: unsent=%d attachments=%d", unsent, attachments)
	}
}
