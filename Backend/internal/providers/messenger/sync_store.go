package messenger

import (
	"context"
	"database/sql"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	msgstore "messenger-native/backend/internal/providers/messenger/storage/messages"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"strconv"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

type persistTableOptions struct {
	preserveExistingTheme bool
	suppressSyncEvents    bool
}

func persistTable(ctx context.Context, db *sql.DB, batch *table.LSTable, notifiers ...*eventstore.Notifier) error {
	return persistTableWithOptions(ctx, db, batch, nil, persistTableOptions{}, notifiers...)
}

func persistTableWithRemap(ctx context.Context, db *sql.DB, batch *table.LSTable, extraRemap map[int64]int64, notifiers ...*eventstore.Notifier) error {
	return persistTableWithOptions(ctx, db, batch, extraRemap, persistTableOptions{}, notifiers...)
}

func persistTableWithOptions(ctx context.Context, db *sql.DB, batch *table.LSTable, extraRemap map[int64]int64, opts persistTableOptions, notifiers ...*eventstore.Notifier) error {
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
	// A forward may be acknowledged by sync after the original request timed out.
	for _, replacement := range batch.LSReplaceOptimsiticMessage {
		if replacement.OfflineThreadingId == "" || replacement.MessageId == "" {
			continue
		}
		if timestamp, parseErr := methods.ParseMessageID(replacement.MessageId); parseErr == nil && timestamp > 0 {
			if _, err = tx.ExecContext(ctx, `UPDATE forward_requests SET state='sent',message_id=? WHERE offline_id=? AND state='uncertain'`, replacement.MessageId, replacement.OfflineThreadingId); err != nil {
				return err
			}
		}
	}
	for _, failed := range batch.LSMarkOptimisticMessageFailed {
		if _, err = tx.ExecContext(ctx, `UPDATE forward_requests SET state='failed' WHERE offline_id=? AND state='uncertain'`, failed.OTID); err != nil {
			return err
		}
	}
	var selfUserID int64
	var storedUserID string
	if err := tx.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key='messenger_user_id'`).Scan(&storedUserID); err == nil {
		selfUserID, _ = strconv.ParseInt(storedUserID, 10, 64)
	} else if err != sql.ErrNoRows {
		return err
	}

	hasHybridTable := schema.TxTableExists(ctx, tx, "hybrid_thread_mappings")
	hasCutoverTable := schema.TxTableExists(ctx, tx, "thread_cutovers")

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
	hasContactsForMigrate := schema.TxTableExists(ctx, tx, "contacts")
	hasParticipantsForMigrate := schema.TxTableExists(ctx, tx, "thread_participants")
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
		if _, err = tx.ExecContext(ctx, `UPDATE OR IGNORE messages SET thread_id=? WHERE thread_id=?`, waStr, fbStr); err != nil {
			return err
		}
		if schema.TxTableExists(ctx, tx, "thread_themes") {
			if _, err = tx.ExecContext(ctx, `UPDATE OR IGNORE thread_themes SET thread_id=? WHERE thread_id=?`, waStr, fbStr); err != nil {
				return err
			}
		}
		if schema.TxTableExists(ctx, tx, "pinned_messages") {
			_, _ = tx.ExecContext(ctx, `UPDATE OR IGNORE pinned_messages SET thread_id=? WHERE thread_id=?`, waStr, fbStr)
			_, _ = tx.ExecContext(ctx, `DELETE FROM pinned_messages WHERE thread_id=?`, fbStr)
		}
		if schema.TxTableExists(ctx, tx, "drafts") {
			_, _ = tx.ExecContext(ctx, `UPDATE OR IGNORE drafts SET thread_id=? WHERE thread_id=?`, waStr, fbStr)
			_, _ = tx.ExecContext(ctx, `DELETE FROM drafts WHERE thread_id=?`, fbStr)
		}
		if schema.TxTableExists(ctx, tx, "thread_mutes") {
			_, _ = tx.ExecContext(ctx, `INSERT OR IGNORE INTO thread_mutes (thread_id, muted) SELECT ?, muted FROM thread_mutes WHERE thread_id=?`, waStr, fbStr)
			_, _ = tx.ExecContext(ctx, `DELETE FROM thread_mutes WHERE thread_id=?`, fbStr)
		}
		if schema.TxTableExists(ctx, tx, "thread_message_ranges") {
			_, _ = tx.ExecContext(ctx, `INSERT INTO thread_message_ranges (thread_id, has_more_before, updated_at) SELECT ?, has_more_before, updated_at FROM thread_message_ranges WHERE thread_id=? ON CONFLICT(thread_id) DO UPDATE SET has_more_before=excluded.has_more_before, updated_at=excluded.updated_at WHERE excluded.updated_at>thread_message_ranges.updated_at`, waStr, fbStr)
			_, _ = tx.ExecContext(ctx, `DELETE FROM thread_message_ranges WHERE thread_id=?`, fbStr)
		}
		if schema.TxTableExists(ctx, tx, "thread_read_receipts") {
			_, _ = tx.ExecContext(ctx, `INSERT INTO thread_read_receipts (thread_id, contact_id, read_at) SELECT ?, contact_id, read_at FROM thread_read_receipts WHERE thread_id=? ON CONFLICT(thread_id, contact_id) DO UPDATE SET read_at=MAX(thread_read_receipts.read_at, excluded.read_at)`, waStr, fbStr)
			_, _ = tx.ExecContext(ctx, `DELETE FROM thread_read_receipts WHERE thread_id=?`, fbStr)
		}
		if schema.TxTableExists(ctx, tx, "thread_delivery_receipts") {
			_, _ = tx.ExecContext(ctx, `INSERT INTO thread_delivery_receipts (thread_id, contact_id, delivered_at) SELECT ?, contact_id, delivered_at FROM thread_delivery_receipts WHERE thread_id=? ON CONFLICT(thread_id, contact_id) DO UPDATE SET delivered_at=MAX(thread_delivery_receipts.delivered_at, excluded.delivered_at)`, waStr, fbStr)
			_, _ = tx.ExecContext(ctx, `DELETE FROM thread_delivery_receipts WHERE thread_id=?`, fbStr)
		}
		if _, err = tx.ExecContext(ctx, `DELETE FROM threads WHERE id=?`, fbStr); err != nil {
			return err
		}
		touchedThreads[waStr] = struct{}{}
	}

	if err := persistSyncThreads(ctx, tx, batch, selfUserID, mapThreadKey, touchedThreads, typingTouchedThreads, opts.preserveExistingTheme); err != nil {
		return err
	}
	if err := persistSyncMessages(ctx, tx, batch, selfUserID, mapThreadKey, touchedThreads); err != nil {
		return err
	}
	if err := persistSyncAttachmentsAndReactions(ctx, tx, batch, touchedThreads); err != nil {
		return err
	}
	if err := persistSyncPolls(ctx, tx, batch, mapThreadKey, touchedThreads); err != nil {
		return err
	}

	if err := msgstore.PersistMessageRanges(ctx, tx, batch, mapThreadKey); err != nil {
		return err
	}
	for waKey, preserved := range preservedByWA {
		waStr := strconv.FormatInt(waKey, 10)
		_, _ = tx.ExecContext(ctx, `UPDATE threads SET title=CASE WHEN title='' THEN ? ELSE title END, avatar_url=CASE WHEN avatar_url='' THEN ? ELSE avatar_url END, snippet=CASE WHEN snippet='' THEN ? ELSE snippet END WHERE id=?`,
			preserved.title, preserved.avatarURL, preserved.snippet, waStr)
	}
	for threadID := range touchedThreads {
		if err = refreshThreadSnippet(ctx, tx, threadID); err != nil {
			return err
		}
		if !opts.suppressSyncEvents {
			if _, err = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID); err != nil {
				return err
			}
		}
	}
	if !opts.suppressSyncEvents {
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
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	if !opts.suppressSyncEvents && (len(touchedThreads) > 0 || len(typingTouchedThreads) > 0) && len(notifiers) > 0 && notifiers[0] != nil {
		notifiers[0].Notify()
	}
	return nil
}
