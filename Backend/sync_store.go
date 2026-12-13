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
	var selfUserID int64
	var storedUserID string
	if err := tx.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key='messenger_user_id'`).Scan(&storedUserID); err == nil {
		selfUserID, _ = strconv.ParseInt(storedUserID, 10, 64)
	} else if err != sql.ErrNoRows {
		return err
	}

	waThreadMap := make(map[int64]int64, len(batch.LSVerifyHybridThreadExists)+len(batch.LSUpdateThreadAuthorityAndMappingWithOTIDFromJID))
	for _, mapping := range batch.LSUpdateThreadAuthorityAndMappingWithOTIDFromJID {
		if mapping.ThreadKey != 0 && mapping.ThreadJID != 0 {
			waThreadMap[mapping.ThreadKey] = mapping.ThreadJID
		}
	}
	for _, mapping := range batch.LSVerifyHybridThreadExists {
		if mapping.ThreadKey != 0 && mapping.ThreadJID != 0 {
			waThreadMap[mapping.ThreadKey] = mapping.ThreadJID
		}
	}
	mapThreadKey := func(fbKey int64) int64 {
		if waKey, ok := waThreadMap[fbKey]; ok {
			return waKey
		}
		return fbKey
	}
	for fbKey, waKey := range waThreadMap {
		if fbKey != waKey {
			if _, err = tx.ExecContext(ctx, `DELETE FROM threads WHERE id=?`, strconv.FormatInt(fbKey, 10)); err != nil {
				return err
			}
		}
	}

	for _, thread := range batch.LSDeleteThenInsertThread {
		threadKey := mapThreadKey(thread.ThreadKey)
		touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
		if _, err = tx.ExecContext(ctx, `INSERT INTO threads (id, title, snippet, updated_at, unread, folder, last_read_at, is_group, is_e2ee) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET title=CASE WHEN excluded.title='' THEN threads.title ELSE excluded.title END, snippet=CASE WHEN excluded.snippet='' THEN threads.snippet ELSE excluded.snippet END, updated_at=MAX(threads.updated_at, excluded.updated_at), unread=excluded.unread, folder=excluded.folder, last_read_at=excluded.last_read_at, is_group=excluded.is_group, is_e2ee=excluded.is_e2ee`,
			strconv.FormatInt(threadKey, 10), thread.ThreadName, thread.Snippet, thread.LastActivityTimestampMs, thread.UnreadMessageCount > 0, normalizeFolder(thread.FolderName), thread.LastReadWatermarkTimestampMs, !thread.ThreadType.IsOneToOne(), thread.ThreadType.IsWhatsApp()); err != nil {
			return err
		}
	}
	for _, thread := range batch.LSUpdateOrInsertThread {
		threadKey := mapThreadKey(thread.ThreadKey)
		touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
		if _, err = tx.ExecContext(ctx, `INSERT INTO threads (id, title, snippet, updated_at, unread, folder, last_read_at, is_group, is_e2ee) VALUES (?, ?, ?, ?, 0, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET title=CASE WHEN excluded.title='' THEN threads.title ELSE excluded.title END, snippet=CASE WHEN excluded.snippet='' THEN threads.snippet ELSE excluded.snippet END, updated_at=MAX(threads.updated_at, excluded.updated_at), folder=excluded.folder, last_read_at=MAX(threads.last_read_at, excluded.last_read_at), is_group=excluded.is_group, is_e2ee=excluded.is_e2ee`,
			strconv.FormatInt(threadKey, 10), thread.ThreadName, thread.Snippet, thread.LastActivityTimestampMs, normalizeFolder(thread.FolderName), thread.LastReadWatermarkTimestampMs, !thread.ThreadType.IsOneToOne(), thread.ThreadType.IsWhatsApp()); err != nil {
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
		if selfUserID == 0 || receipt.ContactId != selfUserID {
			continue
		}
		threadID := strconv.FormatInt(mapThreadKey(receipt.ThreadKey), 10)
		touchedThreads[threadID] = struct{}{}
		if _, err = tx.ExecContext(ctx, `UPDATE threads SET unread=0, last_read_at=MAX(last_read_at, ?) WHERE id=?`, receipt.ReadWatermarkTimestampMs, threadID); err != nil {
			return err
		}
	}
	for _, typing := range batch.LSUpdateTypingIndicator {
		if typing.SenderId == selfUserID {
			continue
		}
		threadID := strconv.FormatInt(mapThreadKey(typing.ThreadKey), 10)
		touchedThreads[threadID] = struct{}{}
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

	for _, message := range batch.LSInsertMessage {
		threadKey := mapThreadKey(message.ThreadKey)
		touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
		if err = persistMessage(ctx, tx, message.MessageId, threadKey, message.SenderId, message.Text, message.TimestampMs, message.SendStatus, selfUserID); err != nil {
			return err
		}
	}
	for _, message := range batch.LSUpsertMessage {
		threadKey := mapThreadKey(message.ThreadKey)
		touchedThreads[strconv.FormatInt(threadKey, 10)] = struct{}{}
		if err = persistMessage(ctx, tx, message.MessageId, threadKey, message.SenderId, message.Text, message.TimestampMs, message.SendStatus, selfUserID); err != nil {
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
		mimeType := attachment.PlayableUrlMimeType
		if mimeType == "" {
			mimeType = attachment.AttachmentMimeType
		}
		playableURL := attachment.PlayableUrl
		if playableURL == "" {
			playableURL = attachment.PlayableUrlFallback
		}
		previewURL := attachment.PreviewUrl
		if previewURL == "" {
			previewURL = attachment.PreviewUrlFallback
		}
		if _, err = tx.ExecContext(ctx, `INSERT INTO message_attachments (attachment_id, message_id, filename, mime_type, playable_url, preview_url, preview_width, preview_height) VALUES (?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(attachment_id) DO UPDATE SET message_id=excluded.message_id, filename=excluded.filename, mime_type=excluded.mime_type, playable_url=excluded.playable_url, preview_url=excluded.preview_url, preview_width=excluded.preview_width, preview_height=excluded.preview_height`, attachment.AttachmentFbid, attachment.MessageId, attachment.Filename, mimeType, playableURL, previewURL, attachment.PreviewWidth, attachment.PreviewHeight); err != nil {
			return err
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
	if err := persistMessageRanges(ctx, tx, batch); err != nil {
		return err
	}
	for threadID := range touchedThreads {
		if _, err = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID); err != nil {
			return err
		}
	}
	if len(touchedThreads) > 0 {
		if _, err = tx.ExecContext(ctx, `DELETE FROM sync_events WHERE sequence <= COALESCE((SELECT MAX(sequence) - 10000 FROM sync_events), 0)`); err != nil {
			return err
		}
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	if len(touchedThreads) > 0 && len(notifiers) > 0 && notifiers[0] != nil {
		notifiers[0].notify()
	}
	return nil
}

func persistContactsAndParticipants(ctx context.Context, tx *sql.Tx, batch *table.LSTable, selfUserID int64, mapThreadKey func(int64) int64, touchedThreads map[string]struct{}) error {
	hasMetadata := len(batch.LSDeleteThenInsertContact) > 0 || len(batch.LSVerifyContactRowExists) > 0 || len(batch.LSAddParticipantIdToGroupThread) > 0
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
		name := strings.TrimSpace(contact.Name)
		if name == "" {
			name = strings.TrimSpace(contact.FirstName)
		}
		avatar := strings.TrimSpace(contact.ProfilePictureUrl)
		if _, err := tx.ExecContext(ctx, `INSERT INTO contacts (id, name, avatar_url) VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET name=CASE WHEN excluded.name='' THEN contacts.name ELSE excluded.name END, avatar_url=CASE WHEN excluded.avatar_url='' THEN contacts.avatar_url ELSE excluded.avatar_url END`, strconv.FormatInt(contact.Id, 10), name, avatar); err != nil {
			return err
		}
	}
	for _, contact := range batch.LSVerifyContactRowExists {
		if contact.ContactId == 0 {
			continue
		}
		name := strings.TrimSpace(contact.Name)
		if name == "" {
			name = strings.TrimSpace(contact.FirstName)
		}
		avatar := strings.TrimSpace(contact.ProfilePictureUrl)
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

	selfID := ""
	if selfUserID > 0 {
		selfID = strconv.FormatInt(selfUserID, 10)
	}
	rows, err := tx.QueryContext(ctx, `SELECT t.id, COALESCE(
		NULLIF((SELECT c.name FROM contacts c WHERE c.id = t.id), ''),
		NULLIF((SELECT GROUP_CONCAT(COALESCE(NULLIF(p.nickname, ''), NULLIF(pc.name, '')), ', ')
			FROM thread_participants p
			LEFT JOIN contacts pc ON pc.id = p.contact_id
			WHERE p.thread_id = t.id
			AND (? = '' OR p.contact_id != ?)
			AND COALESCE(NULLIF(p.nickname, ''), NULLIF(pc.name, '')) != ''), ''),
		''
	) AS resolved_title FROM threads t WHERE t.title = ''`, selfID, selfID)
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
	if messageID == "" || threadKey == 0 {
		return nil
	}
	outgoing := sendStatus != 0
	if selfUserID > 0 {
		outgoing = senderID == selfUserID
	}
	threadID := strconv.FormatInt(threadKey, 10)
	if _, err := tx.ExecContext(ctx, `INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing) VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET sender_id=excluded.sender_id, body=excluded.body, timestamp=excluded.timestamp, outgoing=excluded.outgoing`,
		messageID, threadID, strconv.FormatInt(senderID, 10), body, timestamp, outgoing); err != nil {
		return err
	}
	if !outgoing {
		_, err := tx.ExecContext(ctx, `UPDATE threads SET unread=1 WHERE id=? AND ?>last_read_at`, threadID, timestamp)
		return err
	}
	return nil
}
