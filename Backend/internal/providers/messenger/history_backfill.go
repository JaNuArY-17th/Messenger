package messenger

import (
	"context"
	"database/sql"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix"
)

type encryptedBackfillCursor struct {
	Before   int64 `json:"before"`
	Complete bool  `json:"complete"`
}

type historyThreadItem struct {
	id      string
	isGroup bool
}

func listE2EEThreadsOrdered(ctx context.Context, db *sql.DB) ([]historyThreadItem, error) {
	rows, err := db.QueryContext(ctx, `SELECT id, is_group FROM threads WHERE is_e2ee=1 ORDER BY updated_at DESC`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var threads []historyThreadItem
	for rows.Next() {
		var thread historyThreadItem
		if err := rows.Scan(&thread.id, &thread.isGroup); err != nil {
			return nil, err
		}
		threads = append(threads, thread)
	}
	return threads, rows.Err()
}

// runEncryptedHistoryPreviewBackfill fetches 1 latest page for every E2EE thread with 0 local messages.
// It uses historyPreviewMu so it is never blocked by deep Phase 2 backfill.
func runEncryptedHistoryPreviewBackfill(state *messengerRuntime, client *messagix.Client, userID int64) {
	if state == nil || state.db == nil || client == nil || userID <= 0 {
		return
	}
	state.historyPreviewMu.Lock()
	defer state.historyPreviewMu.Unlock()

	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Minute)
	defer cancel()

	state.historyMu.Lock()
	device, err := readHistoryDevice(ctx, state.db, userID)
	state.historyMu.Unlock()
	if err != nil || device == nil || device.ID == "" {
		return
	}

	threads, err := listE2EEThreadsOrdered(ctx, state.db)
	if err != nil {
		return
	}

	fetchedAny := false
	for _, thread := range threads {
		if ctx.Err() != nil {
			return
		}
		var msgCount int
		if err := state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM messages WHERE thread_id=?`, thread.id).Scan(&msgCount); err == nil && msgCount > 0 {
			continue
		}
		fetched, _, fetchErr := fetchEncryptedThreadPage(ctx, state, client, userID, thread.id, thread.isGroup, 0, defaultArchivePageSize)
		if fetchErr != nil {
			state.recordDiagnosticError("e2ee_preview_backfill", fetchErr)
		} else if fetched > 0 {
			fetchedAny = true
		}
		select {
		case <-time.After(100 * time.Millisecond):
		case <-ctx.Done():
			return
		}
	}
	if fetchedAny {
		go hydrateMissingContactsAsync(state)
	}
}

func runEncryptedHistoryBackfill(state *messengerRuntime, client *messagix.Client, userID int64) {
	runEncryptedHistoryPreviewBackfill(state, client, userID)

	state.historyRunMu.Lock()
	defer state.historyRunMu.Unlock()
	ctx, cancel := context.WithTimeout(context.Background(), 24*time.Hour)
	defer cancel()
	state.historyMu.Lock()
	device, err := readHistoryDevice(ctx, state.db, userID)
	state.historyMu.Unlock()
	if err != nil || device == nil || device.ID == "" {
		return
	}
	threads, err := listE2EEThreadsOrdered(ctx, state.db)
	if err != nil {
		return
	}

	// Phase 2 (deep backfill pass): paginate remaining older pages for all E2EE threads.
	for _, thread := range threads {
		if ctx.Err() != nil {
			return
		}
		if updated, loadErr := readHistoryDevice(ctx, state.db, userID); loadErr == nil && updated != nil {
			device = updated
		}
		if err := backfillEncryptedThread(ctx, state, client, userID, device, thread.id, thread.isGroup); err != nil {
			state.recordDiagnosticError("e2ee_deep_backfill", err)
			continue
		}
	}
}
