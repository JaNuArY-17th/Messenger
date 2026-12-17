package main

import (
	"context"
	"database/sql"
	"errors"
	"strconv"
	"strings"
	"sync"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

type eventNotifier struct {
	mu      sync.Mutex
	changed chan struct{}
}

func newEventNotifier() *eventNotifier {
	return &eventNotifier{changed: make(chan struct{})}
}

func (notifier *eventNotifier) snapshot() <-chan struct{} {
	notifier.mu.Lock()
	defer notifier.mu.Unlock()
	return notifier.changed
}

func (notifier *eventNotifier) notify() {
	notifier.mu.Lock()
	close(notifier.changed)
	notifier.changed = make(chan struct{})
	notifier.mu.Unlock()
}

func persistLocalThreadMutation(ctx context.Context, db *sql.DB, notifier *eventNotifier, threadID string, update func(*sql.Tx) error) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err := enforceTransactionAccountScope(ctx, tx); err != nil {
		return err
	}
	var exists int
	if err := tx.QueryRowContext(ctx, `SELECT 1 FROM threads WHERE id=?`, threadID).Scan(&exists); err != nil {
		return err
	}
	if err := update(tx); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `DELETE FROM sync_events WHERE sequence <= COALESCE((SELECT MAX(sequence) - 10000 FROM sync_events), 0)`); err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	if notifier != nil {
		notifier.notify()
	}
	return nil
}

func enforceTransactionAccountScope(ctx context.Context, tx *sql.Tx) error {
	expectedAccountID := accountIDFromContext(ctx)
	if expectedAccountID == "" {
		return nil
	}
	var storedAccountID string
	if err := tx.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key='messenger_user_id'`).Scan(&storedAccountID); err != nil {
		return err
	}
	if storedAccountID != expectedAccountID {
		return errors.New("Messenger account changed while request was in progress")
	}
	return nil
}

func persistLocalReadState(ctx context.Context, db *sql.DB, notifier *eventNotifier, threadID string, watermark int64) error {
	return persistLocalThreadMutation(ctx, db, notifier, threadID, func(tx *sql.Tx) error {
		result, err := tx.ExecContext(ctx, `UPDATE threads SET unread=0, last_read_at=MAX(last_read_at, ?) WHERE id=?`, watermark, threadID)
		if err != nil {
			return err
		}
		count, err := result.RowsAffected()
		if err != nil {
			return err
		}
		if count == 0 {
			return sql.ErrNoRows
		}
		return nil
	})
}

func persistLocalMuteState(ctx context.Context, db *sql.DB, notifier *eventNotifier, threadID string, muted bool) error {
	return persistLocalThreadMutation(ctx, db, notifier, threadID, func(tx *sql.Tx) error {
		if muted {
			_, err := tx.ExecContext(ctx, `INSERT INTO thread_mutes (thread_id, muted) VALUES (?, 1) ON CONFLICT(thread_id) DO UPDATE SET muted=1`, threadID)
			return err
		}
		_, err := tx.ExecContext(ctx, `DELETE FROM thread_mutes WHERE thread_id=?`, threadID)
		return err
	})
}

func persistTable(ctx context.Context, db *sql.DB, batch *table.LSTable, notifiers ...*eventNotifier) error {
	return persistTableWithRemap(ctx, db, batch, nil, notifiers...)
}

func persistTableWithRemap(ctx context.Context, db *sql.DB, batch *table.LSTable, extraRemap map[int64]int64, notifiers ...*eventNotifier) error {
	if batch == nil {
		return nil
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err := enforceTransactionAccountScope(ctx, tx); err != nil {
		return err
	}
	touchedThreads := make(map[string]struct{})
	typingTouchedThreads := make(map[string]struct{})
	var selfUserID int64
	var storedUserID string
	if err := tx.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key='messenger_user_id'`).Scan(&storedUserID); err == nil {
		selfUserID, _ = strconv.ParseInt(storedUserID, 10, 64)
	} else if err != sql.ErrNoRows {
		return err
	}

	hasHybridTable := txTableExists(ctx, tx, "hybrid_thread_mappings")
	hasCutoverTable := txTableExists(ctx, tx, "thread_cutovers")

	waThreadMap := make(map[int64]int64, len(batch.LSVerifyHybridThreadExists)+len(batch.LSUpdateThreadAuthorityAndMappingWithOTIDFromJID)+len(extraRemap))
	if hasHybridTable {
		rows, qErr := tx.QueryContext(ctx, `SELECT fb_thread_key, wa_thread_jid FROM hybrid_thread_mappings`)
		if qErr != nil {
			return qErr
		}
		for rows.Next() {
			var fbStr, waStr string
			if scanErr := rows.Scan(&fbStr, &waStr); scanErr != nil {
				_ = rows.Close()
				return scanErr
			}
			fbID, fbErr := strconv.ParseInt(fbStr, 10, 64)
			waID, waErr := strconv.ParseInt(waStr, 10, 64)
			if fbErr == nil && waErr == nil && fbID != 0 && waID != 0 {
				waThreadMap[fbID] = waID
			}
		}
		if rowsErr := rows.Err(); rowsErr != nil {
			_ = rows.Close()
			return rowsErr
		}
		if closeErr := rows.Close(); closeErr != nil {
			return closeErr
		}
	}
	for k, v := range extraRemap {
		if k != 0 && v != 0 {
			waThreadMap[k] = v
		}
	}
	nowMS := time.Now().UnixMilli()
	for _, mapping := range batch.LSUpdateThreadAuthorityAndMappingWithOTIDFromJID {
		if mapping.ThreadKey != 0 && mapping.ThreadJID != 0 {
			waThreadMap[mapping.ThreadKey] = mapping.ThreadJID
			if hasHybridTable {
				if _, err = tx.ExecContext(ctx, `INSERT INTO hybrid_thread_mappings (fb_thread_key, wa_thread_jid, thread_type, updated_at) VALUES (?, ?, 0, ?) ON CONFLICT(fb_thread_key) DO UPDATE SET wa_thread_jid=excluded.wa_thread_jid, updated_at=excluded.updated_at`,
					strconv.FormatInt(mapping.ThreadKey, 10), strconv.FormatInt(mapping.ThreadJID, 10), nowMS); err != nil {
					return err
				}
			}
		}
	}
	isOneToOneHybrid := make(map[int64]bool, len(batch.LSVerifyHybridThreadExists))
	for _, mapping := range batch.LSVerifyHybridThreadExists {
		if mapping.ThreadKey != 0 && mapping.ThreadJID != 0 {
			waThreadMap[mapping.ThreadKey] = mapping.ThreadJID
			isOneToOneHybrid[mapping.ThreadKey] = !mapping.IsGroupThread || mapping.ThreadType.IsOneToOne()
			if hasHybridTable {
				if _, err = tx.ExecContext(ctx, `INSERT INTO hybrid_thread_mappings (fb_thread_key, wa_thread_jid, thread_type, updated_at) VALUES (?, ?, ?, ?) ON CONFLICT(fb_thread_key) DO UPDATE SET wa_thread_jid=excluded.wa_thread_jid, thread_type=CASE WHEN excluded.thread_type!=0 THEN excluded.thread_type ELSE hybrid_thread_mappings.thread_type END, updated_at=excluded.updated_at`,
					strconv.FormatInt(mapping.ThreadKey, 10), strconv.FormatInt(mapping.ThreadJID, 10), int64(mapping.ThreadType), nowMS); err != nil {
					return err
				}
			}
		}
	}
	if hasCutoverTable {
		for _, cutover := range batch.LSCreateOpenToE2EEThreadLink {
			if cutover.OpenThreadID != 0 && cutover.ArmadilloThreadID != 0 {
				if _, err = tx.ExecContext(ctx, `INSERT INTO thread_cutovers (e2ee_thread_id, open_thread_id, show_open_history, timestamp_ms) VALUES (?, ?, ?, ?) ON CONFLICT(e2ee_thread_id) DO UPDATE SET open_thread_id=excluded.open_thread_id, show_open_history=excluded.show_open_history, timestamp_ms=MAX(thread_cutovers.timestamp_ms, excluded.timestamp_ms)`,
					strconv.FormatInt(cutover.ArmadilloThreadID, 10), strconv.FormatInt(cutover.OpenThreadID, 10), cutover.ShowOpenMessageHistory, cutover.TimestampMS); err != nil {
					return err
				}
			}
		}
	}
	mapThreadKey := func(fbKey int64) int64 {
		if waKey, ok := waThreadMap[fbKey]; ok {
			return waKey
		}
		return fbKey
	}
	type preservedThreadMeta struct {
		title     string
		avatarURL string
		snippet   string
	}
	preservedByWA := make(map[int64]preservedThreadMeta)
	hasContactsForMigrate := txTableExists(ctx, tx, "contacts")
	hasParticipantsForMigrate := txTableExists(ctx, tx, "thread_participants")
	for fbKey, waKey := range waThreadMap {
		if fbKey == waKey {
			continue
		}
		if _, isExplicitExtra := extraRemap[fbKey]; isExplicitExtra {
			continue
		}
		fbStr := strconv.FormatInt(fbKey, 10)
		waStr := strconv.FormatInt(waKey, 10)
		var oldTitle, oldAvatar, oldSnippet string
		if hasContactsForMigrate {
			_ = tx.QueryRowContext(ctx, `SELECT title, avatar_url, snippet FROM threads WHERE id=?`, fbStr).Scan(&oldTitle, &oldAvatar, &oldSnippet)
		} else {
			_ = tx.QueryRowContext(ctx, `SELECT title, snippet FROM threads WHERE id=?`, fbStr).Scan(&oldTitle, &oldSnippet)
		}
		if oldTitle != "" || oldAvatar != "" || oldSnippet != "" {
			preservedByWA[waKey] = preservedThreadMeta{title: oldTitle, avatarURL: oldAvatar, snippet: oldSnippet}
		}
		if hasParticipantsForMigrate {
			_, _ = tx.ExecContext(ctx, `UPDATE OR IGNORE thread_participants SET thread_id=? WHERE thread_id=?`, waStr, fbStr)
			_, _ = tx.ExecContext(ctx, `DELETE FROM thread_participants WHERE thread_id=?`, fbStr)
			isOneToOne, knownType := isOneToOneHybrid[fbKey]
			if !knownType {
				var isGroupInt int
				if scanErr := tx.QueryRowContext(ctx, `SELECT is_group FROM threads WHERE id IN (?, ?) LIMIT 1`, fbStr, waStr).Scan(&isGroupInt); scanErr == nil {
					isOneToOne = isGroupInt == 0
					knownType = true
				}
			}
			if (isOneToOne || !knownType) && fbKey > 0 {
				_, _ = tx.ExecContext(ctx, `INSERT OR IGNORE INTO thread_participants (thread_id, contact_id, nickname) VALUES (?, ?, '')`, waStr, fbStr)
			}
		}
		_, _ = tx.ExecContext(ctx, `UPDATE OR IGNORE messages SET thread_id=? WHERE thread_id=?`, waStr, fbStr)
		_, _ = tx.ExecContext(ctx, `UPDATE OR IGNORE thread_themes SET thread_id=? WHERE thread_id=?`, waStr, fbStr)
		if _, err = tx.ExecContext(ctx, `DELETE FROM threads WHERE id=?`, fbStr); err != nil {
			return err
		}
		touchedThreads[waStr] = struct{}{}
	}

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
		avatarURL := avatarURLForDisplay(strings.TrimSpace(thread.ThreadPictureUrl), strings.TrimSpace(thread.ThreadPictureUrlFallback))
		if _, err = tx.ExecContext(ctx, `INSERT INTO threads (id, title, snippet, avatar_url, updated_at, unread, folder, last_read_at, is_group, is_e2ee) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET title=CASE WHEN excluded.title='' THEN threads.title ELSE excluded.title END, snippet=CASE WHEN excluded.snippet='' THEN threads.snippet ELSE excluded.snippet END, avatar_url=CASE WHEN excluded.avatar_url='' THEN threads.avatar_url ELSE excluded.avatar_url END, updated_at=MAX(threads.updated_at, excluded.updated_at), unread=excluded.unread, folder=excluded.folder, last_read_at=excluded.last_read_at, is_group=excluded.is_group, is_e2ee=excluded.is_e2ee`,
			strconv.FormatInt(threadKey, 10), thread.ThreadName, thread.Snippet, avatarURL, thread.LastActivityTimestampMs, thread.UnreadMessageCount > 0, normalizeFolder(thread.FolderName), thread.LastReadWatermarkTimestampMs, !thread.ThreadType.IsOneToOne(), thread.ThreadType.IsWhatsApp()); err != nil {
			return err
		}
		if err = persistThreadTheme(ctx, tx, threadKey, thread.ThemeFbid, thread.OutgoingBubbleColor); err != nil {
			return err
		}
	}
	for _, thread := range batch.LSUpdateOrInsertThread {
		threadKey := mapThreadKey(thread.ThreadKey)
		touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
		avatarURL := avatarURLForDisplay(strings.TrimSpace(thread.ThreadPictureUrl), strings.TrimSpace(thread.ThreadPictureUrlFallback))
		if _, err = tx.ExecContext(ctx, `INSERT INTO threads (id, title, snippet, avatar_url, updated_at, unread, folder, last_read_at, is_group, is_e2ee) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET title=CASE WHEN excluded.title='' THEN threads.title ELSE excluded.title END, snippet=CASE WHEN excluded.snippet='' THEN threads.snippet ELSE excluded.snippet END, avatar_url=CASE WHEN excluded.avatar_url='' THEN threads.avatar_url ELSE excluded.avatar_url END, updated_at=MAX(threads.updated_at, excluded.updated_at), folder=excluded.folder, last_read_at=MAX(threads.last_read_at, excluded.last_read_at), is_group=excluded.is_group, is_e2ee=excluded.is_e2ee`,
			strconv.FormatInt(threadKey, 10), thread.ThreadName, thread.Snippet, avatarURL, thread.LastActivityTimestampMs, normalizeFolder(thread.FolderName), thread.LastReadWatermarkTimestampMs, !thread.ThreadType.IsOneToOne(), thread.ThreadType.IsWhatsApp()); err != nil {
			return err
		}
		if err = persistThreadTheme(ctx, tx, threadKey, thread.ThemeFbid, thread.OutgoingBubbleColor); err != nil {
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
		avatarURL := avatarURLForDisplay(strings.TrimSpace(img.ImageURL), strings.TrimSpace(img.ImageFallbackURL))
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
	for _, thread := range batch.LSDeleteThread {
		threadKey := mapThreadKey(thread.ThreadKey)
		touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
		if _, err = tx.ExecContext(ctx, `DELETE FROM threads WHERE id=?`, strconv.FormatInt(threadKey, 10)); err != nil {
			return err
		}
	}
	for _, receipt := range batch.LSUpdateReadReceipt {
		if receipt.ThreadKey == 0 || receipt.ContactId == 0 {
			continue
		}
		threadID := strconv.FormatInt(mapThreadKey(receipt.ThreadKey), 10)
		touchedThreads[threadID] = struct{}{}
		if selfUserID != 0 && receipt.ContactId == selfUserID {
			if _, err = tx.ExecContext(ctx, `UPDATE threads SET unread=0, last_read_at=MAX(last_read_at, ?) WHERE id=?`, receipt.ReadWatermarkTimestampMs, threadID); err != nil {
				return err
			}
		} else if receipt.ReadWatermarkTimestampMs > 0 {
			if _, err = tx.ExecContext(ctx, `INSERT INTO thread_read_receipts (thread_id, contact_id, read_at) VALUES (?, ?, ?) ON CONFLICT(thread_id, contact_id) DO UPDATE SET read_at=MAX(thread_read_receipts.read_at, excluded.read_at)`, threadID, strconv.FormatInt(receipt.ContactId, 10), receipt.ReadWatermarkTimestampMs); err != nil {
				return err
			}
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
		if err = persistMute(ctx, tx, mapThreadKey(thread.ThreadKey), thread.MuteExpireTimeMs); err != nil {
			return err
		}
	}
	for _, thread := range batch.LSDeleteThenInsertThread {
		if err = persistMute(ctx, tx, mapThreadKey(thread.ThreadKey), thread.MuteExpireTimeMs); err != nil {
			return err
		}
	}
	for _, mute := range batch.LSUpdateThreadMuteSetting {
		if err = persistMute(ctx, tx, mapThreadKey(mute.ThreadKey), mute.MuteExpireTimeMS); err != nil {
			return err
		}
	}

	for _, edit := range batch.LSEditMessage {
		if edit.MessageID == "" {
			continue
		}
		if _, err = tx.ExecContext(ctx, `UPDATE messages SET body=?, is_edited=1 WHERE id=?`, edit.Text, edit.MessageID); err != nil {
			return err
		}
		if err := touchMessageThread(ctx, tx, touchedThreads, edit.MessageID); err != nil {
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
		if err := touchMessageThread(ctx, tx, touchedThreads, del.MessageId); err != nil {
			return err
		}
	}
	for _, message := range batch.LSInsertMessage {
		threadKey := mapThreadKey(message.ThreadKey)
		touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
		if err = persistMessageWithReply(ctx, tx, message.MessageId, threadKey, message.SenderId, message.Text, message.TimestampMs, message.SendStatus, selfUserID, message.ReplySourceId, message.ReplyToUserId, firstNonEmpty(message.ReplyMessageText, message.ReplySnippet)); err != nil {
			return err
		}
		if err = persistMessageStickerID(ctx, tx, message.MessageId, message.StickerId); err != nil {
			return err
		}
	}
	for _, message := range batch.LSUpsertMessage {
		threadKey := mapThreadKey(message.ThreadKey)
		touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
		if err = persistMessageWithReply(ctx, tx, message.MessageId, threadKey, message.SenderId, message.Text, message.TimestampMs, message.SendStatus, selfUserID, message.ReplySourceId, message.ReplyToUserId, firstNonEmpty(message.ReplyMessageText, message.ReplySnippet)); err != nil {
			return err
		}
		if err = persistMessageStickerID(ctx, tx, message.MessageId, message.StickerId); err != nil {
			return err
		}
	}
	for _, message := range batch.LSDeleteThenInsertMessage {
		threadKey := mapThreadKey(message.ThreadKey)
		touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
		if err = persistMessageWithReply(ctx, tx, message.MessageId, threadKey, message.SenderId, message.Text, message.TimestampMs, message.SendStatus, selfUserID, message.ReplySourceId, message.ReplyToUserId, firstNonEmpty(message.ReplyMessageText, message.ReplySnippet)); err != nil {
			return err
		}
		if err = persistMessageStickerID(ctx, tx, message.MessageId, message.StickerId); err != nil {
			return err
		}
	}
	for _, reaction := range batch.LSUpsertReaction {
		if err := touchMessageThread(ctx, tx, touchedThreads, reaction.MessageId); err != nil {
			return err
		}
		if _, err = tx.ExecContext(ctx, `INSERT INTO reactions (message_id, actor_id, emoji, count) VALUES (?, ?, ?, 1) ON CONFLICT(message_id, actor_id) DO UPDATE SET emoji=excluded.emoji`, reaction.MessageId, strconv.FormatInt(reaction.ActorId, 10), reaction.Reaction); err != nil {
			return err
		}
	}
	for _, attachment := range batch.LSInsertAttachment {
		if attachment.AttachmentFbid == "" || attachment.MessageId == "" {
			continue
		}
		mimeType := firstNonEmpty(attachment.PlayableUrlMimeType, attachment.AttachmentMimeType, attachment.PreviewUrlMimeType, attachment.ImageUrlMimeType)
		playableURL := firstNonEmpty(attachment.PlayableUrl, attachment.PlayableUrlFallback)
		previewURL := firstNonEmpty(attachment.PreviewUrl, attachment.PreviewUrlFallback)
		kind := inferKindFromAttachmentType(attachment.AttachmentType, mimeType, "")
		if err = persistLightspeedAttachment(ctx, tx, attachment.AttachmentFbid, attachment.MessageId, attachment.Filename, mimeType, kind, playableURL, previewURL, attachment.PreviewWidth, attachment.PreviewHeight, attachment.Filesize, attachment.PlayableDurationMs, max(attachment.PlayableUrlExpirationTimestampMs, attachment.PreviewUrlExpirationTimestampMs)); err != nil {
			return err
		}
		if err = touchMessageThread(ctx, tx, touchedThreads, attachment.MessageId); err != nil {
			return err
		}
	}
	for _, attachment := range batch.LSInsertBlobAttachment {
		if attachment.AttachmentFbid == "" || attachment.MessageId == "" {
			continue
		}
		mimeType := firstNonEmpty(attachment.PlayableUrlMimeType, attachment.AttachmentMimeType, attachment.PreviewUrlMimeType)
		playableURL := firstNonEmpty(attachment.PlayableUrl, attachment.PlayableUrlFallback, attachment.PreviewUrlLarge)
		previewURL := firstNonEmpty(attachment.PreviewUrl, attachment.PreviewUrlFallback, attachment.PreviewUrlLarge)
		kind := inferKindFromAttachmentType(attachment.AttachmentType, mimeType, "")
		if err = persistLightspeedAttachment(ctx, tx, attachment.AttachmentFbid, attachment.MessageId, attachment.Filename, mimeType, kind, playableURL, previewURL, attachment.PreviewWidth, attachment.PreviewHeight, attachment.Filesize, attachment.PlayableDurationMs, max(attachment.PlayableUrlExpirationTimestampMs, attachment.PreviewUrlExpirationTimestampMs)); err != nil {
			return err
		}
		if err = touchMessageThread(ctx, tx, touchedThreads, attachment.MessageId); err != nil {
			return err
		}
	}
	for _, item := range batch.LSInsertAttachmentItem {
		if item.AttachmentFbid == "" || item.MessageId == "" {
			continue
		}
		mimeType := firstNonEmpty(item.PlayableUrlMimeType, item.PreviewUrlMimeType)
		playableURL := firstNonEmpty(item.PlayableUrl, item.PlayableUrlFallback, item.ImageUrl)
		previewURL := firstNonEmpty(item.PreviewUrl, item.PreviewUrlFallback, item.ImageUrl)
		if playableURL == "" && previewURL == "" {
			continue
		}
		kind := inferAttachmentKind(mimeType, "image")
		title := firstNonEmpty(item.TitleText, item.SubtitleText)
		attID := item.AttachmentFbid
		if item.AttachmentIndex > 0 {
			attID = attID + ":" + strconv.FormatInt(item.AttachmentIndex, 10)
		}
		if err = persistLightspeedAttachment(ctx, tx, attID, item.MessageId, title, mimeType, kind, playableURL, previewURL, item.PreviewWidth, item.PreviewHeight, 0, 0, max(item.PlayableUrlExpirationTimestampMs, item.PreviewUrlExpirationTimestampMs)); err != nil {
			return err
		}
		if err = touchMessageThread(ctx, tx, touchedThreads, item.MessageId); err != nil {
			return err
		}
	}
	for _, sticker := range batch.LSInsertStickerAttachment {
		if sticker.AttachmentFbid == "" || sticker.MessageId == "" {
			continue
		}
		mimeType := firstNonEmpty(sticker.PlayableUrlMimeType, sticker.ImageUrlMimeType, sticker.PreviewUrlMimeType, "image/webp")
		playableURL := firstNonEmpty(sticker.PlayableUrl, sticker.PlayableUrlFallback, sticker.ImageUrl, sticker.ImageUrlFallback)
		previewURL := firstNonEmpty(sticker.PreviewUrl, sticker.PreviewUrlFallback, sticker.ImageUrl, sticker.ImageUrlFallback)
		if err = persistLightspeedAttachment(ctx, tx, sticker.AttachmentFbid, sticker.MessageId, "", mimeType, "sticker", playableURL, previewURL, sticker.PreviewWidth, sticker.PreviewHeight, 0, 0, max(sticker.PlayableUrlExpirationTimestampMs, max(sticker.PreviewUrlExpirationTimestampMs, sticker.ImageUrlExpirationTimestampMs))); err != nil {
			return err
		}
		if err = touchMessageThread(ctx, tx, touchedThreads, sticker.MessageId); err != nil {
			return err
		}
	}
	for _, xma := range batch.LSInsertXmaAttachment {
		if xma.AttachmentFbid == "" || xma.MessageId == "" {
			continue
		}
		previewURL := firstNonEmpty(xma.PreviewUrl, xma.PreviewUrlFallback, xma.ImageUrl, xma.ImageUrlFallback)
		playableURL := firstNonEmpty(xma.PlayableUrl, xma.PlayableUrlFallback)
		if playableURL != "" || previewURL != "" {
			mimeType := firstNonEmpty(xma.PlayableUrlMimeType, xma.PreviewUrlMimeType)
			kind := inferAttachmentKind(mimeType, "image")
			if xma.ActionUrl != "" && playableURL == "" && strings.HasPrefix(xma.ActionUrl, "http") {
				kind = "link"
				playableURL = xma.ActionUrl
			}
			title := firstNonEmpty(xma.TitleText, xma.SubtitleText, xma.ActionUrl)
			if err = persistLightspeedAttachment(ctx, tx, xma.AttachmentFbid, xma.MessageId, title, mimeType, kind, playableURL, previewURL, xma.PreviewWidth, xma.PreviewHeight, 0, 0, max(xma.PlayableUrlExpirationTimestampMs, xma.PreviewUrlExpirationTimestampMs)); err != nil {
				return err
			}
			if err = touchMessageThread(ctx, tx, touchedThreads, xma.MessageId); err != nil {
				return err
			}
		} else if strings.HasPrefix(xma.ActionUrl, "http") {
			title := firstNonEmpty(xma.TitleText, xma.SubtitleText, xma.ActionUrl)
			if err = persistLightspeedAttachment(ctx, tx, xma.AttachmentFbid, xma.MessageId, title, "", "link", xma.ActionUrl, "", 0, 0, 0, 0, 0); err != nil {
				return err
			}
			if err = touchMessageThread(ctx, tx, touchedThreads, xma.MessageId); err != nil {
				return err
			}
		}
	}
	for _, reaction := range batch.LSDeleteReaction {
		if err := touchMessageThread(ctx, tx, touchedThreads, reaction.MessageId); err != nil {
			return err
		}
		if _, err = tx.ExecContext(ctx, `DELETE FROM reactions WHERE message_id=? AND actor_id=?`, reaction.MessageId, strconv.FormatInt(reaction.ActorId, 10)); err != nil {
			return err
		}
	}
	for _, reaction := range batch.LSUpdateOrInsertReactionV2 {
		if err := touchMessageThread(ctx, tx, touchedThreads, reaction.MessageID); err != nil {
			return err
		}
		if _, err = tx.ExecContext(ctx, `INSERT INTO reactions (message_id, actor_id, emoji, count) VALUES (?, ?, ?, ?) ON CONFLICT(message_id, actor_id) DO UPDATE SET emoji=excluded.emoji, count=excluded.count`, reaction.MessageID, "v2:"+strconv.FormatInt(reaction.ReactionFBID, 10), reaction.ReactionLiteral, reaction.Count); err != nil {
			return err
		}
	}
	for _, reaction := range batch.LSDeleteReactionV2 {
		if err := touchMessageThread(ctx, tx, touchedThreads, reaction.MessageID); err != nil {
			return err
		}
		if _, err = tx.ExecContext(ctx, `DELETE FROM reactions WHERE message_id=? AND actor_id=?`, reaction.MessageID, "v2:"+strconv.FormatInt(reaction.ReactionFBID, 10)); err != nil {
			return err
		}
	}
	// Poll storage (Messenger polls are group-only per upstream ROADMAP.md).
	// Poll rows arrive through dedicated LS tables; guarded so older test
	// schemas without the polls tables keep working.
	if txTableExists(ctx, tx, "polls") {
		for _, poll := range batch.LSAddPollForThread {
			if poll.PollID == 0 {
				continue
			}
			threadStr := strconv.FormatInt(mapThreadKey(poll.ThreadKey), 10)
			touchedThreads[threadStr] = struct{}{}
			if _, err = tx.ExecContext(ctx, `INSERT INTO polls (poll_id, thread_id, message_id, updated_at_ms) VALUES (?, ?, ?, ?) ON CONFLICT(poll_id) DO UPDATE SET thread_id=CASE WHEN polls.thread_id='' THEN excluded.thread_id ELSE polls.thread_id END, message_id=CASE WHEN excluded.message_id<>'' THEN excluded.message_id ELSE polls.message_id END, updated_at_ms=MAX(polls.updated_at_ms, excluded.updated_at_ms)`,
				poll.PollID, threadStr, poll.LastUpdateMessageID, poll.LastUpdateMessageTimestampMS); err != nil {
				return err
			}
		}
		for _, option := range batch.LSAddPollOption {
			if option.PollID == 0 || option.OptionID == 0 {
				continue
			}
			sortKey := option.SortKeyCreationTimestamp
			if sortKey == 0 {
				sortKey = option.SortKeyVotingTimestamp
			}
			if _, err = tx.ExecContext(ctx, `INSERT INTO poll_options (poll_id, option_id, option_text, sort_key) VALUES (?, ?, ?, ?) ON CONFLICT(poll_id, option_id) DO UPDATE SET option_text=excluded.option_text, sort_key=excluded.sort_key`,
				option.PollID, option.OptionID, option.OptionText, sortKey); err != nil {
				return err
			}
		}
		for _, option := range batch.LSAddPollOptionV2 {
			if option.PollID == 0 || option.OptionID == 0 {
				continue
			}
			sortKey := option.SortKeyCreationTimestamp
			if sortKey == 0 {
				sortKey = option.SortKeyVotingTimestamp
			}
			if _, err = tx.ExecContext(ctx, `INSERT INTO poll_options (poll_id, option_id, option_text, sort_key) VALUES (?, ?, ?, ?) ON CONFLICT(poll_id, option_id) DO UPDATE SET option_text=excluded.option_text, sort_key=excluded.sort_key`,
				option.PollID, option.OptionID, option.OptionText, sortKey); err != nil {
				return err
			}
			if option.MessageID != "" {
				threadStr := strconv.FormatInt(mapThreadKey(option.ThreadKey), 10)
				touchedThreads[threadStr] = struct{}{}
				if _, err = tx.ExecContext(ctx, `INSERT INTO polls (poll_id, thread_id, message_id, updated_at_ms) VALUES (?, ?, ?, ?) ON CONFLICT(poll_id) DO UPDATE SET thread_id=CASE WHEN polls.thread_id='' THEN excluded.thread_id ELSE polls.thread_id END, message_id=CASE WHEN polls.message_id='' THEN excluded.message_id ELSE polls.message_id END, updated_at_ms=MAX(polls.updated_at_ms, excluded.updated_at_ms)`,
					option.PollID, threadStr, option.MessageID, option.MessageTimestampMS); err != nil {
					return err
				}
			}
		}
		for _, vote := range batch.LSAddPollVote {
			if vote.PollID == 0 || vote.OptionID == 0 {
				continue
			}
			if _, err = tx.ExecContext(ctx, `INSERT INTO poll_votes (poll_id, option_id, voter_id, voted_at_ms, vote_count) VALUES (?, ?, ?, ?, 0) ON CONFLICT(poll_id, option_id, voter_id) DO UPDATE SET voted_at_ms=excluded.voted_at_ms`,
				vote.PollID, vote.OptionID, vote.ContactID, vote.TimestampMS); err != nil {
				return err
			}
			if vote.MessageID != "" {
				if err := touchMessageThread(ctx, tx, touchedThreads, vote.MessageID); err != nil {
					return err
				}
			}
		}
		for _, vote := range batch.LSAddPollVoteV2 {
			if vote.PollID == 0 || vote.OptionID == 0 {
				continue
			}
			if _, err = tx.ExecContext(ctx, `INSERT INTO poll_votes (poll_id, option_id, voter_id, voted_at_ms, vote_count) VALUES (?, ?, ?, ?, ?) ON CONFLICT(poll_id, option_id, voter_id) DO UPDATE SET voted_at_ms=excluded.voted_at_ms, vote_count=excluded.vote_count`,
				vote.PollID, vote.OptionID, vote.ContactID, vote.TimestampMS, vote.VoteCount); err != nil {
				return err
			}
			if vote.MessageID != "" {
				if err := touchMessageThread(ctx, tx, touchedThreads, vote.MessageID); err != nil {
					return err
				}
			}
		}
		for _, vote := range batch.LSRemovePollVoteV2 {
			if vote.PollID == 0 || vote.OptionID == 0 {
				continue
			}
			if _, err = tx.ExecContext(ctx, `DELETE FROM poll_votes WHERE poll_id=? AND option_id=? AND voter_id=?`, vote.PollID, vote.OptionID, vote.ContactID); err != nil {
				return err
			}
		}
		for _, summary := range batch.LSUpdatePollAdminMessageSummary {
			if summary.PollID == 0 {
				continue
			}
			questionClause := "question=question"
			args := make([]any, 0, 6)
			if summary.MessageText != "" {
				questionClause = "question=?"
				args = append(args, summary.MessageText)
			}
			threadStr := strconv.FormatInt(summary.ThreadKey, 10)
			args = append(args, summary.MessageID, summary.MessageID, threadStr, threadStr, summary.TimestampMS, summary.PollID)
			if _, err = tx.ExecContext(ctx, `UPDATE polls SET `+questionClause+`, message_id=CASE WHEN ?<>'' THEN ? ELSE message_id END, thread_id=CASE WHEN ?<>'' THEN ? ELSE thread_id END, updated_at_ms=MAX(updated_at_ms, ?) WHERE poll_id=?`,
				args...); err != nil {
				return err
			}
		}
		for _, verify := range batch.LSVerifyPollExists {
			if verify.PollID == 0 {
				continue
			}
			threadStr := strconv.FormatInt(mapThreadKey(verify.ThreadKey), 10)
			touchedThreads[threadStr] = struct{}{}
			if _, err = tx.ExecContext(ctx, `INSERT INTO polls (poll_id, thread_id, message_id, updated_at_ms) VALUES (?, ?, ?, ?) ON CONFLICT(poll_id) DO NOTHING`,
				verify.PollID, threadStr, verify.MessageID, verify.TimestampMS); err != nil {
				return err
			}
		}
	}
	if err := persistMessageRanges(ctx, tx, batch, mapThreadKey); err != nil {
		return err
	}
	for waKey, preserved := range preservedByWA {
		waStr := strconv.FormatInt(waKey, 10)
		_, _ = tx.ExecContext(ctx, `UPDATE threads SET title=CASE WHEN title='' THEN ? ELSE title END, avatar_url=CASE WHEN avatar_url='' THEN ? ELSE avatar_url END, snippet=CASE WHEN snippet='' THEN ? ELSE snippet END WHERE id=?`,
			preserved.title, preserved.avatarURL, preserved.snippet, waStr)
	}
	for threadID := range touchedThreads {
		if _, err = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID); err != nil {
			return err
		}
	}
	for threadID := range typingTouchedThreads {
		if _, alreadyTouched := touchedThreads[threadID]; alreadyTouched {
			continue
		}
		if _, err = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, "typing:"+threadID); err != nil {
			return err
		}
	}
	if len(touchedThreads) > 0 || len(typingTouchedThreads) > 0 {
		if _, err = tx.ExecContext(ctx, `DELETE FROM sync_events WHERE sequence <= COALESCE((SELECT MAX(sequence) - 10000 FROM sync_events), 0)`); err != nil {
			return err
		}
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	if (len(touchedThreads) > 0 || len(typingTouchedThreads) > 0) && len(notifiers) > 0 && notifiers[0] != nil {
		notifiers[0].notify()
	}
	return nil
}

func persistContactsAndParticipants(ctx context.Context, tx *sql.Tx, batch *table.LSTable, selfUserID int64, mapThreadKey func(int64) int64, touchedThreads map[string]struct{}) error {
	hasMetadata := len(batch.LSDeleteThenInsertContact) > 0 || len(batch.LSVerifyContactRowExists) > 0 || len(batch.LSAddParticipantIdToGroupThread) > 0 || len(batch.LSVerifyContactParticipantExist) > 0 || len(batch.LSRemoveParticipantFromThread) > 0 || len(batch.LSRemoveAllParticipantsForThread) > 0 || len(batch.LSUpdateThreadParticipantAdminStatus) > 0
	if !hasMetadata && len(touchedThreads) == 0 {
		return nil
	}
	var hasContactsTable int
	if err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='contacts'`).Scan(&hasContactsTable); err != nil {
		return err
	}
	if hasContactsTable == 0 {
		return nil
	}
	for _, contact := range batch.LSDeleteThenInsertContact {
		if contact.Id == 0 {
			continue
		}
		name := firstNonEmpty(strings.TrimSpace(contact.Name), strings.TrimSpace(contact.FirstName))
		avatar := avatarURLForDisplay(strings.TrimSpace(contact.ProfilePictureLargeUrl), strings.TrimSpace(contact.ProfilePictureUrl), strings.TrimSpace(contact.ProfilePictureFallbackUrl))
		if _, err := tx.ExecContext(ctx, `INSERT INTO contacts (id, name, avatar_url) VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET name=CASE WHEN excluded.name='' THEN contacts.name ELSE excluded.name END, avatar_url=CASE WHEN excluded.avatar_url='' THEN contacts.avatar_url ELSE excluded.avatar_url END`, strconv.FormatInt(contact.Id, 10), name, avatar); err != nil {
			return err
		}
	}
	for _, contact := range batch.LSVerifyContactRowExists {
		if contact.ContactId == 0 {
			continue
		}
		name := firstNonEmpty(strings.TrimSpace(contact.Name), strings.TrimSpace(contact.FirstName))
		avatar := avatarURLForDisplay(strings.TrimSpace(contact.ProfilePictureUrl), strings.TrimSpace(contact.ProfilePictureFallbackUrl))
		if _, err := tx.ExecContext(ctx, `INSERT INTO contacts (id, name, avatar_url) VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET name=CASE WHEN excluded.name='' THEN contacts.name ELSE excluded.name END, avatar_url=CASE WHEN excluded.avatar_url='' THEN contacts.avatar_url ELSE excluded.avatar_url END`, strconv.FormatInt(contact.ContactId, 10), name, avatar); err != nil {
			return err
		}
	}
	for _, participant := range batch.LSAddParticipantIdToGroupThread {
		if participant.ThreadKey == 0 || participant.ContactId == 0 {
			continue
		}
		threadID := strconv.FormatInt(mapThreadKey(participant.ThreadKey), 10)
		contactID := strconv.FormatInt(participant.ContactId, 10)
		nickname := strings.TrimSpace(participant.Nickname)
		if _, err := tx.ExecContext(ctx, `INSERT INTO thread_participants (thread_id, contact_id, nickname) VALUES (?, ?, ?) ON CONFLICT(thread_id, contact_id) DO UPDATE SET nickname=CASE WHEN excluded.nickname='' THEN thread_participants.nickname ELSE excluded.nickname END`, threadID, contactID, nickname); err != nil {
			return err
		}
	}
	for _, participant := range batch.LSVerifyContactParticipantExist {
		if participant.ThreadKey == 0 || participant.ContactID == 0 {
			continue
		}
		threadID := strconv.FormatInt(mapThreadKey(participant.ThreadKey), 10)
		contactID := strconv.FormatInt(participant.ContactID, 10)
		if _, err := tx.ExecContext(ctx, `INSERT OR IGNORE INTO thread_participants (thread_id, contact_id, nickname) VALUES (?, ?, '')`, threadID, contactID); err != nil {
			return err
		}
		if name := strings.TrimSpace(participant.Name); name != "" {
			if _, err := tx.ExecContext(ctx, `INSERT INTO contacts (id, name, avatar_url) VALUES (?, ?, '') ON CONFLICT(id) DO UPDATE SET name=CASE WHEN contacts.name='' THEN excluded.name ELSE contacts.name END`, contactID, name); err != nil {
				return err
			}
		}
	}

	// Participant removals and admin-status updates. These are the official
	// Messenger sync tables the upstream connector also consumes:
	// LSRemoveParticipantFromThread is a membership departure
	// (pkg/connector/handlemeta.go handleRemoveParticipant). Without this the
	// local member list keeps ghosts after someone leaves or is removed.
	// LSOverwriteAllThreadParticipantsAdminStatus is deliberately ignored: no
	// upstream connector consumer and the direction of {ThreadKey, IsAdmin} is
	// ambiguous, so the app does not guess.
	if txTableExists(ctx, tx, "thread_participants") {
		for _, removal := range batch.LSRemoveParticipantFromThread {
			if removal.ThreadKey == 0 || removal.ParticipantId == 0 {
				continue
			}
			threadID := strconv.FormatInt(mapThreadKey(removal.ThreadKey), 10)
			if _, err := tx.ExecContext(ctx, `DELETE FROM thread_participants WHERE thread_id=? AND contact_id=?`, threadID, strconv.FormatInt(removal.ParticipantId, 10)); err != nil {
				return err
			}
			touchedThreads[threadID] = struct{}{}
		}
		for _, removal := range batch.LSRemoveAllParticipantsForThread {
			if removal.ThreadKey == 0 {
				continue
			}
			threadID := strconv.FormatInt(mapThreadKey(removal.ThreadKey), 10)
			if _, err := tx.ExecContext(ctx, `DELETE FROM thread_participants WHERE thread_id=?`, threadID); err != nil {
				return err
			}
			touchedThreads[threadID] = struct{}{}
		}
		if txColumnExists(ctx, tx, "thread_participants", "is_admin") {
			for _, admin := range batch.LSUpdateThreadParticipantAdminStatus {
				if admin.ThreadKey == 0 || admin.ContactId == 0 {
					continue
				}
				threadID := strconv.FormatInt(mapThreadKey(admin.ThreadKey), 10)
				adminValue := 0
				if admin.IsAdmin {
					adminValue = 1
				}
				// Only update members already known locally; a status event must
				// not conjure phantom members into the list.
				if _, err := tx.ExecContext(ctx, `UPDATE thread_participants SET is_admin=? WHERE thread_id=? AND contact_id=?`, adminValue, threadID, strconv.FormatInt(admin.ContactId, 10)); err != nil {
					return err
				}
			}
		}
	}

	hasHybridTable := txTableExists(ctx, tx, "hybrid_thread_mappings")
	selfID := ""
	if selfUserID > 0 {
		selfID = strconv.FormatInt(selfUserID, 10)
	}
	titleQuery := `SELECT t.id, COALESCE(
		NULLIF((SELECT c.name FROM contacts c WHERE c.id = t.id), ''),
		NULLIF((SELECT GROUP_CONCAT(COALESCE(NULLIF(p.nickname, ''), NULLIF(pc.name, '')), ', ')
			FROM thread_participants p
			LEFT JOIN contacts pc ON pc.id = p.contact_id
			WHERE p.thread_id = t.id
			AND (? = '' OR p.contact_id != ?)
			AND COALESCE(NULLIF(p.nickname, ''), NULLIF(pc.name, '')) != ''), ''),
		''
	) AS resolved_title FROM threads t WHERE t.title = ''`
	if hasHybridTable {
		titleQuery = `SELECT t.id, COALESCE(
			NULLIF((SELECT c.name FROM contacts c WHERE c.id = t.id), ''),
			NULLIF((SELECT hc.name FROM hybrid_thread_mappings hm JOIN contacts hc ON hc.id = hm.fb_thread_key WHERE hm.wa_thread_jid = t.id AND t.is_group = 0 AND hc.name != '' LIMIT 1), ''),
			NULLIF((SELECT GROUP_CONCAT(COALESCE(NULLIF(p.nickname, ''), NULLIF(pc.name, '')), ', ')
				FROM thread_participants p
				LEFT JOIN contacts pc ON pc.id = p.contact_id
				WHERE p.thread_id = t.id
				AND (? = '' OR p.contact_id != ?)
				AND COALESCE(NULLIF(p.nickname, ''), NULLIF(pc.name, '')) != ''), ''),
			''
		) AS resolved_title FROM threads t WHERE t.title = ''`
	}
	rows, err := tx.QueryContext(ctx, titleQuery, selfID, selfID)
	if err != nil {
		return err
	}
	type resolvedTitleRow struct {
		id    string
		title string
	}
	var resolved []resolvedTitleRow
	for rows.Next() {
		var item resolvedTitleRow
		if err := rows.Scan(&item.id, &item.title); err != nil {
			rows.Close()
			return err
		}
		if strings.TrimSpace(item.title) != "" {
			resolved = append(resolved, item)
		}
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return err
	}
	if err := rows.Close(); err != nil {
		return err
	}
	for _, item := range resolved {
		if _, err := tx.ExecContext(ctx, `UPDATE threads SET title=? WHERE id=? AND title=''`, item.title, item.id); err != nil {
			return err
		}
		touchedThreads[item.id] = struct{}{}
	}
	avatarQuery := `SELECT t.id, ` + resolvedAvatarSQL(hasHybridTable) + ` FROM threads t LEFT JOIN contacts c ON c.id=t.id WHERE t.avatar_url='' AND t.is_group=0`
	avatarRows, avatarErr := tx.QueryContext(ctx, avatarQuery, selfID, selfID)
	if avatarErr == nil {
		type resolvedAvatarRow struct {
			id        string
			avatarURL string
		}
		var avatarUpdates []resolvedAvatarRow
		for avatarRows.Next() {
			var row resolvedAvatarRow
			if scanErr := avatarRows.Scan(&row.id, &row.avatarURL); scanErr == nil && strings.TrimSpace(row.avatarURL) != "" {
				avatarUpdates = append(avatarUpdates, row)
			}
		}
		_ = avatarRows.Close()
		for _, item := range avatarUpdates {
			if _, uErr := tx.ExecContext(ctx, `UPDATE threads SET avatar_url=? WHERE id=? AND avatar_url=''`, item.avatarURL, item.id); uErr != nil {
				return uErr
			}
			touchedThreads[item.id] = struct{}{}
		}
	}
	return nil
}

func touchMessageThread(ctx context.Context, tx *sql.Tx, touched map[string]struct{}, messageID string) error {
	var threadID string
	err := tx.QueryRowContext(ctx, `SELECT thread_id FROM messages WHERE id=?`, messageID).Scan(&threadID)
	if err == nil {
		touched[threadID] = struct{}{}
		return nil
	}
	if err == sql.ErrNoRows {
		return nil
	}
	return err
}

func normalizeFolder(folder string) string {
	folder = strings.ToLower(strings.TrimSpace(folder))
	switch {
	case strings.Contains(folder, "marketplace"):
		return "marketplace"
	case strings.Contains(folder, "pending") || strings.Contains(folder, "request"):
		return "pending"
	case strings.Contains(folder, "archiv"):
		return "archived"
	default:
		return "inbox"
	}
}

func ensureThreadColumns(db *sql.DB) error {
	if err := ensureColumn(db, "folder", `ALTER TABLE threads ADD COLUMN folder TEXT NOT NULL DEFAULT 'inbox'`); err != nil {
		return err
	}
	if err := ensureColumn(db, "last_read_at", `ALTER TABLE threads ADD COLUMN last_read_at INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}
	if err := ensureColumn(db, "is_group", `ALTER TABLE threads ADD COLUMN is_group INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}
	return ensureColumn(db, "is_e2ee", `ALTER TABLE threads ADD COLUMN is_e2ee INTEGER NOT NULL DEFAULT 0`)
}

func ensureColumn(db *sql.DB, name, statement string) error {
	rows, err := db.Query(`PRAGMA table_info(threads)`)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var cid, notNull, primaryKey int
		var columnName, dataType string
		var defaultValue any
		if err := rows.Scan(&cid, &columnName, &dataType, &notNull, &defaultValue, &primaryKey); err != nil {
			return err
		}
		if columnName == name {
			return rows.Err()
		}
	}
	if err := rows.Err(); err != nil {
		return err
	}
	_, err = db.Exec(statement)
	return err
}

func persistMute(ctx context.Context, tx *sql.Tx, threadID, muteUntil int64) error {
	id := strconv.FormatInt(threadID, 10)
	if muteUntil > time.Now().UnixMilli() {
		_, err := tx.ExecContext(ctx, `INSERT INTO thread_mutes (thread_id, muted) VALUES (?, 1) ON CONFLICT(thread_id) DO UPDATE SET muted=1`, id)
		return err
	}
	_, err := tx.ExecContext(ctx, `DELETE FROM thread_mutes WHERE thread_id=?`, id)
	return err
}

func persistMessage(ctx context.Context, tx *sql.Tx, messageID string, threadKey, senderID int64, body string, timestamp, sendStatus, selfUserID int64) error {
	return persistMessageWithReply(ctx, tx, messageID, threadKey, senderID, body, timestamp, sendStatus, selfUserID, "", 0, "")
}

func persistMessageWithReply(ctx context.Context, tx *sql.Tx, messageID string, threadKey, senderID int64, body string, timestamp, sendStatus, selfUserID int64, replySourceID string, replyToUserID int64, replySnippet string) error {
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
		_, err := tx.ExecContext(ctx, `UPDATE threads SET unread=1 WHERE id=? AND ?>last_read_at`, threadID, timestamp)
		return err
	}
	return nil
}

// persistMessageStickerID records the Messenger catalog sticker ID carried by
// a Lightspeed message so the sticker can be re-sent with SendType STICKER.
func persistMessageStickerID(ctx context.Context, tx *sql.Tx, messageID string, stickerID int64) error {
	if messageID == "" || stickerID <= 0 {
		return nil
	}
	_, err := tx.ExecContext(ctx, `UPDATE messages SET sticker_id=? WHERE id=? AND sticker_id=0`, stickerID, messageID)
	return err
}

func inferKindFromAttachmentType(attType table.AttachmentType, mimeType, fallback string) string {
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
	return inferAttachmentKind(mimeType, fallback)
}

func inferAttachmentKind(mimeType, fallback string) string {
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

func txTableExists(ctx context.Context, tx *sql.Tx, name string) bool {
	var count int
	if err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name=?`, name).Scan(&count); err != nil {
		return false
	}
	return count > 0
}

func txColumnExists(ctx context.Context, tx *sql.Tx, table, column string) bool {
	rows, err := tx.QueryContext(ctx, `PRAGMA table_info(`+strconv.Quote(table)+`)`)
	if err != nil {
		return false
	}
	defer rows.Close()
	for rows.Next() {
		var cid, notNull, primaryKey int
		var name, dataType string
		var defaultValue any
		if err := rows.Scan(&cid, &name, &dataType, &notNull, &defaultValue, &primaryKey); err != nil {
			return false
		}
		if name == column {
			return true
		}
	}
	return false
}

func persistLightspeedAttachment(ctx context.Context, tx *sql.Tx, attachmentID, messageID, filename, mimeType, kind, playableURL, previewURL string, width, height, fileSize, durationMs, expiresAtMS int64) error {
	_, err := tx.ExecContext(ctx, `INSERT INTO message_attachments (attachment_id, message_id, filename, mime_type, attachment_kind, playable_url, preview_url, preview_width, preview_height, file_size, duration_ms, url_expires_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(attachment_id) DO UPDATE SET message_id=excluded.message_id, filename=CASE WHEN excluded.filename!='' THEN excluded.filename ELSE message_attachments.filename END, mime_type=CASE WHEN excluded.mime_type!='' THEN excluded.mime_type ELSE message_attachments.mime_type END, attachment_kind=CASE WHEN excluded.attachment_kind!='' THEN excluded.attachment_kind ELSE message_attachments.attachment_kind END, playable_url=CASE WHEN excluded.playable_url!='' THEN excluded.playable_url ELSE message_attachments.playable_url END, preview_url=CASE WHEN excluded.preview_url!='' THEN excluded.preview_url ELSE message_attachments.preview_url END, preview_width=CASE WHEN excluded.preview_width>0 THEN excluded.preview_width ELSE message_attachments.preview_width END, preview_height=CASE WHEN excluded.preview_height>0 THEN excluded.preview_height ELSE message_attachments.preview_height END, file_size=CASE WHEN excluded.file_size>0 THEN excluded.file_size ELSE message_attachments.file_size END, duration_ms=CASE WHEN excluded.duration_ms>0 THEN excluded.duration_ms ELSE message_attachments.duration_ms END, url_expires_at=CASE WHEN excluded.url_expires_at>0 THEN excluded.url_expires_at ELSE message_attachments.url_expires_at END, local_data=CASE WHEN excluded.playable_url!='' OR excluded.preview_url!='' THEN NULL ELSE message_attachments.local_data END`,
		attachmentID, messageID, filename, mimeType, kind, playableURL, previewURL, width, height, fileSize, durationMs, expiresAtMS)
	return err
}
