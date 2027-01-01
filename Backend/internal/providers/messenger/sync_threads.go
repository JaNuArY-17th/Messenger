package messenger

import (
	"context"
	"database/sql"
	"log"
	"messenger-native/backend/internal/providers/messenger/mapping"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	syncdata "messenger-native/backend/internal/providers/messenger/syncdata"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

func persistSyncThreads(ctx context.Context, tx *sql.Tx, batch *table.LSTable, selfUserID int64, mapThreadKey func(int64) int64, touchedThreads map[string]struct{}, typingTouchedThreads map[string]struct{}, preserveExistingTheme bool) error {
	var err error
	for _, theme := range batch.LSUpsertTheme {
		if err = persistTheme(ctx, tx, theme); err != nil {
			return err
		}
	}
	for _, gradient := range batch.LSUpsertGradientColor {
		if err = persistThemeGradient(ctx, tx, gradient); err != nil {
			return err
		}
	}
	for _, thread := range batch.LSDeleteThenInsertThread {
		threadKey := mapThreadKey(thread.ThreadKey)
		touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
		avatarURL := mapping.AvatarURLForDisplay(strings.TrimSpace(thread.ThreadPictureUrl), strings.TrimSpace(thread.ThreadPictureUrlFallback))
		rawFolder := strings.TrimSpace(thread.FolderName)
		isE2EE := thread.ThreadType.IsWhatsApp() || threadKey != thread.ThreadKey
		if _, err = tx.ExecContext(ctx, `INSERT INTO threads (id, title, snippet, avatar_url, updated_at, unread, folder, last_read_at, is_group, is_e2ee) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET title=CASE WHEN excluded.title='' THEN threads.title ELSE excluded.title END, snippet=CASE WHEN excluded.snippet!='' AND (excluded.updated_at >= threads.updated_at OR threads.snippet='') THEN excluded.snippet ELSE threads.snippet END, avatar_url=CASE WHEN excluded.avatar_url='' THEN threads.avatar_url ELSE excluded.avatar_url END, updated_at=MAX(threads.updated_at, excluded.updated_at), unread=CASE WHEN excluded.updated_at < threads.updated_at AND threads.updated_at > 0 THEN threads.unread WHEN threads.last_read_at>=excluded.updated_at AND excluded.updated_at>0 THEN 0 ELSE excluded.unread END, folder=CASE WHEN ? != '' AND (excluded.updated_at >= threads.updated_at OR threads.updated_at=0) THEN excluded.folder ELSE threads.folder END, last_read_at=MAX(threads.last_read_at, excluded.last_read_at), is_group=excluded.is_group, is_e2ee=MAX(threads.is_e2ee, excluded.is_e2ee)`,
			strconv.FormatInt(threadKey, 10), thread.ThreadName, thread.Snippet, avatarURL, thread.LastActivityTimestampMs, thread.UnreadMessageCount > 0, schema.NormalizeFolder(rawFolder), thread.LastReadWatermarkTimestampMs, !thread.ThreadType.IsOneToOne(), isE2EE, rawFolder); err != nil {
			return err
		}
		// Only the full thread payload carries Meta's unread message count.
		// Partial thread updates must leave the last confirmed count intact.
		if thread.LastActivityTimestampMs > 0 {
			if _, err = tx.ExecContext(ctx, `UPDATE threads SET unread_message_count=?, unread_snapshot_at=?
				WHERE id=? AND unread_snapshot_at<=?`, thread.UnreadMessageCount, thread.LastActivityTimestampMs,
				strconv.FormatInt(threadKey, 10), thread.LastActivityTimestampMs); err != nil {
				return err
			}
		}
		// Hybrid/E2EE snapshots and head-gap CreateThreadTask responses can omit theme fields even when the underlying chat has a theme.
		clearEmptyTheme := !preserveExistingTheme && !thread.ThreadType.IsWhatsApp() && threadKey == thread.ThreadKey
		if err = persistThreadTheme(ctx, tx, threadKey, thread.ThemeFbid, thread.OutgoingBubbleColor, clearEmptyTheme); err != nil {
			return err
		}
		if err = persistThreadEmoji(ctx, tx, threadKey, thread.CustomEmoji, thread.CustomEmojiImageUrl, true); err != nil {
			return err
		}
	}
	for _, thread := range batch.LSUpdateOrInsertThread {
		threadKey := mapThreadKey(thread.ThreadKey)
		touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
		avatarURL := mapping.AvatarURLForDisplay(strings.TrimSpace(thread.ThreadPictureUrl), strings.TrimSpace(thread.ThreadPictureUrlFallback))
		rawFolder := strings.TrimSpace(thread.FolderName)
		isE2EE := thread.ThreadType.IsWhatsApp() || threadKey != thread.ThreadKey
		if _, err = tx.ExecContext(ctx, `INSERT INTO threads (id, title, snippet, avatar_url, updated_at, unread, folder, last_read_at, is_group, is_e2ee) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET title=CASE WHEN excluded.title='' THEN threads.title ELSE excluded.title END, snippet=CASE WHEN excluded.snippet!='' AND (excluded.updated_at >= threads.updated_at OR threads.snippet='') THEN excluded.snippet ELSE threads.snippet END, avatar_url=CASE WHEN excluded.avatar_url='' THEN threads.avatar_url ELSE excluded.avatar_url END, updated_at=MAX(threads.updated_at, excluded.updated_at), folder=CASE WHEN ? != '' AND (excluded.updated_at >= threads.updated_at OR threads.updated_at=0) THEN excluded.folder ELSE threads.folder END, last_read_at=MAX(threads.last_read_at, excluded.last_read_at), is_group=excluded.is_group, is_e2ee=MAX(threads.is_e2ee, excluded.is_e2ee)`,
			strconv.FormatInt(threadKey, 10), thread.ThreadName, thread.Snippet, avatarURL, thread.LastActivityTimestampMs, schema.NormalizeFolder(rawFolder), thread.LastReadWatermarkTimestampMs, !thread.ThreadType.IsOneToOne(), isE2EE, rawFolder); err != nil {
			return err
		}
		if err = persistThreadTheme(ctx, tx, threadKey, thread.ThemeFbid, thread.OutgoingBubbleColor, false); err != nil {
			return err
		}
		if err = persistThreadEmoji(ctx, tx, threadKey, thread.CustomEmoji, thread.CustomEmojiImageUrl, false); err != nil {
			return err
		}
	}
	// Palette updates can arrive independently of thread metadata.
	for _, theme := range batch.LSUpsertTheme {
		if theme != nil {
			if err = touchThemeThreads(ctx, tx, touchedThreads, theme.Fbid); err != nil {
				return err
			}
		}
	}
	for _, gradient := range batch.LSUpsertGradientColor {
		if gradient != nil {
			if err = touchThemeThreads(ctx, tx, touchedThreads, gradient.ThemeFbid); err != nil {
				return err
			}
		}
	}
	for _, update := range batch.LSUpdateThreadTheme {
		if update == nil || update.ThreadKey == 0 {
			continue
		}
		threadID := strconv.FormatInt(mapThreadKey(update.ThreadKey), 10)
		touchedThreads[threadID] = struct{}{}
	}
	for _, img := range batch.LSSetThreadImageURL {
		if img.ThreadKey == 0 {
			continue
		}
		avatarURL := mapping.AvatarURLForDisplay(strings.TrimSpace(img.ImageURL), strings.TrimSpace(img.ImageFallbackURL))
		if avatarURL == "" {
			continue
		}
		threadID := strconv.FormatInt(mapThreadKey(img.ThreadKey), 10)
		touchedThreads[threadID] = struct{}{}
		if _, err = tx.ExecContext(ctx, `UPDATE threads SET avatar_url=? WHERE id=?`, avatarURL, threadID); err != nil {
			return err
		}
	}
	for _, rename := range batch.LSSyncUpdateThreadName {
		if rename.ThreadKey == 0 {
			continue
		}
		name := firstNonEmpty(strings.TrimSpace(rename.ThreadName), strings.TrimSpace(rename.ThreadName1))
		if name == "" {
			continue
		}
		threadID := strconv.FormatInt(mapThreadKey(rename.ThreadKey), 10)
		touchedThreads[threadID] = struct{}{}
		if _, err = tx.ExecContext(ctx, `UPDATE threads SET title=? WHERE id=?`, name, threadID); err != nil {
			return err
		}
	}
	if err = persistContactsAndParticipants(ctx, tx, batch, selfUserID, mapThreadKey, touchedThreads); err != nil {
		return err
	}
	for _, snippet := range batch.LSUpdateThreadSnippet {
		threadKey := mapThreadKey(snippet.ThreadKey)
		touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
		if _, err = tx.ExecContext(ctx, `UPDATE threads SET snippet=? WHERE id=?`, snippet.Snippet, strconv.FormatInt(threadKey, 10)); err != nil {
			return err
		}
	}
	for _, thread := range batch.LSMoveThreadToArchivedFolder {
		threadKey := mapThreadKey(thread.ThreadKey)
		threadID := strconv.FormatInt(threadKey, 10)
		touchedThreads[threadID] = struct{}{}
		if _, err = tx.ExecContext(ctx, `UPDATE threads SET folder='archived' WHERE id=?`, threadID); err != nil {
			return err
		}
	}
	for _, thread := range batch.LSDeleteThread {
		threadKey := mapThreadKey(thread.ThreadKey)
		threadID := strconv.FormatInt(threadKey, 10)
		touchedThreads[threadID] = struct{}{}
		if err = deleteThreadCascade(ctx, tx, threadID); err != nil {
			return err
		}
	}
	for _, receipt := range batch.LSUpdateReadReceipt {
		if receipt.ThreadKey == 0 || receipt.ContactId == 0 {
			continue
		}
		threadID := strconv.FormatInt(mapThreadKey(receipt.ThreadKey), 10)
		touchedThreads[threadID] = struct{}{}
		watermark := receipt.ReadWatermarkTimestampMs
		if watermark <= 0 {
			watermark = receipt.ReadActionTimestampMs
		}
		if selfUserID != 0 && receipt.ContactId == selfUserID {
			if _, err = tx.ExecContext(ctx, `UPDATE threads SET unread=CASE WHEN updated_at<=? OR (? >= 1000000000000 AND ?/1000 >= updated_at/1000) THEN 0 ELSE unread END, last_read_at=MAX(last_read_at, ?) WHERE id=?`, watermark, watermark, watermark, watermark, threadID); err != nil {
				return err
			}
		} else if watermark > 0 {
			log.Printf("messenger_read_receipt source=lightspeed thread=%s read_at=%d", threadID, watermark)
			if _, err = tx.ExecContext(ctx, `INSERT INTO thread_read_receipts (thread_id, contact_id, read_at) VALUES (?, ?, ?) ON CONFLICT(thread_id, contact_id) DO UPDATE SET read_at=MAX(thread_read_receipts.read_at, excluded.read_at)`, threadID, strconv.FormatInt(receipt.ContactId, 10), watermark); err != nil {
				return err
			}
		}
	}
	for _, receipt := range batch.LSUpdateDeliveryReceipt {
		if receipt.ThreadKey == 0 || receipt.ContactId == 0 || receipt.DeliveredWatermarkTimestampMs <= 0 {
			continue
		}
		if selfUserID != 0 && receipt.ContactId == selfUserID {
			continue
		}
		threadID := strconv.FormatInt(mapThreadKey(receipt.ThreadKey), 10)
		touchedThreads[threadID] = struct{}{}
		if _, err = tx.ExecContext(ctx, `INSERT INTO thread_delivery_receipts (thread_id, contact_id, delivered_at) VALUES (?, ?, ?) ON CONFLICT(thread_id, contact_id) DO UPDATE SET delivered_at=MAX(thread_delivery_receipts.delivered_at, excluded.delivered_at)`, threadID, strconv.FormatInt(receipt.ContactId, 10), receipt.DeliveredWatermarkTimestampMs); err != nil {
			return err
		}
	}
	for _, typing := range batch.LSUpdateTypingIndicator {
		if typing.SenderId == selfUserID {
			continue
		}
		threadID := strconv.FormatInt(mapThreadKey(typing.ThreadKey), 10)
		typingTouchedThreads[threadID] = struct{}{}
		if typing.IsTyping {
			_, err = tx.ExecContext(ctx, `INSERT INTO typing_indicators (thread_id, sender_id, expires_at) VALUES (?, ?, ?) ON CONFLICT(thread_id, sender_id) DO UPDATE SET expires_at=excluded.expires_at`, threadID, strconv.FormatInt(typing.SenderId, 10), time.Now().Add(8*time.Second).UnixMilli())
		} else {
			_, err = tx.ExecContext(ctx, `DELETE FROM typing_indicators WHERE thread_id=? AND sender_id=?`, threadID, strconv.FormatInt(typing.SenderId, 10))
		}
		if err != nil {
			return err
		}
	}
	for _, thread := range batch.LSUpdateOrInsertThread {
		if err = syncdata.PersistMute(ctx, tx, mapThreadKey(thread.ThreadKey), thread.MuteExpireTimeMs); err != nil {
			return err
		}
	}
	for _, thread := range batch.LSDeleteThenInsertThread {
		if err = syncdata.PersistMute(ctx, tx, mapThreadKey(thread.ThreadKey), thread.MuteExpireTimeMs); err != nil {
			return err
		}
	}
	for _, mute := range batch.LSUpdateThreadMuteSetting {
		threadKey := mapThreadKey(mute.ThreadKey)
		touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
		if err = syncdata.PersistMute(ctx, tx, threadKey, mute.MuteExpireTimeMS); err != nil {
			return err
		}
	}

	return nil
}
