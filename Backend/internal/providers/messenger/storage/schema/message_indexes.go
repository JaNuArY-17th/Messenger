package schema

import (
	"context"
	"database/sql"
)

func EnsureMessageIndexes(ctx context.Context, db *sql.DB) error {
	_, err := db.ExecContext(ctx, `CREATE INDEX IF NOT EXISTS messages_thread_timestamp_id ON messages(thread_id, timestamp DESC, id DESC)`)
	return err
}

func EnsureMessageSearch(ctx context.Context, db *sql.DB) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	statements := []string{
		`CREATE VIRTUAL TABLE IF NOT EXISTS message_search USING fts5(thread_id UNINDEXED, body, content='messages', content_rowid='rowid', tokenize='unicode61 remove_diacritics 2')`,
		`CREATE TRIGGER IF NOT EXISTS messages_search_after_insert AFTER INSERT ON messages BEGIN INSERT INTO message_search(rowid, thread_id, body) VALUES (new.rowid, new.thread_id, new.body); END`,
		`CREATE TRIGGER IF NOT EXISTS messages_search_after_delete AFTER DELETE ON messages BEGIN INSERT INTO message_search(message_search, rowid, thread_id, body) VALUES ('delete', old.rowid, old.thread_id, old.body); END`,
		`CREATE TRIGGER IF NOT EXISTS messages_search_after_update AFTER UPDATE OF thread_id, body ON messages BEGIN INSERT INTO message_search(message_search, rowid, thread_id, body) VALUES ('delete', old.rowid, old.thread_id, old.body); INSERT INTO message_search(rowid, thread_id, body) VALUES (new.rowid, new.thread_id, new.body); END`,
	}
	for _, statement := range statements {
		if _, err := tx.ExecContext(ctx, statement); err != nil {
			return err
		}
	}
	var initialized string
	err = tx.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key='message_search_fts5_v1'`).Scan(&initialized)
	if err != nil && err != sql.ErrNoRows {
		return err
	}
	if err == sql.ErrNoRows {
		if _, err := tx.ExecContext(ctx, `INSERT INTO message_search(message_search) VALUES ('rebuild')`); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO backend_meta(key, value) VALUES ('message_search_fts5_v1', '1')`); err != nil {
			return err
		}
	}
	return tx.Commit()
}
