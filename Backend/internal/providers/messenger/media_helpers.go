package messenger

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/binary"
	"errors"
	"fmt"
	"messenger-native/backend/internal/domain"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/proto/waMediaTransport"
	"go.mau.fi/whatsmeow/proto/waMsgApplication"
	waTypes "go.mau.fi/whatsmeow/types"
	"google.golang.org/protobuf/proto"
)

// Messenger Android rejects PNGs with bytes after IEND. Keep malformed PNGs
// unchanged so the server can reject them normally.
func trimPNGMediaTrailer(data []byte) []byte {
	if !bytes.HasPrefix(data, []byte("\x89PNG\r\n\x1a\n")) {
		return data
	}
	for pos := 8; pos <= len(data)-12; {
		size := uint64(binary.BigEndian.Uint32(data[pos : pos+4]))
		if size > uint64(len(data)-pos-12) {
			break
		}
		end := pos + 12 + int(size)
		if string(data[pos+4:pos+8]) == "IEND" && size == 0 {
			return data[:end]
		}
		pos = end
	}
	return data
}

// Messenger mobile requires the thumbnail metadata object, including nonzero
// dimensions for images, even when no downloadable thumbnail is supplied.
func mediaThumbnailDimensions(w, h int64) (uint32, uint32) {
	if w <= 0 || h <= 0 || w > 1<<32-1 || h > 1<<32-1 {
		return 400, 400
	}
	if w > 400 {
		h = h * 400 / w
		w = 400
	}
	if h > 400 {
		w = w * 400 / h
		h = 400
	}
	if w < 1 {
		w = 1
	}
	if h < 1 {
		h = 1
	}
	return uint32(w), uint32(h)
}

func makeMediaTransport(uploaded whatsmeow.UploadResponse, mimeType string, w, h int64) *waMediaTransport.WAMediaTransport {
	tw, th := mediaThumbnailDimensions(w, h)
	return &waMediaTransport.WAMediaTransport{
		Integral: &waMediaTransport.WAMediaTransport_Integral{
			FileSHA256: uploaded.FileSHA256, MediaKey: uploaded.MediaKey,
			FileEncSHA256: uploaded.FileEncSHA256, DirectPath: &uploaded.DirectPath,
			MediaKeyTimestamp: proto.Int64(time.Now().Unix()),
		},
		Ancillary: &waMediaTransport.WAMediaTransport_Ancillary{
			FileLength: &uploaded.FileLength, Mimetype: &mimeType, ObjectID: &uploaded.ObjectID,
			Thumbnail: &waMediaTransport.WAMediaTransport_Ancillary_Thumbnail{
				ThumbnailWidth: &tw, ThumbnailHeight: &th,
			},
		},
	}
}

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

type mediaReply struct {
	id     string
	sender int64
	body   string
}

func sendE2EEMediaMessage(ctx context.Context, db *sql.DB, notifier *eventstore.Notifier, waClient *whatsmeow.Client, selfUserID int64, threadID string, isGroup bool, filename, mimeType, attKind string, payload []byte, imgW, imgH int64, replies ...*mediaReply) (string, string, error) {
	if waClient == nil || !waClient.IsConnected() || !waClient.IsLoggedIn() {
		return "", "", errors.New("encrypted Messenger is not connected")
	}
	if mimeType == "image/png" {
		payload = trimPNGMediaTrailer(payload)
	}
	waMediaType := waMediaTypeFromString(attKind)
	// Messenger represents animated GIFs as video messages with GIF playback.
	isGIF := attKind == "image" && strings.EqualFold(mimeType, "image/gif")
	if isGIF {
		waMediaType = whatsmeow.MediaVideo
	}
	uploaded, err := waClient.Upload(ctx, payload, waMediaType)
	if err != nil {
		return "", "", err
	}
	transport := makeMediaTransport(uploaded, mimeType, imgW, imgH)
	content := &waConsumerApplication.ConsumerApplication_Content{}
	wireKind := attKind
	if isGIF {
		wireKind = "video"
	}
	switch wireKind {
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
		anc := &waMediaTransport.VideoTransport_Ancillary{
			GifPlayback: proto.Bool(isGIF), IsHd: proto.Bool(false),
		}
		if imgW > 0 && imgH > 0 && imgW <= 1<<32-1 && imgH <= 1<<32-1 {
			anc.Width, anc.Height = proto.Uint32(uint32(imgW)), proto.Uint32(uint32(imgH))
		}
		if !isGIF {
			transport.Ancillary.FileLength = nil
		}
		if err := vidMsg.Set(&waMediaTransport.VideoTransport{
			Integral:  &waMediaTransport.VideoTransport_Integral{Transport: transport},
			Ancillary: anc,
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
	id := strconv.FormatInt(methods.GenerateEpochID()&^(0x1f<<17), 10)
	var metadata *waMsgApplication.MessageApplication_Metadata
	var reply *mediaReply
	if len(replies) > 0 {
		reply = replies[0]
	}
	if reply != nil {
		participant := waTypes.NewJID(strconv.FormatInt(reply.sender, 10), waTypes.MessengerServer).String()
		metadata = &waMsgApplication.MessageApplication_Metadata{QuotedMessage: &waMsgApplication.MessageApplication_Metadata_QuotedMessage{StanzaID: &reply.id, Participant: &participant}}
	}
	resp, err := waClient.SendFBMessage(ctx, targetJID, consumerApp, metadata, whatsmeow.SendRequestExtra{ID: id})
	ack := encryptedAck(id, resp, err)
	if ack.state != "sent" {
		return "", "", errors.New("encrypted attachment send " + ack.state)
	}
	msgID := ack.id
	attID := firstNonEmpty(uploaded.ObjectID, msgID+":0")
	ts := resp.Timestamp.UnixMilli()
	if ts <= 0 {
		ts = time.Now().UnixMilli()
	}
	senderID := strconv.FormatInt(selfUserID, 10)
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return "", "", fmt.Errorf("attachment acknowledged; local storage unavailable: %w", err)
	}
	defer tx.Rollback()
	if _, err = tx.ExecContext(ctx, `INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES (?, ?, ?, '', ?, 1, 2) ON CONFLICT(id) DO UPDATE SET outgoing=1, send_status=2`, msgID, threadID, senderID, ts); err != nil {
		return "", "", fmt.Errorf("attachment acknowledged; local message unavailable: %w", err)
	}
	if reply != nil {
		if _, err = tx.ExecContext(ctx, `UPDATE messages SET reply_to_id=?,reply_to_sender_id=?,reply_to_snippet=? WHERE id=?`, reply.id, strconv.FormatInt(reply.sender, 10), reply.body, msgID); err != nil {
			return "", "", fmt.Errorf("attachment acknowledged; local reply unavailable: %w", err)
		}
	}
	const maxCachedLocalDataBytes = 2 * 1024 * 1024
	var localData []byte = payload
	if (uploaded.URL != "" || uploaded.DirectPath != "") && (attKind == "video" || len(payload) > maxCachedLocalDataBytes) {
		localData = nil
	}
	if _, err = tx.ExecContext(ctx, `INSERT INTO message_attachments (attachment_id, message_id, filename, mime_type, attachment_kind, playable_url, preview_width, preview_height, file_size, media_key, file_sha256, file_enc_sha256, direct_path, media_type, object_id, server_media_type, is_encrypted, local_data) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?) ON CONFLICT(attachment_id) DO UPDATE SET message_id=excluded.message_id, local_data=excluded.local_data`,
		attID, msgID, filename, mimeType, attKind, uploaded.URL, imgW, imgH, int64(len(payload)), uploaded.MediaKey, uploaded.FileSHA256, uploaded.FileEncSHA256, uploaded.DirectPath, string(waMediaType), uploaded.ObjectID, attKind, localData); err != nil {
		return "", "", fmt.Errorf("attachment acknowledged; local attachment unavailable: %w", err)
	}
	sentSnippet := domain.MediaPreviewLabel(attKind, filename)
	if sentSnippet == "" {
		sentSnippet = "[Attachment]"
	}
	if _, err = tx.ExecContext(ctx, `UPDATE threads SET snippet=CASE WHEN updated_at<=? OR (? >= 1000000000000 AND ?/1000 >= updated_at/1000) OR snippet='' THEN ? ELSE snippet END, unread=CASE WHEN updated_at<=? OR (? >= 1000000000000 AND ?/1000 >= updated_at/1000) THEN 0 ELSE unread END, last_read_at=MAX(last_read_at, ?, CASE WHEN ? >= 1000000000000 AND ?/1000 >= updated_at/1000 THEN updated_at ELSE 0 END), updated_at=MAX(updated_at, ?) WHERE id=?`, ts, ts, ts, sentSnippet, ts, ts, ts, ts, ts, ts, ts, threadID); err != nil {
		return "", "", fmt.Errorf("attachment acknowledged; local thread unavailable: %w", err)
	}
	if _, err = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID); err != nil {
		return "", "", fmt.Errorf("attachment acknowledged; local event unavailable: %w", err)
	}
	if err = tx.Commit(); err != nil {
		return "", "", fmt.Errorf("attachment acknowledged; local commit failed: %w", err)
	}
	if notifier != nil {
		notifier.Notify()
	}
	return msgID, attID, nil
}

func ensureSentLightspeedMediaPersisted(ctx context.Context, db *sql.DB, notifier *eventstore.Notifier, response *table.LSTable, threadID string, selfUserID, otid int64, fbIDStr, filename, mimeType, attKind string, payload []byte, imgW, imgH int64) (string, error) {
	ack := lightspeedAck(response, otid)
	if ack.state != "sent" {
		return "", errors.New("attachment send " + ack.state)
	}
	sentMsgID := ack.id
	ts := ack.timestamp
	senderID := strconv.FormatInt(selfUserID, 10)
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return "", err
	}
	defer tx.Rollback()
	if _, err = tx.ExecContext(ctx, `INSERT OR IGNORE INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES (?, ?, ?, '', ?, 1, 2)`, sentMsgID, threadID, senderID, ts); err != nil {
		return "", err
	}
	var localData []byte = payload
	if len(payload) > 2*1024*1024 && attKind == "video" {
		localData = nil
	}
	if _, err = tx.ExecContext(ctx, `INSERT INTO message_attachments (attachment_id, message_id, filename, mime_type, attachment_kind, preview_width, preview_height, file_size, local_data) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(attachment_id) DO UPDATE SET message_id=CASE WHEN message_attachments.message_id='' THEN excluded.message_id ELSE message_attachments.message_id END, attachment_kind=CASE WHEN message_attachments.attachment_kind='' THEN excluded.attachment_kind ELSE message_attachments.attachment_kind END, preview_width=CASE WHEN message_attachments.preview_width=0 THEN excluded.preview_width ELSE message_attachments.preview_width END, preview_height=CASE WHEN message_attachments.preview_height=0 THEN excluded.preview_height ELSE message_attachments.preview_height END, local_data=CASE WHEN message_attachments.playable_url='' AND message_attachments.preview_url='' THEN excluded.local_data ELSE message_attachments.local_data END`,
		fbIDStr, sentMsgID, filename, mimeType, attKind, imgW, imgH, int64(len(payload)), localData); err != nil {
		return "", err
	}
	sentSnippet := domain.MediaPreviewLabel(attKind, filename)
	if sentSnippet == "" {
		sentSnippet = "[Attachment]"
	}
	if _, err = tx.ExecContext(ctx, `UPDATE threads SET snippet=CASE WHEN updated_at<=? OR (? >= 1000000000000 AND ?/1000 >= updated_at/1000) OR snippet='' THEN ? ELSE snippet END, unread=CASE WHEN updated_at<=? THEN 0 ELSE unread END, last_read_at=MAX(last_read_at, ?), updated_at=MAX(updated_at, ?) WHERE id=?`, ts, ts, ts, sentSnippet, ts, ts, ts, threadID); err != nil {
		return "", err
	}
	if _, err = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID); err != nil {
		return "", err
	}
	if err = tx.Commit(); err != nil {
		return "", err
	}
	if notifier != nil {
		notifier.Notify()
	}
	return sentMsgID, nil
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

func allowedProxyMediaHost(host string) bool {
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	for _, domain := range []string{"fbcdn.net", "fbsbx.com", "cdninstagram.com", "whatsapp.net"} {
		if host == domain || strings.HasSuffix(host, "."+domain) {
			return true
		}
	}
	return false
}

func validateProxyMediaURL(raw string) (*url.URL, error) {
	parsed, err := url.Parse(raw)
	if err != nil || parsed.Scheme != "https" || parsed.Hostname() == "" || parsed.User != nil || !allowedProxyMediaHost(parsed.Hostname()) {
		return nil, errors.New("media URL is not an allowed HTTPS Meta CDN URL")
	}
	return parsed, nil
}

func validateMetaMediaURL(raw string) (*url.URL, error) {
	parsed, err := url.Parse(raw)
	if err != nil || parsed.Scheme != "https" || parsed.Hostname() == "" || parsed.User != nil || !allowedMediaHost(parsed.Hostname()) {
		return nil, errors.New("media URL is not an allowed HTTPS Meta URL")
	}
	return parsed, nil
}

func sanitizeMediaContentType(mimeType string) string {
	mt := strings.ToLower(strings.TrimSpace(strings.Split(mimeType, ";")[0]))
	if mt == "image/svg+xml" {
		return "application/octet-stream"
	}
	if strings.HasPrefix(mt, "image/") || strings.HasPrefix(mt, "video/") || strings.HasPrefix(mt, "audio/") {
		return mt
	}
	return "application/octet-stream"
}

func writeMedia(w http.ResponseWriter, payload []byte, mimeType string) {
	if mimeType == "" {
		mimeType = http.DetectContentType(payload)
	}
	w.Header().Set("Content-Type", sanitizeMediaContentType(mimeType))
	w.Header().Set("X-Content-Type-Options", "nosniff")
	// The Swift Unix-socket transport consumes the HTTP body as raw bytes.
	w.Header().Set("Content-Length", strconv.Itoa(len(payload)))
	w.Header().Set("Cache-Control", "private, max-age=300")
	_, _ = w.Write(payload)
}
