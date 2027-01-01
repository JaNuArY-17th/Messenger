package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"messenger-native/backend/internal/domain"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	syncdata "messenger-native/backend/internal/providers/messenger/syncdata"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/securehistory"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waArmadilloBackupMessage"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waMsgApplication"
	"go.mau.fi/whatsmeow/types/events"
	"google.golang.org/protobuf/proto"
)

func persistEncryptedHistoryPage(ctx context.Context, db *sql.DB, userID int64, threadID string, messages []*securehistory.DecryptedMessage, device *securehistory.Device, cursorKey string, cursor encryptedBackfillCursor, notifier *eventstore.Notifier) error {
	encodedDevice, err := json.Marshal(device)
	if err != nil {
		return err
	}
	encodedCursor, err := json.Marshal(cursor)
	if err != nil {
		return err
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var storedAccountID string
	if err := tx.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key='messenger_user_id'`).Scan(&storedAccountID); err != nil {
		return err
	}
	if storedAccountID != strconv.FormatInt(userID, 10) {
		return errors.New("Messenger account changed during encrypted history backfill")
	}
	selfID := strconv.FormatInt(userID, 10)
	inserted := false
	var newestTimestamp int64
	var newestSnippet string
	hasParticipantsTable := schema.TxTableExists(ctx, tx, "thread_participants")
	// Prepare once per page, only after the first usable message. Keep writes
	// ordered with replies, reactions and attachments in the same transaction.
	var upsert *sql.Stmt
	participants := make(map[string]struct{})
	for _, decrypted := range messages {
		if decrypted == nil || decrypted.Message == nil || decrypted.Message.Message == nil {
			continue
		}
		backup := decrypted.Message.Message
		metadata := backup.GetMetadata()
		if metadata == nil || metadata.GetMessageID() == "" || metadata.GetSenderID() == "" {
			return fmt.Errorf("encrypted history entry %q missing required metadata", decrypted.ID)
		}
		decoded, err := decodeEncryptedBackupMessage(backup)
		if err != nil {
			return fmt.Errorf("decode encrypted history message %s: %w", metadata.GetMessageID(), err)
		}
		if decoded == nil {
			continue
		}
		body, mentionsJSON, protoAttachments := extractFBMessageContentWithMentions(decoded.GetConsumerApplication(), decoded.Message)
		if body == "" && len(decrypted.Attachments) == 0 && len(protoAttachments) == 0 {
			if len(decrypted.Supplementals) == 0 {
				continue
			}
		}
		messageID := metadata.GetMessageID()
		senderID := metadata.GetSenderID()
		timestamp := decrypted.Message.TimestampMS
		if timestamp <= 0 {
			timestamp = metadata.GetTimestampMS()
		}
		outgoing := senderID == selfID
		latestEditTimestamp := int64(0)
		var latestEditBody string
		var latestEditMsg *waCommon.MessageText
		var reactions []archivedReaction
		revoked := false
		for _, supplemental := range decrypted.Supplementals {
			if supplemental == nil || supplemental.Message == nil {
				continue
			}
			supplementMetadata := supplemental.Message.GetMetadata()
			if supplementMetadata == nil {
				continue
			}
			supplementMessage, decodeErr := decodeEncryptedBackupMessage(supplemental.Message)
			if decodeErr != nil {
				return fmt.Errorf("decode encrypted history supplemental for %s: %w", messageID, decodeErr)
			}
			if supplementMessage == nil || supplementMessage.GetConsumerApplication() == nil {
				continue
			}
			if appData := supplementMessage.GetConsumerApplication().GetPayload().GetApplicationData(); appData != nil {
				if revoke := appData.GetRevoke(); revoke != nil {
					target := revoke.GetKey().GetID()
					if target == "" || target == messageID {
						revoked = true
						break
					}
				}
			}
			content := supplementMessage.GetConsumerApplication().GetPayload().GetContent()
			if content == nil {
				continue
			}
			if reaction := content.GetReactionMessage(); reaction != nil && (reaction.GetKey().GetID() == "" || reaction.GetKey().GetID() == messageID) {
				reactions = append(reactions, archivedReaction{actorID: supplementMetadata.GetSenderID(), emoji: reaction.GetText()})
			}
			if edit := content.GetEditMessage(); edit != nil && (edit.GetKey().GetID() == "" || edit.GetKey().GetID() == messageID) && supplementMetadata.GetSenderID() == senderID && edit.GetMessage() != nil && supplementMetadata.GetTimestampMS() > latestEditTimestamp {
				latestEditTimestamp = supplementMetadata.GetTimestampMS()
				latestEditBody = edit.GetMessage().GetText()
				latestEditMsg = edit.GetMessage()
			}
		}
		if revoked {
			if _, err := tx.ExecContext(ctx, `DELETE FROM message_attachments WHERE message_id=?`, messageID); err != nil {
				return err
			}
			if _, err := tx.ExecContext(ctx, `UPDATE messages SET body='',unsent=1 WHERE id=? AND thread_id=?`, messageID, threadID); err != nil {
				return err
			}
			inserted = true
			continue
		}
		if latestEditTimestamp > 0 {
			body = latestEditBody
			mentionsJSON = serializeEncryptedMentions(latestEditMsg, latestEditBody, latestEditBody)
		}
		replyID, replySender, replySnippet := encryptedReplyMetadata(decoded)
		if upsert == nil {
			// Avoid firing the FTS update trigger for an unchanged replay.
			upsert, err = tx.PrepareContext(ctx, `
                INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, reply_to_id, reply_to_sender_id, reply_to_snippet)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    sender_id=excluded.sender_id,
                    body=CASE WHEN messages.unsent=1 OR excluded.body='' THEN messages.body ELSE excluded.body END,
                    timestamp=excluded.timestamp,
                    outgoing=excluded.outgoing,
                    reply_to_id=COALESCE(NULLIF(excluded.reply_to_id,''),messages.reply_to_id),
                    reply_to_sender_id=COALESCE(NULLIF(excluded.reply_to_sender_id,''),messages.reply_to_sender_id),
                    reply_to_snippet=COALESCE(NULLIF(excluded.reply_to_snippet,''),messages.reply_to_snippet)
                WHERE messages.sender_id IS NOT excluded.sender_id
                   OR messages.timestamp IS NOT excluded.timestamp
                   OR messages.outgoing IS NOT excluded.outgoing
                   OR (excluded.body<>'' AND messages.body IS NOT excluded.body)
                   OR (excluded.reply_to_id<>'' AND messages.reply_to_id IS NOT excluded.reply_to_id)
                   OR (excluded.reply_to_sender_id<>'' AND messages.reply_to_sender_id IS NOT excluded.reply_to_sender_id)
                   OR (excluded.reply_to_snippet<>'' AND messages.reply_to_snippet IS NOT excluded.reply_to_snippet)`)
			if err != nil {
				return err
			}
			defer upsert.Close()
		}
		if _, err := upsert.ExecContext(ctx, messageID, threadID, senderID, body, timestamp, outgoing, replyID, replySender, replySnippet); err != nil {
			return err
		}
		if latestEditTimestamp > 0 {
			if _, err := tx.ExecContext(ctx, `UPDATE messages SET is_edited=1 WHERE id=?`, messageID); err != nil {
				return err
			}
			if err := syncdata.ReplaceMessageMentions(ctx, tx, messageID, mentionsJSON); err != nil {
				return err
			}
		} else if err := syncdata.PersistMessageMentions(ctx, tx, messageID, mentionsJSON); err != nil {
			return err
		}
		if _, seen := participants[senderID]; hasParticipantsTable && senderID != "" && senderID != selfID && !seen {
			participants[senderID] = struct{}{}
			if _, err := tx.ExecContext(ctx, `INSERT OR IGNORE INTO thread_participants (thread_id, contact_id, nickname) VALUES (?, ?, '')`, threadID, senderID); err != nil {
				return err
			}
		}
		for _, reaction := range reactions {
			if reaction.emoji == "" {
				if _, err := tx.ExecContext(ctx, `DELETE FROM reactions WHERE message_id=? AND actor_id=?`, messageID, reaction.actorID); err != nil {
					return err
				}
			} else if _, err := tx.ExecContext(ctx, `INSERT INTO reactions (message_id, actor_id, emoji, count) VALUES (?, ?, ?, 1) ON CONFLICT(message_id, actor_id) DO UPDATE SET emoji=excluded.emoji`, messageID, reaction.actorID, reaction.emoji); err != nil {
				return err
			}
		}
		protoByObjectID := make(map[string]e2eeAttachmentRecord, len(protoAttachments))
		for _, rec := range protoAttachments {
			if rec.ObjectID != "" {
				protoByObjectID[rec.ObjectID] = rec
			}
		}
		persistedIDs := make(map[string]struct{}, len(decrypted.Attachments)+len(protoAttachments))
		for index, attachment := range decrypted.Attachments {
			attachmentID := attachment.ObjectID
			if attachmentID == "" {
				attachmentID = messageID + ":" + strconv.Itoa(index)
			}
			rec, matched := protoByObjectID[attachment.ObjectID]
			if !matched && index < len(protoAttachments) {
				rec = protoAttachments[index]
			}
			if rec.Kind == "link" {
				attachmentID = messageID + ":link:" + strconv.Itoa(index)
			}
			if rec.ObjectID == "" && attachment.ObjectID != "" {
				rec.ObjectID = attachment.ObjectID
			}
			if rec.MimeType == "" {
				rec.MimeType = mimeFromURL(attachment.URL)
			}
			if rec.Kind == "" {
				rec.Kind = syncdata.InferAttachmentKind(rec.MimeType, "file")
			}
			if rec.ServerMediaType == "" {
				rec.ServerMediaType = rec.Kind
			}
			playableURL := ""
			if strings.HasPrefix(attachment.URL, "/") {
				rec.DirectPath = attachment.URL
			} else if strings.HasPrefix(attachment.URL, "https://") {
				playableURL = attachment.URL
			}
			if rec.ReceiverFetchID != "" && playableURL == "" {
				playableURL = "receiver-fetch://" + rec.ReceiverFetchID
			}
			if err := persistE2EEAttachment(ctx, tx, attachmentID, messageID, playableURL, rec); err != nil {
				return err
			}
			persistedIDs[attachmentID] = struct{}{}
		}
		for index, rec := range protoAttachments {
			attachmentID := rec.ObjectID
			if rec.Kind == "link" {
				attachmentID = messageID + ":link:" + strconv.Itoa(index)
			}
			if attachmentID == "" {
				attachmentID = messageID + ":proto:" + strconv.Itoa(index)
			}
			if _, exists := persistedIDs[attachmentID]; exists {
				continue
			}
			playableURL := ""
			if rec.ReceiverFetchID != "" {
				playableURL = "receiver-fetch://" + rec.ReceiverFetchID
			}
			if rec.DirectPath == "" && playableURL == "" && rec.Kind != "link" {
				continue
			}
			if err := persistE2EEAttachment(ctx, tx, attachmentID, messageID, playableURL, rec); err != nil {
				return err
			}
		}
		inserted = true
		preview := strings.TrimSpace(body)
		if preview == "" && (len(decrypted.Attachments) > 0 || len(protoAttachments) > 0) {
			attKind, attName := "", ""
			if len(protoAttachments) > 0 {
				attKind, attName = protoAttachments[0].Kind, protoAttachments[0].Filename
			}
			if derived, _, _ := domain.InferMessagePreview(body, attKind, attName); derived != "" {
				preview = derived
			} else {
				preview = "[Attachment]"
			}
		}
		if preview != "" && timestamp >= newestTimestamp {
			newestTimestamp = timestamp
			newestSnippet = preview
		}
	}
	if newestTimestamp > 0 && newestSnippet != "" {
		if _, err := tx.ExecContext(ctx, `UPDATE threads SET snippet=CASE WHEN ? >= updated_at OR (? >= 1000000000000 AND ?/1000 >= updated_at/1000) OR snippet='' THEN ? ELSE snippet END, updated_at=MAX(updated_at, ?) WHERE id=?`, newestTimestamp, newestTimestamp, newestTimestamp, newestSnippet, newestTimestamp, threadID); err != nil {
			return err
		}
	}
	if cursorKey != "" && schema.TxTableExists(ctx, tx, "thread_message_ranges") {
		hasMore := !cursor.Complete
		if cursor.Complete && schema.TxTableExists(ctx, tx, "thread_cutovers") {
			var openCount int
			if qErr := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM thread_cutovers WHERE e2ee_thread_id=? AND open_thread_id!=''`, threadID).Scan(&openCount); qErr == nil && openCount > 0 {
				hasMore = true
			}
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO thread_message_ranges (thread_id, has_more_before, updated_at) VALUES (?, ?, ?) ON CONFLICT(thread_id) DO UPDATE SET has_more_before=excluded.has_more_before, updated_at=excluded.updated_at`, threadID, hasMore, time.Now().UnixMilli()); err != nil {
			return err
		}
	}
	if inserted {
		if err := refreshThreadSnippet(ctx, tx, threadID); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM sync_events WHERE sequence <= COALESCE((SELECT MAX(sequence) - 10000 FROM sync_events), 0)`); err != nil {
			return err
		}
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value`, historyDeviceKey(userID), string(encodedDevice)); err != nil {
		return err
	}
	if cursorKey != "" {
		if _, err := tx.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value`, cursorKey, string(encodedCursor)); err != nil {
			return err
		}
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	if inserted && notifier != nil {
		notifier.Notify()
	}
	return nil
}

type archivedReaction struct {
	actorID string
	emoji   string
}

func decodeEncryptedBackupMessage(backup *waArmadilloBackupMessage.BackupMessage) (*events.FBMessage, error) {
	switch applicationPayload := backup.GetPayload().(type) {
	case *waArmadilloBackupMessage.BackupMessage_EncryptedTransportMessage:
		if len(applicationPayload.EncryptedTransportMessage) == 0 {
			return nil, errors.New("empty encrypted Messenger application payload")
		}
		var application waMsgApplication.MessageApplication
		if err := proto.Unmarshal(applicationPayload.EncryptedTransportMessage, &application); err != nil {
			return nil, err
		}
		decoded, err := whatsmeow.DecodeFBApplication(&application)
		if err != nil {
			return nil, err
		}
		return &decoded, nil
	case *waArmadilloBackupMessage.BackupMessage_EncryptedTransportEvent,
		*waArmadilloBackupMessage.BackupMessage_EncryptedTransportLocallyTransformedMessage,
		*waArmadilloBackupMessage.BackupMessage_MiTransportAdminMessage:
		// Non-message transport/admin entries are expected in archive pages and skipped cleanly (mautrix-meta backfill_e2ee.go).
		return nil, nil
	default:
		return nil, errors.New("missing encrypted Messenger archive payload")
	}
}

func encryptedBackfillStateKey(userID int64, threadID string) string {
	return "secure_history_backfill:" + strconv.FormatInt(userID, 10) + ":" + threadID
}
