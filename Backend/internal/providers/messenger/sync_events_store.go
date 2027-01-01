package messenger

import (
	"context"
	"database/sql"
	"errors"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"strconv"
)

func persistLocalThreadMutation(ctx context.Context, db *sql.DB, notifier *eventstore.Notifier, threadID string, update func(*sql.Tx) error) error {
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
		notifier.Notify()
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

func persistLocalReadState(ctx context.Context, db *sql.DB, notifier *eventstore.Notifier, threadID string, watermark int64) error {
	return persistLocalThreadMutation(ctx, db, notifier, threadID, func(tx *sql.Tx) error {
		var (
			result sql.Result
			err    error
		)
		if schema.TxColumnExists(ctx, tx, "threads", "updated_at") {
			result, err = tx.ExecContext(ctx, `UPDATE threads SET unread=CASE WHEN updated_at<=? OR (? >= 1000000000000 AND ?/1000 >= updated_at/1000) THEN 0 ELSE unread END, last_read_at=MAX(last_read_at, ?, CASE WHEN ? >= 1000000000000 AND ?/1000 >= updated_at/1000 THEN updated_at ELSE 0 END) WHERE id=?`, watermark, watermark, watermark, watermark, watermark, watermark, threadID)
		} else {
			result, err = tx.ExecContext(ctx, `UPDATE threads SET unread=0, last_read_at=MAX(last_read_at, ?) WHERE id=?`, watermark, threadID)
		}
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

func resolveLightspeedThreadKey(ctx context.Context, db *sql.DB, threadID string, fallback int64) int64 {
	if db == nil || threadID == "" {
		return fallback
	}
	if exists, err := schema.TableExists(ctx, db, "hybrid_thread_mappings"); err != nil || !exists {
		return fallback
	}
	var mapped string
	if err := db.QueryRowContext(ctx, `SELECT fb_thread_key FROM hybrid_thread_mappings WHERE wa_thread_jid=? LIMIT 1`, threadID).Scan(&mapped); err != nil || mapped == "" {
		return fallback
	}
	if parsed, err := strconv.ParseInt(mapped, 10, 64); err == nil && parsed > 0 {
		return parsed
	}
	return fallback
}

func deleteThreadCascade(ctx context.Context, tx *sql.Tx, threadID string) error {
	if schema.TxTableExists(ctx, tx, "messages") {
		if schema.TxTableExists(ctx, tx, "message_attachments") {
			if _, err := tx.ExecContext(ctx, `DELETE FROM message_attachments WHERE message_id IN (SELECT id FROM messages WHERE thread_id=?)`, threadID); err != nil {
				return err
			}
		}
		if schema.TxTableExists(ctx, tx, "reactions") {
			if _, err := tx.ExecContext(ctx, `DELETE FROM reactions WHERE message_id IN (SELECT id FROM messages WHERE thread_id=?)`, threadID); err != nil {
				return err
			}
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM messages WHERE thread_id=?`, threadID); err != nil {
			return err
		}
	}
	for _, tbl := range []string{
		"pinned_messages",
		"drafts",
		"thread_participants",
		"thread_mutes",
		"thread_themes",
		"thread_read_receipts",
		"thread_delivery_receipts",
		"thread_message_ranges",
		"typing_indicators",
	} {
		if schema.TxTableExists(ctx, tx, tbl) {
			if _, err := tx.ExecContext(ctx, `DELETE FROM `+tbl+` WHERE thread_id=?`, threadID); err != nil {
				return err
			}
		}
	}
	_, err := tx.ExecContext(ctx, `DELETE FROM threads WHERE id=?`, threadID)
	return err
}

func persistLocalMuteState(ctx context.Context, db *sql.DB, notifier *eventstore.Notifier, threadID string, muted bool) error {
	return persistLocalThreadMutation(ctx, db, notifier, threadID, func(tx *sql.Tx) error {
		if muted {
			var hasMuteUntil int
			if tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM pragma_table_info('thread_mutes') WHERE name='mute_until_ms'`).Scan(&hasMuteUntil) == nil && hasMuteUntil > 0 {
				_, err := tx.ExecContext(ctx, `INSERT INTO thread_mutes (thread_id, muted, mute_until_ms) VALUES (?, 1, 0) ON CONFLICT(thread_id) DO UPDATE SET muted=1, mute_until_ms=0`, threadID)
				return err
			}
			_, err := tx.ExecContext(ctx, `INSERT INTO thread_mutes (thread_id, muted) VALUES (?, 1) ON CONFLICT(thread_id) DO UPDATE SET muted=1`, threadID)
			return err
		}
		_, err := tx.ExecContext(ctx, `DELETE FROM thread_mutes WHERE thread_id=?`, threadID)
		return err
	})
}
