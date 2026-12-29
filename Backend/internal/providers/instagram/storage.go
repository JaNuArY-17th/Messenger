package instagram

import (
	"context"
	"database/sql"
	"encoding/json"
	"time"
)

func initInstagramMessageSchema(db *sql.DB) error {
	if db == nil {
		return nil
	}
	_, err := db.Exec(`
CREATE TABLE IF NOT EXISTS instagram_messages (
	account TEXT NOT NULL,
	thread_id TEXT NOT NULL,
	id TEXT NOT NULL,
	ts INTEGER NOT NULL,
	payload TEXT NOT NULL,
	PRIMARY KEY(account, thread_id, id)
);
CREATE INDEX IF NOT EXISTS instagram_messages_order ON instagram_messages(account, thread_id, ts DESC, id DESC);
CREATE TABLE IF NOT EXISTS instagram_cursors (
	account TEXT NOT NULL,
	thread_id TEXT NOT NULL,
	next_cursor TEXT NOT NULL DEFAULT '',
	has_more INTEGER NOT NULL DEFAULT 0,
	updated_at INTEGER NOT NULL DEFAULT 0,
	PRIMARY KEY(account, thread_id)
);`)
	return err
}

func saveInstagramPage(ctx context.Context, db *sql.DB, account, threadID string, page instagramPageResult, updateCursor bool) {
	if db == nil || account == "" || threadID == "" {
		return
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return
	}
	defer func() { _ = tx.Rollback() }()
	stmt, err := tx.PrepareContext(ctx, `INSERT OR REPLACE INTO instagram_messages(account, thread_id, id, ts, payload) VALUES (?, ?, ?, ?, ?)`)
	if err != nil {
		return
	}
	defer stmt.Close()
	for _, msg := range page.messages {
		if msg.ID == "" {
			continue
		}
		raw, err := json.Marshal(msg)
		if err != nil {
			continue
		}
		if _, err := stmt.ExecContext(ctx, account, threadID, msg.ID, msg.Timestamp, string(raw)); err != nil {
			return
		}
	}
	if len(page.ignoredIDs) > 0 {
		delStmt, err := tx.PrepareContext(ctx, `DELETE FROM instagram_messages WHERE account=? AND thread_id=? AND id=?`)
		if err == nil {
			defer delStmt.Close()
			for _, id := range page.ignoredIDs {
				if id != "" {
					_, _ = delStmt.ExecContext(ctx, account, threadID, id)
				}
			}
		}
	}
	if updateCursor {
		hasMoreInt := 0
		if page.hasMore {
			hasMoreInt = 1
		}
		_, _ = tx.ExecContext(ctx, `INSERT OR REPLACE INTO instagram_cursors(account, thread_id, next_cursor, has_more, updated_at) VALUES (?, ?, ?, ?, ?)`,
			account, threadID, page.nextCursor, hasMoreInt, time.Now().UnixMilli())
	}
	_ = tx.Commit()
}

func loadInstagramCachedInitialPage(ctx context.Context, db *sql.DB, account, threadID string, limit int) (instagramPageResult, bool) {
	if db == nil || account == "" || threadID == "" || limit <= 0 {
		return instagramPageResult{}, false
	}
	rows, err := db.QueryContext(ctx, `SELECT payload FROM instagram_messages WHERE account=? AND thread_id=? ORDER BY ts DESC, id DESC LIMIT ?`, account, threadID, limit)
	if err != nil {
		return instagramPageResult{}, false
	}
	defer rows.Close()
	msgs := []message{}
	for rows.Next() {
		var raw string
		if err := rows.Scan(&raw); err != nil {
			return instagramPageResult{}, false
		}
		var m message
		if err := json.Unmarshal([]byte(raw), &m); err == nil && m.ID != "" {
			msgs = append(msgs, m)
		}
	}
	if rows.Err() != nil || len(msgs) == 0 {
		return instagramPageResult{}, false
	}
	var nextCursor string
	var hasMoreInt int
	_ = db.QueryRowContext(ctx, `SELECT next_cursor, has_more FROM instagram_cursors WHERE account=? AND thread_id=?`, account, threadID).Scan(&nextCursor, &hasMoreInt)
	return instagramPageResult{
		messages:   msgs,
		nextCursor: nextCursor,
		hasMore:    hasMoreInt != 0 && nextCursor != "",
	}, true
}
