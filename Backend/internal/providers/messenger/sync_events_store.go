package messenger

import (
	"context"
	"database/sql"
	"errors"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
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

func persistLocalMuteState(ctx context.Context, db *sql.DB, notifier *eventstore.Notifier, threadID string, muted bool) error {
	return persistLocalThreadMutation(ctx, db, notifier, threadID, func(tx *sql.Tx) error {
		if muted {
			_, err := tx.ExecContext(ctx, `INSERT INTO thread_mutes (thread_id, muted) VALUES (?, 1) ON CONFLICT(thread_id) DO UPDATE SET muted=1`, threadID)
			return err
		}
		_, err := tx.ExecContext(ctx, `DELETE FROM thread_mutes WHERE thread_id=?`, threadID)
		return err
	})
}
