package syncdata

import (
	"context"
	"database/sql"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

func PersistMute(ctx context.Context, tx *sql.Tx, threadID, muteUntil int64) error {
	id := strconv.FormatInt(threadID, 10)
	if muteUntil > time.Now().UnixMilli() {
		if hasMuteUntilColumn(ctx, tx) {
			_, err := tx.ExecContext(ctx, `INSERT INTO thread_mutes (thread_id, muted, mute_until_ms) VALUES (?, 1, ?) ON CONFLICT(thread_id) DO UPDATE SET muted=1, mute_until_ms=excluded.mute_until_ms`, id, muteUntil)
			return err
		}
		_, err := tx.ExecContext(ctx, `INSERT INTO thread_mutes (thread_id, muted) VALUES (?, 1) ON CONFLICT(thread_id) DO UPDATE SET muted=1`, id)
		return err
	}
	_, err := tx.ExecContext(ctx, `DELETE FROM thread_mutes WHERE thread_id=?`, id)
	return err
}

func hasMuteUntilColumn(ctx context.Context, tx *sql.Tx) bool {
	var count int
	return tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM pragma_table_info('thread_mutes') WHERE name='mute_until_ms'`).Scan(&count) == nil && count > 0
}

func PersistMessage(ctx context.Context, tx *sql.Tx, messageID string, threadKey, senderID int64, body string, timestamp, sendStatus, selfUserID int64) error {
	return PersistMessageWithReply(ctx, tx, messageID, threadKey, senderID, body, timestamp, sendStatus, selfUserID, "", 0, "")
}

func PersistMessageWithReply(ctx context.Context, tx *sql.Tx, messageID string, threadKey, senderID int64, body string, timestamp, sendStatus, selfUserID int64, replySourceID string, replyToUserID int64, replySnippet string) error {
	if messageID == "" || threadKey == 0 {
		return nil
	}
	outgoing := sendStatus != 0
	if selfUserID > 0 {
		outgoing = senderID == selfUserID
	}
	threadID := strconv.FormatInt(threadKey, 10)
	replySender := ""
	if replyToUserID > 0 {
		replySender = strconv.FormatInt(replyToUserID, 10)
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status, reply_to_id, reply_to_sender_id, reply_to_snippet) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET sender_id=excluded.sender_id, body=excluded.body, timestamp=excluded.timestamp, outgoing=excluded.outgoing, send_status=CASE WHEN messages.send_status>=2 AND excluded.send_status=1 THEN messages.send_status WHEN excluded.send_status!=0 THEN excluded.send_status ELSE messages.send_status END, reply_to_id=CASE WHEN excluded.reply_to_id!='' THEN excluded.reply_to_id ELSE messages.reply_to_id END, reply_to_sender_id=CASE WHEN excluded.reply_to_sender_id!='' THEN excluded.reply_to_sender_id ELSE messages.reply_to_sender_id END, reply_to_snippet=CASE WHEN excluded.reply_to_snippet!='' THEN excluded.reply_to_snippet ELSE messages.reply_to_snippet END`,
		messageID, threadID, strconv.FormatInt(senderID, 10), body, timestamp, outgoing, sendStatus, replySourceID, replySender, replySnippet); err != nil {
		return err
	}
	if !outgoing {
		if _, err := tx.ExecContext(ctx, `UPDATE threads SET unread=1 WHERE id=? AND ?>last_read_at AND (? >= updated_at OR updated_at=0)`, threadID, timestamp, timestamp); err != nil {
			return err
		}
		if senderID > 0 && timestamp > 0 {
			var hasReadReceipts int
			if err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='thread_read_receipts'`).Scan(&hasReadReceipts); err == nil && hasReadReceipts > 0 {
				if _, err := tx.ExecContext(ctx, `INSERT INTO thread_read_receipts (thread_id, contact_id, read_at) VALUES (?, ?, ?) ON CONFLICT(thread_id, contact_id) DO UPDATE SET read_at=MAX(thread_read_receipts.read_at, excluded.read_at)`, threadID, strconv.FormatInt(senderID, 10), timestamp); err != nil {
					return err
				}
			}
		}
		return nil
	}
	_, err := tx.ExecContext(ctx, `UPDATE threads SET last_read_at=MAX(last_read_at, ?, CASE WHEN ? >= 1000000000000 AND ?/1000 >= updated_at/1000 THEN updated_at ELSE 0 END), unread=CASE WHEN updated_at<=? OR (? >= 1000000000000 AND ?/1000 >= updated_at/1000) THEN 0 ELSE unread END WHERE id=?`, timestamp, timestamp, timestamp, timestamp, timestamp, timestamp, threadID)
	return err
}

// PersistMessageStickerID records the Messenger catalog sticker ID carried by
// a Lightspeed message so the sticker can be re-sent with SendType STICKER.
func PersistMessageStickerID(ctx context.Context, tx *sql.Tx, messageID string, stickerID int64) error {
	if messageID == "" || stickerID <= 0 {
		return nil
	}
	_, err := tx.ExecContext(ctx, `UPDATE messages SET sticker_id=? WHERE id=? AND sticker_id=0`, stickerID, messageID)
	return err
}

// PersistMessageMentions stores serialized mention ranges on a persisted message.
func PersistMessageMentions(ctx context.Context, tx *sql.Tx, messageID, mentionsJSON string) error {
	if messageID == "" || mentionsJSON == "" {
		return nil
	}
	var hasCol int
	if err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM pragma_table_info('messages') WHERE name='mentions'`).Scan(&hasCol); err != nil || hasCol == 0 {
		return nil
	}
	_, err := tx.ExecContext(ctx, `UPDATE messages SET mentions=? WHERE id=? AND mentions=''`, mentionsJSON, messageID)
	return err
}

// ReplaceMessageMentions overwrites the stored mention ranges on a persisted message
// (for example, when an edit replaces the message body).
func ReplaceMessageMentions(ctx context.Context, tx *sql.Tx, messageID, mentionsJSON string) error {
	if messageID == "" {
		return nil
	}
	var hasCol int
	if err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM pragma_table_info('messages') WHERE name='mentions'`).Scan(&hasCol); err != nil || hasCol == 0 {
		return nil
	}
	_, err := tx.ExecContext(ctx, `UPDATE messages SET mentions=? WHERE id=?`, mentionsJSON, messageID)
	return err
}

// PersistMessageAdminFlag marks a persisted Lightspeed message as a Messenger
// system/admin notice (nickname change, rename, theme change, etc.).
func PersistMessageAdminFlag(ctx context.Context, tx *sql.Tx, messageID string, isAdmin bool) error {
	if messageID == "" || !isAdmin {
		return nil
	}
	_, err := tx.ExecContext(ctx, `UPDATE messages SET is_admin=1 WHERE id=? AND is_admin=0`, messageID)
	return err
}

func InferKindFromAttachmentType(attType table.AttachmentType, mimeType, fallback string) string {
	switch attType {
	case table.AttachmentTypeSticker, table.AttachmentTypeSelfieSticker, table.AttachmentTypeThirdPartySticker:
		return "sticker"
	case table.AttachmentTypeImage, table.AttachmentTypeAnimatedImage, table.AttachmentTypeEphemeralImage:
		return "image"
	case table.AttachmentTypeVideo, table.AttachmentTypeEphemeralVideo:
		return "video"
	case table.AttachmentTypeAudio, table.AttachmentTypeSoundBite:
		return "audio"
	}
	return InferAttachmentKind(mimeType, fallback)
}

func InferAttachmentKind(mimeType, fallback string) string {
	lower := strings.ToLower(strings.TrimSpace(mimeType))
	switch {
	case strings.HasPrefix(lower, "image/"):
		return "image"
	case strings.HasPrefix(lower, "video/"):
		return "video"
	case strings.HasPrefix(lower, "audio/"):
		return "audio"
	case fallback != "":
		return fallback
	default:
		return "file"
	}
}

func PersistLightspeedAttachment(ctx context.Context, tx *sql.Tx, attachmentID, messageID, filename, mimeType, kind, playableURL, previewURL string, width, height, fileSize, durationMs, expiresAtMS int64) error {
	_, err := tx.ExecContext(ctx, `INSERT INTO message_attachments (attachment_id, message_id, filename, mime_type, attachment_kind, playable_url, preview_url, preview_width, preview_height, file_size, duration_ms, url_expires_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(attachment_id) DO UPDATE SET message_id=excluded.message_id, filename=CASE WHEN excluded.filename!='' THEN excluded.filename ELSE message_attachments.filename END, mime_type=CASE WHEN excluded.mime_type!='' THEN excluded.mime_type ELSE message_attachments.mime_type END, attachment_kind=CASE WHEN excluded.attachment_kind!='' THEN excluded.attachment_kind ELSE message_attachments.attachment_kind END, playable_url=CASE WHEN excluded.playable_url!='' THEN excluded.playable_url ELSE message_attachments.playable_url END, preview_url=CASE WHEN excluded.preview_url!='' THEN excluded.preview_url ELSE message_attachments.preview_url END, preview_width=CASE WHEN excluded.preview_width>0 THEN excluded.preview_width ELSE message_attachments.preview_width END, preview_height=CASE WHEN excluded.preview_height>0 THEN excluded.preview_height ELSE message_attachments.preview_height END, file_size=CASE WHEN excluded.file_size>0 THEN excluded.file_size ELSE message_attachments.file_size END, duration_ms=CASE WHEN excluded.duration_ms>0 THEN excluded.duration_ms ELSE message_attachments.duration_ms END, url_expires_at=CASE WHEN excluded.url_expires_at>0 THEN excluded.url_expires_at ELSE message_attachments.url_expires_at END, local_data=CASE WHEN excluded.playable_url!='' OR excluded.preview_url!='' THEN NULL ELSE message_attachments.local_data END`,
		attachmentID, messageID, filename, mimeType, kind, playableURL, previewURL, width, height, fileSize, durationMs, expiresAtMS)
	return err
}
