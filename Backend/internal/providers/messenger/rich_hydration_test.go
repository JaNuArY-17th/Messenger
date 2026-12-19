package messenger

import (
	"bytes"
	"context"
	"crypto/hkdf"
	"crypto/hmac"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"messenger-native/backend/internal/providers/messenger/inbox"
	messengermedia "messenger-native/backend/internal/providers/messenger/media"
	syncdata "messenger-native/backend/internal/providers/messenger/syncdata"
	"net/http"
	"net/http/httptest"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/proto/waMediaTransport"
	"go.mau.fi/whatsmeow/util/cbcutil"
)

func TestPersistTableStoresAvatarsBlobStickerAttachmentsRepliesAndReadReceipts(t *testing.T) {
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
		`CREATE TABLE thread_read_receipts (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, read_at INTEGER NOT NULL, PRIMARY KEY(thread_id, contact_id))`,
		`CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0, send_status INTEGER NOT NULL DEFAULT 0, reply_to_id TEXT NOT NULL DEFAULT '', reply_to_sender_id TEXT NOT NULL DEFAULT '', reply_to_snippet TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE thread_message_ranges (thread_id TEXT PRIMARY KEY, has_more_before INTEGER NOT NULL, updated_at INTEGER NOT NULL)`,
		`CREATE TABLE message_attachments (attachment_id TEXT PRIMARY KEY, message_id TEXT NOT NULL, filename TEXT NOT NULL DEFAULT '', mime_type TEXT NOT NULL DEFAULT '', attachment_kind TEXT NOT NULL DEFAULT '', playable_url TEXT NOT NULL DEFAULT '', preview_url TEXT NOT NULL DEFAULT '', preview_width INTEGER NOT NULL DEFAULT 0, preview_height INTEGER NOT NULL DEFAULT 0, file_size INTEGER NOT NULL DEFAULT 0, duration_ms INTEGER NOT NULL DEFAULT 0, direct_path TEXT NOT NULL DEFAULT '', object_id TEXT NOT NULL DEFAULT '', server_media_type TEXT NOT NULL DEFAULT '', url_expires_at INTEGER NOT NULL DEFAULT 0, is_encrypted INTEGER NOT NULL DEFAULT 0, local_data BLOB, link_description TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE reactions (message_id TEXT NOT NULL, actor_id TEXT NOT NULL, emoji TEXT NOT NULL, count INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(message_id, actor_id))`,
		`CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL)`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}

	batch := &table.LSTable{
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{{
			ThreadKey:               2001,
			ThreadName:              "Design Team",
			CustomEmoji:             "🍄",
			CustomEmojiImageUrl:     "https://scontent.fbcdn.net/emoji.png",
			ThreadPictureUrl:        "https://scontent.fbcdn.net/group.jpg",
			Snippet:                 "Ship it",
			LastActivityTimestampMs: 9000,
			FolderName:              "inbox",
			ThreadType:              table.GROUP_THREAD,
		}},
		LSDeleteThenInsertContact: []*table.LSDeleteThenInsertContact{{
			Id:                101,
			Name:              "Minh Anh",
			ProfilePictureUrl: "https://scontent.fbcdn.net/minhanh.jpg",
		}},
		LSInsertMessage: []*table.LSInsertMessage{{
			MessageId:        "m_reply",
			ThreadKey:        2001,
			SenderId:         101,
			Text:             "Looks great!",
			TimestampMs:      9000,
			SendStatus:       2,
			ReplySourceId:    "m_orig",
			ReplyToUserId:    7,
			ReplyMessageText: "Check this out",
		}},
		LSInsertBlobAttachment: []*table.LSInsertBlobAttachment{{
			AttachmentFbid:      "blob_1",
			MessageId:           "m_reply",
			Filename:            "photo.jpg",
			PlayableUrlMimeType: "image/jpeg",
			PlayableUrl:         "https://scontent.fbcdn.net/photo.jpg",
			PreviewWidth:        1200,
			PreviewHeight:       800,
		}},
		LSInsertStickerAttachment: []*table.LSInsertStickerAttachment{{
			AttachmentFbid: "stk_1",
			MessageId:      "m_reply",
			ImageUrl:       "https://scontent.fbcdn.net/sticker.webp",
			PreviewWidth:   256,
			PreviewHeight:  256,
		}},
		LSUpsertReaction: []*table.LSUpsertReaction{{
			MessageId: "m_reply",
			ActorId:   101,
			Reaction:  "🔥",
		}},
		LSUpdateReadReceipt: []*table.LSUpdateReadReceipt{{
			ThreadKey:                2001,
			ContactId:                101,
			ReadWatermarkTimestampMs: 9500,
		}},
	}
	if err := persistTable(context.Background(), db, batch); err != nil {
		t.Fatalf("persistTable: %v", err)
	}

	// Verify thread page returns avatarURL and isGroup
	mux := http.NewServeMux()
	inbox.RegisterThreadPageRoute(mux, db)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest("GET", "/v1/threads/page?folder=chats&limit=10", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("thread page status = %d: %s", rec.Code, rec.Body.String())
	}
	var page inbox.ThreadPage
	if err := json.Unmarshal(rec.Body.Bytes(), &page); err != nil {
		t.Fatal(err)
	}
	if len(page.Threads) != 1 || page.Threads[0].AvatarURL != "https://scontent.fbcdn.net/group.jpg" || !page.Threads[0].IsGroup || page.Threads[0].CustomEmoji != "🍄" || page.Threads[0].CustomEmojiImageURL != "https://scontent.fbcdn.net/emoji.png" {
		t.Fatalf("unexpected thread page item: %+v", page.Threads)
	}

	// Verify message metadata returns blob image + sticker + aspectRatio + reactionDetails
	meta, err := loadMessageMetadata(context.Background(), db, []string{"m_reply"})
	if err != nil {
		t.Fatal(err)
	}
	m := meta["m_reply"]
	if len(m.Attachments) != 2 {
		t.Fatalf("attachments count = %d, want 2: %+v", len(m.Attachments), m.Attachments)
	}
	if len(m.ReactionDetails) != 1 || m.ReactionDetails[0]["reactorName"] != "Minh Anh" || m.ReactionDetails[0]["avatarURL"] != "https://scontent.fbcdn.net/minhanh.jpg" {
		t.Fatalf("reactionDetails = %+v", m.ReactionDetails)
	}

	// Verify read receipts attach to message <= read_at
	receipts := loadReadReceiptsForPage(context.Background(), db, "2001", []pageMessageRef{{id: "m_reply", timestamp: 9000}})
	if len(receipts["m_reply"]) != 1 || receipts["m_reply"][0]["name"] != "Minh Anh" {
		t.Fatalf("read receipts = %+v", receipts)
	}
}

func TestExtractFBMessageContentSeparatesAttachmentsFromBody(t *testing.T) {
	directPath := "/v/t62.7118-24/sample.enc"
	mimeType := "image/jpeg"
	width := uint32(1080)
	height := uint32(720)
	imgTransport := &waMediaTransport.ImageTransport{
		Integral: &waMediaTransport.ImageTransport_Integral{
			Transport: &waMediaTransport.WAMediaTransport{
				Integral: &waMediaTransport.WAMediaTransport_Integral{
					DirectPath: &directPath,
					MediaKey:   []byte{1, 2, 3, 4},
				},
				Ancillary: &waMediaTransport.WAMediaTransport_Ancillary{
					Mimetype: &mimeType,
				},
			},
		},
		Ancillary: &waMediaTransport.ImageTransport_Ancillary{
			Width:  &width,
			Height: &height,
		},
	}
	imgMsg := &waConsumerApplication.ConsumerApplication_ImageMessage{}
	if err := imgMsg.Set(imgTransport); err != nil {
		t.Fatalf("imgMsg.Set: %v", err)
	}
	consumer := &waConsumerApplication.ConsumerApplication{
		Payload: &waConsumerApplication.ConsumerApplication_Payload{
			Payload: &waConsumerApplication.ConsumerApplication_Payload_Content{
				Content: &waConsumerApplication.ConsumerApplication_Content{
					Content: &waConsumerApplication.ConsumerApplication_Content_ImageMessage{
						ImageMessage: imgMsg,
					},
				},
			},
		},
	}

	body, attachments := extractFBMessageContent(consumer, nil)
	if body != "" {
		t.Fatalf("expected empty body for captionless image (not [Attachment]), got %q", body)
	}
	if len(attachments) != 1 || attachments[0].Kind != "image" || attachments[0].DirectPath != directPath || attachments[0].Width != 1080 || attachments[0].Height != 720 {
		t.Fatalf("unexpected extracted attachments: %+v", attachments)
	}
}

func TestPersistTableEmitsPrefixedTypingSyncEvent(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	for _, stmt := range []string{
		`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`,
		`INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '7')`,
		`CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE thread_participants (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '', PRIMARY KEY(thread_id, contact_id))`,
		`CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE thread_message_ranges (thread_id TEXT PRIMARY KEY, has_more_before INTEGER NOT NULL, updated_at INTEGER NOT NULL)`,
		`CREATE TABLE typing_indicators (thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, expires_at INTEGER NOT NULL, PRIMARY KEY(thread_id, sender_id))`,
		`CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL)`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}

	batch := &table.LSTable{
		LSUpdateTypingIndicator: []*table.LSUpdateTypingIndicator{{
			ThreadKey: 555,
			SenderId:  999,
			IsTyping:  true,
		}},
	}
	if err := persistTable(context.Background(), db, batch); err != nil {
		t.Fatalf("persistTable: %v", err)
	}
	var eventThreadID string
	if err := db.QueryRow(`SELECT thread_id FROM sync_events ORDER BY sequence DESC LIMIT 1`).Scan(&eventThreadID); err != nil {
		t.Fatal(err)
	}
	if eventThreadID != "typing:555" {
		t.Fatalf("sync event thread_id = %q, want %q", eventThreadID, "typing:555")
	}
}

func TestDecryptWhatsAppMediaRoundTrip(t *testing.T) {
	plaintext := []byte("hello encrypted messenger photo bytes!")
	mediaKey := bytes.Repeat([]byte{0x42}, 32)
	expanded, err := hkdf.Key(sha256.New, mediaKey, nil, string(whatsmeow.MediaImage), 112)
	if err != nil {
		t.Fatal(err)
	}
	iv, cipherKey, macKey := expanded[:16], expanded[16:48], expanded[48:80]
	encBody, err := cbcutil.Encrypt(cipherKey, iv, plaintext)
	if err != nil {
		t.Fatal(err)
	}
	h := hmac.New(sha256.New, macKey)
	h.Write(iv)
	h.Write(encBody)
	ciphertext := append(encBody, h.Sum(nil)[:10]...)

	plainSum := sha256.Sum256(plaintext)
	encSum := sha256.Sum256(ciphertext)

	decrypted, err := messengermedia.DecryptWhatsAppMedia(ciphertext, mediaKey, plainSum[:], encSum[:], whatsmeow.MediaImage)
	if err != nil {
		t.Fatalf("messengermedia.DecryptWhatsAppMedia: %v", err)
	}
	if !bytes.Equal(decrypted, plaintext) {
		t.Fatalf("decrypted = %q, want %q", decrypted, plaintext)
	}

	tampered := append([]byte(nil), ciphertext...)
	tampered[0] ^= 0xff
	if _, err := messengermedia.DecryptWhatsAppMedia(tampered, mediaKey, plainSum[:], encSum[:], whatsmeow.MediaImage); err == nil {
		t.Fatal("expected error for tampered ciphertext")
	}
}

func TestInferKindFromAttachmentType(t *testing.T) {
	if got := syncdata.InferKindFromAttachmentType(table.AttachmentTypeImage, "", ""); got != "image" {
		t.Fatalf("AttachmentTypeImage = %q, want image", got)
	}
	if got := syncdata.InferKindFromAttachmentType(table.AttachmentTypeAnimatedImage, "", ""); got != "image" {
		t.Fatalf("AttachmentTypeAnimatedImage = %q, want image", got)
	}
	if got := syncdata.InferKindFromAttachmentType(table.AttachmentTypeSticker, "", ""); got != "sticker" {
		t.Fatalf("AttachmentTypeSticker = %q, want sticker", got)
	}
	if got := syncdata.InferKindFromAttachmentType(table.AttachmentTypeVideo, "", ""); got != "video" {
		t.Fatalf("AttachmentTypeVideo = %q, want video", got)
	}
	if got := syncdata.InferKindFromAttachmentType(table.AttachmentTypeAudio, "", ""); got != "audio" {
		t.Fatalf("AttachmentTypeAudio = %q, want audio", got)
	}
}
