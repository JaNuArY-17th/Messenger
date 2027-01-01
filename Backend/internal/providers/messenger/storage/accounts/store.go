package accounts

import (
	"context"
	"database/sql"
	"errors"
)

func ClearAccountDataTx(ctx context.Context, tx *sql.Tx) error {
	staticTables := []string{
		"conversation_themes",
		"thread_themes",
		"messages",
		"message_attachments",
		"thread_message_ranges",
		"thread_read_receipts",
		"thread_delivery_receipts",
		"thread_participants",
		"contacts",
		"threads",
		"outbox",
		"polls",
		"poll_options",
		"poll_votes",
		"pinned_messages",
		"forward_requests",
		"hybrid_thread_mappings",
		"thread_cutovers",
		"typing_indicators",
		"sync_events",
	}
	existing := make(map[string]bool)
	rows, err := tx.QueryContext(ctx, `SELECT name FROM sqlite_master WHERE type='table'`)
	if err != nil {
		return err
	}
	var allTables []string
	for rows.Next() {
		var name string
		if scanErr := rows.Scan(&name); scanErr != nil {
			_ = rows.Close()
			return scanErr
		}
		existing[name] = true
		allTables = append(allTables, name)
	}
	if err := rows.Err(); err != nil {
		_ = rows.Close()
		return err
	}
	_ = rows.Close()

	for _, table := range staticTables {
		if existing[table] {
			if _, err := tx.ExecContext(ctx, `DELETE FROM "`+table+`"`); err != nil {
				return err
			}
		}
	}
	if existing["drafts"] && existing["backend_meta"] {
		if _, err := tx.ExecContext(ctx, `DELETE FROM drafts WHERE account_id=(SELECT value FROM backend_meta WHERE key='messenger_user_id')`); err != nil {
			return err
		}
	}
	for _, name := range allTables {
		if len(name) >= 10 && name[:10] == "whatsmeow_" && name != "whatsmeow_version" {
			if _, err := tx.ExecContext(ctx, `DELETE FROM "`+name+`"`); err != nil {
				return err
			}
		}
	}
	if existing["backend_meta"] {
		if _, err := tx.ExecContext(ctx, `DELETE FROM backend_meta WHERE key LIKE 'secure_history_backfill:%' OR key LIKE 'secure_history_device:%' OR key LIKE 'whatsmeow_device_id:%' OR key LIKE 'history_device_%' OR key LIKE 'encrypted_backfill_%' OR key LIKE 'thread_backfill_%'`); err != nil {
			return err
		}
	}
	return nil
}

func ClearAccountData(ctx context.Context, db *sql.DB) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err := ClearAccountDataTx(ctx, tx); err != nil {
		return err
	}
	return tx.Commit()
}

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
		if err := ClearAccountDataTx(ctx, tx); err != nil {
			return err
		}
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value`, userID); err != nil {
		return err
	}
	return tx.Commit()
}
