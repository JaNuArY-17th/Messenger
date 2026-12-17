package drafts

import (
	"context"
	"database/sql"
	"time"
)

type Store struct{ DB *sql.DB }

func (s Store) Load(ctx context.Context, account, thread string) (string, error) {
	var body string
	err := s.DB.QueryRowContext(ctx, `SELECT body FROM drafts WHERE account_id=? AND thread_id=?`, account, thread).Scan(&body)
	if err == sql.ErrNoRows {
		err = nil
	}
	return body, err
}
func (s Store) Save(ctx context.Context, account, thread, body string) error {
	_, err := s.DB.ExecContext(ctx, `INSERT INTO drafts(account_id, thread_id, body, updated_at) VALUES(?, ?, ?, ?) ON CONFLICT(account_id, thread_id) DO UPDATE SET body=excluded.body, updated_at=excluded.updated_at`, account, thread, body, time.Now().UnixMilli())
	return err
}
func (s Store) Delete(ctx context.Context, account, thread string) error {
	_, err := s.DB.ExecContext(ctx, `DELETE FROM drafts WHERE account_id=? AND thread_id=?`, account, thread)
	return err
}
