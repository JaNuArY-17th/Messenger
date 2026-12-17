package messenger

import (
	"context"
	"database/sql"
	"errors"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/proto/waMediaTransport"
	waTypes "go.mau.fi/whatsmeow/types"
	"google.golang.org/protobuf/proto"
)

func waMediaTypeFromString(mediaType string) whatsmeow.MediaType {
	switch strings.ToLower(strings.TrimSpace(mediaType)) {
	case "video":
		return whatsmeow.MediaVideo
	case "audio":
		return whatsmeow.MediaAudio
	case "document", "file":
		return whatsmeow.MediaDocument
	default:
		return whatsmeow.MediaImage
	}
}

func sendE2EEMediaMessage(ctx context.Context, db *sql.DB, notifier *eventstore.Notifier, waClient *whatsmeow.Client, selfUserID int64, threadID string, isGroup bool, filename, mimeType, attKind string, payload []byte, imgW, imgH int64) (string, string, error) {
	waMediaType := waMediaTypeFromString(attKind)
	uploaded, err := waClient.Upload(ctx, payload, waMediaType)
	if err != nil {
		return "", "", err
	}
	transport := &waMediaTransport.WAMediaTransport{
		Integral: &waMediaTransport.WAMediaTransport_Integral{
			FileSHA256:    uploaded.FileSHA256,
			MediaKey:      uploaded.MediaKey,
			FileEncSHA256: uploaded.FileEncSHA256,
			DirectPath:    &uploaded.DirectPath,
		},
		Ancillary: &waMediaTransport.WAMediaTransport_Ancillary{
			FileLength: &uploaded.FileLength,
			Mimetype:   &mimeType,
			ObjectID:   &uploaded.ObjectID,
		},
	}
	content := &waConsumerApplication.ConsumerApplication_Content{}
	switch attKind {
	case "image":
		imgMsg := &waConsumerApplication.ConsumerApplication_ImageMessage{}
		var anc *waMediaTransport.ImageTransport_Ancillary
		if imgW > 0 && imgH > 0 {
			w32, h32 := uint32(imgW), uint32(imgH)
			anc = &waMediaTransport.ImageTransport_Ancillary{Width: &w32, Height: &h32}
		}
		if err := imgMsg.Set(&waMediaTransport.ImageTransport{
			Integral:  &waMediaTransport.ImageTransport_Integral{Transport: transport},
			Ancillary: anc,
		}); err != nil {
			return "", "", err
		}
		content.Content = &waConsumerApplication.ConsumerApplication_Content_ImageMessage{ImageMessage: imgMsg}
	case "video":
		vidMsg := &waConsumerApplication.ConsumerApplication_VideoMessage{}
		if err := vidMsg.Set(&waMediaTransport.VideoTransport{
			Integral: &waMediaTransport.VideoTransport_Integral{Transport: transport},
		}); err != nil {
			return "", "", err
		}
		content.Content = &waConsumerApplication.ConsumerApplication_Content_VideoMessage{VideoMessage: vidMsg}
	case "audio":
		audMsg := &waConsumerApplication.ConsumerApplication_AudioMessage{}
		if err := audMsg.Set(&waMediaTransport.AudioTransport{
			Integral: &waMediaTransport.AudioTransport_Integral{Transport: transport},
		}); err != nil {
			return "", "", err
		}
		content.Content = &waConsumerApplication.ConsumerApplication_Content_AudioMessage{AudioMessage: audMsg}
	case "sticker":
		// Mirrors mautrix-meta pkg/msgconv/to-whatsapp.go: stickers travel as
		// ConsumerApplication_StickerMessage over StickerTransport (uploaded
		// with the image media type, matching upstream msgToMediaType).
		stkMsg := &waConsumerApplication.ConsumerApplication_StickerMessage{}
		var stkAnc *waMediaTransport.StickerTransport_Ancillary
		if imgW > 0 && imgH > 0 {
			w32, h32 := uint32(imgW), uint32(imgH)
			stkAnc = &waMediaTransport.StickerTransport_Ancillary{Width: &w32, Height: &h32}
		}
		if err := stkMsg.Set(&waMediaTransport.StickerTransport{
			Integral:  &waMediaTransport.StickerTransport_Integral{Transport: transport},
			Ancillary: stkAnc,
		}); err != nil {
			return "", "", err
		}
		content.Content = &waConsumerApplication.ConsumerApplication_Content_StickerMessage{StickerMessage: stkMsg}
	default:
		docMsg := &waConsumerApplication.ConsumerApplication_DocumentMessage{FileName: proto.String(filename)}
		if err := docMsg.Set(&waMediaTransport.DocumentTransport{
			Integral: &waMediaTransport.DocumentTransport_Integral{Transport: transport},
		}); err != nil {
			return "", "", err
		}
		content.Content = &waConsumerApplication.ConsumerApplication_Content_DocumentMessage{DocumentMessage: docMsg}
	}
	consumerApp := &waConsumerApplication.ConsumerApplication{
		Payload: &waConsumerApplication.ConsumerApplication_Payload{
			Payload: &waConsumerApplication.ConsumerApplication_Payload_Content{Content: content},
		},
	}
	server := waTypes.MessengerServer
	if isGroup {
		server = waTypes.GroupServer
	}
	targetJID := waTypes.NewJID(threadID, server)
	resp, err := waClient.SendFBMessage(ctx, targetJID, consumerApp, nil)
	if err != nil {
		return "", "", err
	}
	msgID := resp.ID
	if msgID == "" {
		msgID = "e2ee_" + strconv.FormatInt(time.Now().UnixNano(), 10)
	}
	attID := firstNonEmpty(uploaded.ObjectID, msgID+":0")
	ts := resp.Timestamp.UnixMilli()
	if ts <= 0 {
		ts = time.Now().UnixMilli()
	}
	senderID := strconv.FormatInt(selfUserID, 10)
	tx, txErr := db.BeginTx(ctx, nil)
	if txErr == nil {
		defer tx.Rollback()
		_, _ = tx.ExecContext(ctx, `INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES (?, ?, ?, '', ?, 1, 2) ON CONFLICT(id) DO UPDATE SET outgoing=1, send_status=2`, msgID, threadID, senderID, ts)
		_, _ = tx.ExecContext(ctx, `INSERT INTO message_attachments (attachment_id, message_id, filename, mime_type, attachment_kind, playable_url, preview_width, preview_height, file_size, media_key, file_sha256, file_enc_sha256, direct_path, media_type, object_id, server_media_type, is_encrypted, local_data) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?) ON CONFLICT(attachment_id) DO UPDATE SET message_id=excluded.message_id, local_data=excluded.local_data`,
			attID, msgID, filename, mimeType, attKind, uploaded.URL, imgW, imgH, int64(len(payload)), uploaded.MediaKey, uploaded.FileSHA256, uploaded.FileEncSHA256, uploaded.DirectPath, string(waMediaType), uploaded.ObjectID, attKind, payload)
		_, _ = tx.ExecContext(ctx, `UPDATE threads SET snippet='[Attachment]', updated_at=MAX(updated_at, ?) WHERE id=?`, ts, threadID)
		_, _ = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID)
		if err := tx.Commit(); err == nil && notifier != nil {
			notifier.Notify()
		}
	}
	return msgID, attID, nil
}

func ensureSentLightspeedMediaPersisted(ctx context.Context, db *sql.DB, notifier *eventstore.Notifier, response *table.LSTable, threadID string, selfUserID, otid int64, fbIDStr, filename, mimeType, attKind string, payload []byte, imgW, imgH int64) string {
	var sentMsgID string
	if response != nil {
		for _, m := range response.LSInsertMessage {
			if m.MessageId != "" {
				sentMsgID = m.MessageId
				break
			}
		}
		if sentMsgID == "" {
			for _, m := range response.LSUpsertMessage {
				if m.MessageId != "" {
					sentMsgID = m.MessageId
					break
				}
			}
		}
		if sentMsgID == "" {
			for _, m := range response.LSDeleteThenInsertMessage {
				if m.MessageId != "" {
					sentMsgID = m.MessageId
					break
				}
			}
		}
	}
	if sentMsgID == "" {
		sentMsgID = "sent_" + strconv.FormatInt(otid, 10)
	}
	ts := time.Now().UnixMilli()
	senderID := strconv.FormatInt(selfUserID, 10)
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return sentMsgID
	}
	defer tx.Rollback()
	_, _ = tx.ExecContext(ctx, `INSERT OR IGNORE INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES (?, ?, ?, '', ?, 1, 2)`, sentMsgID, threadID, senderID, ts)
	_, _ = tx.ExecContext(ctx, `INSERT INTO message_attachments (attachment_id, message_id, filename, mime_type, attachment_kind, preview_width, preview_height, file_size, local_data) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(attachment_id) DO UPDATE SET message_id=CASE WHEN message_attachments.message_id='' THEN excluded.message_id ELSE message_attachments.message_id END, attachment_kind=CASE WHEN message_attachments.attachment_kind='' THEN excluded.attachment_kind ELSE message_attachments.attachment_kind END, preview_width=CASE WHEN message_attachments.preview_width=0 THEN excluded.preview_width ELSE message_attachments.preview_width END, preview_height=CASE WHEN message_attachments.preview_height=0 THEN excluded.preview_height ELSE message_attachments.preview_height END, local_data=CASE WHEN message_attachments.playable_url='' AND message_attachments.preview_url='' THEN excluded.local_data ELSE message_attachments.local_data END`,
		fbIDStr, sentMsgID, filename, mimeType, attKind, imgW, imgH, int64(len(payload)), payload)
	_, _ = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID)
	if err := tx.Commit(); err == nil && notifier != nil {
		notifier.Notify()
	}
	return sentMsgID
}

func allowedMediaHost(host string) bool {
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	for _, domain := range []string{"fbcdn.net", "fbsbx.com", "facebook.com", "messenger.com", "cdninstagram.com", "instagram.com", "whatsapp.net", "whatsapp.com"} {
		if host == domain || strings.HasSuffix(host, "."+domain) {
			return true
		}
	}
	return false
}

func validateMetaMediaURL(raw string) (*url.URL, error) {
	parsed, err := url.Parse(raw)
	if err != nil || parsed.Scheme != "https" || parsed.Hostname() == "" || parsed.User != nil || !allowedMediaHost(parsed.Hostname()) {
		return nil, errors.New("media URL is not an allowed HTTPS Meta URL")
	}
	return parsed, nil
}

func writeMedia(w http.ResponseWriter, payload []byte, mimeType string) {
	if mimeType == "" {
		mimeType = http.DetectContentType(payload)
	}
	w.Header().Set("Content-Type", mimeType)
	// The Swift Unix-socket transport consumes the HTTP body as raw bytes.
	w.Header().Set("Content-Length", strconv.Itoa(len(payload)))
	w.Header().Set("Cache-Control", "private, max-age=300")
	_, _ = w.Write(payload)
}
