package typing

import (
	"context"
	"database/sql"
	"time"
)

type Store struct{ DB *sql.DB }

func (s Store) IsTyping(ctx context.Context, thread string) (bool, error) {
	var active bool
	err := s.DB.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM typing_indicators WHERE thread_id=? AND expires_at>?)`, thread, time.Now().UnixMilli()).Scan(&active)
	return active, err
}
