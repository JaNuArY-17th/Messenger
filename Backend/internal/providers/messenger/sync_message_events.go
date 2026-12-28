package messenger

import (
	"context"
	"database/sql"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	syncdata "messenger-native/backend/internal/providers/messenger/syncdata"
	"strconv"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

func persistSyncMessages(ctx context.Context, tx *sql.Tx, batch *table.LSTable, selfUserID int64, mapThreadKey func(int64) int64, touchedThreads map[string]struct{}) error {
	var err error
	for _, edit := range batch.LSEditMessage {
		if edit.MessageID == "" {
			continue
		}
		if _, err = tx.ExecContext(ctx, `UPDATE messages SET body=?, is_edited=1 WHERE id=?`, edit.Text, edit.MessageID); err != nil {
			return err
		}
		if err = syncdata.ReplaceMessageMentions(ctx, tx, edit.MessageID, ""); err != nil {
			return err
		}
		if err := schema.TouchMessageThread(ctx, tx, touchedThreads, edit.MessageID); err != nil {
			return err
		}
	}
	for _, del := range batch.LSDeleteMessage {
		if del.MessageId == "" {
			continue
		}
		if _, err = tx.ExecContext(ctx, `UPDATE messages SET unsent=1, body='' WHERE id=?`, del.MessageId); err != nil {
			return err
		}
		if err := schema.TouchMessageThread(ctx, tx, touchedThreads, del.MessageId); err != nil {
			return err
		}
	}
	// Pin events describe the thread's shared Messenger pins.
	for _, clear := range batch.LSClearPinnedMessages {
		threadID := strconv.FormatInt(mapThreadKey(clear.ThreadKey), 10)
		if _, err = tx.ExecContext(ctx, `DELETE FROM pinned_messages WHERE thread_id=?`, threadID); err != nil {
			return err
		}
		touchedThreads[threadID] = struct{}{}
	}
	for _, pin := range batch.LSSetPinnedMessage {
		if pin.ThreadKey == 0 || pin.MessageId == "" {
			continue
		}
		threadID := strconv.FormatInt(mapThreadKey(pin.ThreadKey), 10)
		if _, err = tx.ExecContext(ctx, `INSERT INTO pinned_messages (thread_id,message_id,pinned_at) VALUES (?,?,?) ON CONFLICT(thread_id,message_id) DO UPDATE SET pinned_at=excluded.pinned_at`, threadID, pin.MessageId, pin.PinnedTimestampMs); err != nil {
			return err
		}
		touchedThreads[threadID] = struct{}{}
	}
	for _, message := range batch.LSInsertMessage {
		threadKey := mapThreadKey(message.ThreadKey)
		touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
		if err = syncdata.PersistMessageWithReply(ctx, tx, message.MessageId, threadKey, message.SenderId, message.Text, message.TimestampMs, message.SendStatus, selfUserID, message.ReplySourceId, message.ReplyToUserId, firstNonEmpty(message.ReplyMessageText, message.ReplySnippet)); err != nil {
			return err
		}
		if err = syncdata.PersistMessageStickerID(ctx, tx, message.MessageId, message.StickerId); err != nil {
			return err
		}
		if err = syncdata.PersistMessageMentions(ctx, tx, message.MessageId, serializeLightspeedMentions(message.MentionIds, message.MentionOffsets, message.MentionLengths, message.MentionTypes)); err != nil {
			return err
		}
		if err = syncdata.PersistMessageAdminFlag(ctx, tx, message.MessageId, message.IsAdminMessage); err != nil {
			return err
		}
	}
	for _, message := range batch.LSUpsertMessage {
		threadKey := mapThreadKey(message.ThreadKey)
		touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
		if err = syncdata.PersistMessageWithReply(ctx, tx, message.MessageId, threadKey, message.SenderId, message.Text, message.TimestampMs, message.SendStatus, selfUserID, message.ReplySourceId, message.ReplyToUserId, firstNonEmpty(message.ReplyMessageText, message.ReplySnippet)); err != nil {
			return err
		}
		if err = syncdata.PersistMessageStickerID(ctx, tx, message.MessageId, message.StickerId); err != nil {
			return err
		}
		if err = syncdata.PersistMessageMentions(ctx, tx, message.MessageId, serializeLightspeedMentions(message.MentionIds, message.MentionOffsets, message.MentionLengths, message.MentionTypes)); err != nil {
			return err
		}
		if err = syncdata.PersistMessageAdminFlag(ctx, tx, message.MessageId, message.IsAdminMessage); err != nil {
			return err
		}
	}
	for _, message := range batch.LSDeleteThenInsertMessage {
		threadKey := mapThreadKey(message.ThreadKey)
		if message.IsUnsent {
			if message.MessageId == "" {
				continue
			}
			if _, err = tx.ExecContext(ctx, `UPDATE messages SET unsent=1, body='' WHERE id=?`, message.MessageId); err != nil {
				return err
			}
			if threadKey != 0 {
				touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
			}
			if err := schema.TouchMessageThread(ctx, tx, touchedThreads, message.MessageId); err != nil {
				return err
			}
			continue
		}
		touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
		if err = syncdata.PersistMessageWithReply(ctx, tx, message.MessageId, threadKey, message.SenderId, message.Text, message.TimestampMs, message.SendStatus, selfUserID, message.ReplySourceId, message.ReplyToUserId, firstNonEmpty(message.ReplyMessageText, message.ReplySnippet)); err != nil {
			return err
		}
		if err = syncdata.PersistMessageStickerID(ctx, tx, message.MessageId, message.StickerId); err != nil {
			return err
		}
		if err = syncdata.PersistMessageMentions(ctx, tx, message.MessageId, serializeLightspeedMentions(message.MentionIds, message.MentionOffsets, message.MentionLengths, message.MentionTypes)); err != nil {
			return err
		}
		if err = syncdata.PersistMessageAdminFlag(ctx, tx, message.MessageId, message.IsAdminMessage); err != nil {
			return err
		}
	}
	hasReadReceipts := schema.TxTableExists(ctx, tx, "thread_read_receipts")
	for _, reaction := range batch.LSUpsertReaction {
		if err := schema.TouchMessageThread(ctx, tx, touchedThreads, reaction.MessageId); err != nil {
			return err
		}
		if _, err = tx.ExecContext(ctx, `INSERT INTO reactions (message_id, actor_id, emoji, count) VALUES (?, ?, ?, 1) ON CONFLICT(message_id, actor_id) DO UPDATE SET emoji=excluded.emoji`, reaction.MessageId, strconv.FormatInt(reaction.ActorId, 10), reaction.Reaction); err != nil {
			return err
		}
		if hasReadReceipts && reaction.ActorId > 0 && (selfUserID == 0 || reaction.ActorId != selfUserID) {
			var msgThreadID string
			var msgTs int64
			if err := tx.QueryRowContext(ctx, `SELECT thread_id, timestamp FROM messages WHERE id=? LIMIT 1`, reaction.MessageId).Scan(&msgThreadID, &msgTs); err == nil && msgThreadID != "" && msgTs > 0 {
				_, _ = tx.ExecContext(ctx, `INSERT INTO thread_read_receipts (thread_id, contact_id, read_at) VALUES (?, ?, ?) ON CONFLICT(thread_id, contact_id) DO UPDATE SET read_at=MAX(thread_read_receipts.read_at, excluded.read_at)`, msgThreadID, strconv.FormatInt(reaction.ActorId, 10), msgTs)
			}
		}
	}
	return nil
}
