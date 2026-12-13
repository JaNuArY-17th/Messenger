package main

import (
	"context"
	"database/sql"
	"strconv"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

type messageHistoryAvailability struct {
	State         string `json:"state"`
	HasMoreBefore *bool  `json:"hasMoreBefore"`
}

func readMessageHistoryAvailability(ctx context.Context, db *sql.DB, threadID string) (messageHistoryAvailability, error) {
	var hasMore bool
	err := db.QueryRowContext(ctx, `SELECT has_more_before FROM thread_message_ranges WHERE thread_id=?`, threadID).Scan(&hasMore)
	if err != nil && err != sql.ErrNoRows {
		return messageHistoryAvailability{}, err
	}
	availability := messageHistoryAvailability{State: "unknown"}
	if err == nil {
		availability.HasMoreBefore = &hasMore
		if hasMore {
			availability.State = "more"
		} else {
			availability.State = "exhausted"
		}
	}
	return availability, nil
}

func persistMessageRanges(ctx context.Context, tx *sql.Tx, batch *table.LSTable) error {
	for _, messageRange := range batch.LSInsertNewMessageRange {
		threadID := strconv.FormatInt(messageRange.ThreadKey, 10)
		if _, err := tx.ExecContext(ctx, `INSERT INTO thread_message_ranges (thread_id, has_more_before, updated_at) VALUES (?, ?, ?) ON CONFLICT(thread_id) DO UPDATE SET has_more_before=excluded.has_more_before, updated_at=excluded.updated_at`, threadID, messageRange.HasMoreBefore, time.Now().UnixMilli()); err != nil {
			return err
		}
	}
	for _, update := range batch.LSUpdateExistingMessageRange {
		if update.UnknownBool2 && !update.UnknownBool3 {
			continue
		}
		threadID := strconv.FormatInt(update.ThreadKey, 10)
		if _, err := tx.ExecContext(ctx, `INSERT INTO thread_message_ranges (thread_id, has_more_before, updated_at) VALUES (?, 0, ?) ON CONFLICT(thread_id) DO UPDATE SET has_more_before=0, updated_at=excluded.updated_at`, threadID, time.Now().UnixMilli()); err != nil {
			return err
		}
	}
	for _, deleted := range batch.LSDeleteExistingMessageRanges {
		if _, err := tx.ExecContext(ctx, `DELETE FROM thread_message_ranges WHERE thread_id=?`, strconv.FormatInt(deleted.ConsistentThreadFbid, 10)); err != nil {
			return err
		}
	}
	return nil
}
