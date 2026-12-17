package schema

import (
	"context"
	"database/sql"
	"strings"
)

func TouchMessageThread(ctx context.Context, tx *sql.Tx, touched map[string]struct{}, messageID string) error {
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

func NormalizeFolder(folder string) string {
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

func EnsureThreadColumns(db *sql.DB) error {
	if err := EnsureColumn(db, "folder", `ALTER TABLE threads ADD COLUMN folder TEXT NOT NULL DEFAULT 'inbox'`); err != nil {
		return err
	}
	if err := EnsureColumn(db, "last_read_at", `ALTER TABLE threads ADD COLUMN last_read_at INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}
	if err := EnsureColumn(db, "is_group", `ALTER TABLE threads ADD COLUMN is_group INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}
	return EnsureColumn(db, "is_e2ee", `ALTER TABLE threads ADD COLUMN is_e2ee INTEGER NOT NULL DEFAULT 0`)
}

func EnsureColumn(db *sql.DB, name, statement string) error {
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
