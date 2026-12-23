package accounts

import (
	"context"
	"database/sql"
	"errors"
)

func Prepare(ctx context.Context, db *sql.DB, userID string) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var current string
	err = tx.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key='messenger_user_id'`).Scan(&current)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	if current != userID {
		for _, statement := range []string{`DELETE FROM conversation_themes`, `DELETE FROM thread_themes`, `DELETE FROM message_attachments`, `DELETE FROM thread_message_ranges`, `DELETE FROM thread_read_receipts`, `DELETE FROM thread_delivery_receipts`, `DELETE FROM thread_participants`, `DELETE FROM contacts`, `DELETE FROM threads`, `DELETE FROM outbox`} {
			if _, err := tx.ExecContext(ctx, statement); err != nil {
				return err
			}
		}
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value`, userID); err != nil {
		return err
	}
	return tx.Commit()
}
