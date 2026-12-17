package messages

import (
	"context"
	"database/sql"
	"strconv"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

type MessageHistoryAvailability struct {
	State         string `json:"state"`
	HasMoreBefore *bool  `json:"hasMoreBefore"`
}

func ReadMessageHistoryAvailability(ctx context.Context, db *sql.DB, threadID string) (MessageHistoryAvailability, error) {
	var hasMore bool
	err := db.QueryRowContext(ctx, `SELECT has_more_before FROM thread_message_ranges WHERE thread_id=?`, threadID).Scan(&hasMore)
	if err != nil && err != sql.ErrNoRows {
		return MessageHistoryAvailability{}, err
	}
	availability := MessageHistoryAvailability{State: "unknown"}
	if err == nil {
		availability.HasMoreBefore = &hasMore
		if hasMore {
			availability.State = "more"
		} else {
			availability.State = "exhausted"
		}
		return availability, nil
	}

	// Detect E2EE threads that have no cached messages and no enrolled backup device yet.
	hasThreadsTable, tblErr := TableExistsInDB(ctx, db, "threads")
	if tblErr == nil && hasThreadsTable {
		var isE2EE bool
		if scanErr := db.QueryRowContext(ctx, `SELECT is_e2ee FROM threads WHERE id=?`, threadID).Scan(&isE2EE); scanErr == nil && isE2EE {
			var msgCount int
			if cntErr := db.QueryRowContext(ctx, `SELECT COUNT(*) FROM messages WHERE thread_id=?`, threadID).Scan(&msgCount); cntErr == nil && msgCount == 0 {
				var enrolled int
				_ = db.QueryRowContext(ctx, `SELECT COUNT(*) FROM backend_meta WHERE key LIKE 'secure_history_device:%'`).Scan(&enrolled)
				if enrolled == 0 {
					availability.State = "restore_required"
					return availability, nil
				}
			}
		}
	}
	return availability, nil
}

func TableExistsInDB(ctx context.Context, db *sql.DB, name string) (bool, error) {
	var count int
	if err := db.QueryRowContext(ctx, `SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name=?`, name).Scan(&count); err != nil {
		return false, err
	}
	return count > 0, nil
}

func PersistMessageRanges(ctx context.Context, tx *sql.Tx, batch *table.LSTable, mapThreadKey func(int64) int64) error {
	resolveKey := func(raw int64) int64 {
		if mapThreadKey != nil {
			return mapThreadKey(raw)
		}
		return raw
	}
	for _, messageRange := range batch.LSInsertNewMessageRange {
		threadID := strconv.FormatInt(resolveKey(messageRange.ThreadKey), 10)
		if _, err := tx.ExecContext(ctx, `INSERT INTO thread_message_ranges (thread_id, has_more_before, updated_at) VALUES (?, ?, ?) ON CONFLICT(thread_id) DO UPDATE SET has_more_before=excluded.has_more_before, updated_at=excluded.updated_at`, threadID, messageRange.HasMoreBefore, time.Now().UnixMilli()); err != nil {
			return err
		}
	}
	for _, update := range batch.LSUpdateExistingMessageRange {
		// Per mautrix-meta backfill.go: UnknownBool2 && !UnknownBool3 clears HasMoreBefore; the inverse clears HasMoreAfter.
		if !(update.UnknownBool2 && !update.UnknownBool3) {
			continue
		}
		threadID := strconv.FormatInt(resolveKey(update.ThreadKey), 10)
		if _, err := tx.ExecContext(ctx, `INSERT INTO thread_message_ranges (thread_id, has_more_before, updated_at) VALUES (?, 0, ?) ON CONFLICT(thread_id) DO UPDATE SET has_more_before=0, updated_at=excluded.updated_at`, threadID, time.Now().UnixMilli()); err != nil {
			return err
		}
	}
	for _, deleted := range batch.LSDeleteExistingMessageRanges {
		if _, err := tx.ExecContext(ctx, `DELETE FROM thread_message_ranges WHERE thread_id=?`, strconv.FormatInt(resolveKey(deleted.ConsistentThreadFbid), 10)); err != nil {
			return err
		}
	}
	return nil
}
