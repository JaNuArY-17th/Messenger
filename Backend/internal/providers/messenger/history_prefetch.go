package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	msgstore "messenger-native/backend/internal/providers/messenger/storage/messages"
	"strconv"
	"sync"
	"time"
)

type historyFetchResult struct {
	messageCount    int
	restoreRequired bool
	err             error
}

type historyPrefetchCall struct {
	done chan struct{}
	res  historyFetchResult
}

type historyPrefetcher struct {
	mu       sync.Mutex
	inFlight map[string]*historyPrefetchCall
}

// ensureThreadHistoryFetch deduplicates concurrent upstream history fetches per
// thread (singleflight) so a background prefetch and an active scroll request
// share the same upstream Lightspeed/E2EE round-trip.
func ensureThreadHistoryFetch(
	ctx context.Context,
	state *messengerRuntime,
	db *sql.DB,
	threadIDStr string,
	beforeMessageID string,
	timestamp int64,
) historyFetchResult {
	if state == nil || db == nil {
		return historyFetchResult{err: errors.New("Messenger backend is not initialized")}
	}

	p := &state.historyPrefetch
	p.mu.Lock()
	if p.inFlight == nil {
		p.inFlight = make(map[string]*historyPrefetchCall)
	}
	if existing := p.inFlight[threadIDStr]; existing != nil {
		p.mu.Unlock()
		select {
		case <-existing.done:
			return existing.res
		case <-ctx.Done():
			return historyFetchResult{err: ctx.Err()}
		}
	}
	call := &historyPrefetchCall{done: make(chan struct{})}
	p.inFlight[threadIDStr] = call
	p.mu.Unlock()

	go func() {
		fetchCtx, cancel := context.WithTimeout(context.Background(), 35*time.Second)
		defer cancel()
		res := executeThreadHistoryFetch(fetchCtx, state, db, threadIDStr, beforeMessageID, timestamp)
		p.mu.Lock()
		call.res = res
		delete(p.inFlight, threadIDStr)
		close(call.done)
		p.mu.Unlock()
	}()

	select {
	case <-call.done:
		return call.res
	case <-ctx.Done():
		return historyFetchResult{err: ctx.Err()}
	}
}

// scheduleThreadHistoryPrefetch starts a single non-blocking background fetch
// for the next upstream page when local SQLite cache is running low.
func scheduleThreadHistoryPrefetch(
	state *messengerRuntime,
	db *sql.DB,
	threadIDStr string,
	beforeMessageID string,
	timestamp int64,
) {
	if state == nil || db == nil || threadIDStr == "" || beforeMessageID == "" {
		return
	}
	state.mu.RLock()
	connected := state.client != nil && state.status == "connected" && state.userID > 0
	hasOverride := state.historyFetchOverride != nil
	state.mu.RUnlock()
	if !connected && !hasOverride {
		return
	}

	p := &state.historyPrefetch
	p.mu.Lock()
	if p.inFlight != nil && p.inFlight[threadIDStr] != nil {
		p.mu.Unlock()
		return
	}
	p.mu.Unlock()

	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
		defer cancel()
		_ = ensureThreadHistoryFetch(ctx, state, db, threadIDStr, beforeMessageID, timestamp)
	}()
}

func executeThreadHistoryFetch(
	ctx context.Context,
	state *messengerRuntime,
	db *sql.DB,
	threadIDStr string,
	beforeMessageID string,
	timestamp int64,
) historyFetchResult {
	state.mu.RLock()
	client, status, userID, override := state.client, state.status, state.userID, state.historyFetchOverride
	state.mu.RUnlock()

	if override != nil {
		count, restoreRequired, err := override(ctx, threadIDStr, timestamp, beforeMessageID)
		return historyFetchResult{messageCount: count, restoreRequired: restoreRequired, err: err}
	}
	if client == nil || status != "connected" || userID <= 0 {
		return historyFetchResult{err: errors.New("Messenger is not connected")}
	}

	threadID, err := strconv.ParseInt(threadIDStr, 10, 64)
	if err != nil || threadID <= 0 {
		return historyFetchResult{err: errors.New("invalid thread ID")}
	}
	if beforeMessageID != "" && timestamp <= 0 {
		if err := db.QueryRowContext(ctx, `SELECT timestamp FROM messages WHERE id=? AND thread_id=?`, beforeMessageID, threadIDStr).Scan(&timestamp); err != nil {
			return historyFetchResult{err: errors.New("history anchor is unavailable")}
		}
	}

	var isE2EE, isGroup bool
	_ = db.QueryRowContext(ctx, `SELECT is_e2ee, is_group FROM threads WHERE id=?`, threadIDStr).Scan(&isE2EE, &isGroup)
	var openThreadIDStr string
	if hasCutovers, tblErr := msgstore.TableExistsInDB(ctx, db, "thread_cutovers"); tblErr == nil && hasCutovers {
		_ = db.QueryRowContext(ctx, `SELECT open_thread_id FROM thread_cutovers WHERE e2ee_thread_id=?`, threadIDStr).Scan(&openThreadIDStr)
	}
	openThreadKey, _ := strconv.ParseInt(openThreadIDStr, 10, 64)

	messageCount := 0
	if isE2EE {
		state.historyMu.Lock()
		device, devErr := readHistoryDevice(ctx, db, userID)
		state.historyMu.Unlock()
		if devErr != nil {
			return historyFetchResult{err: errors.New("encrypted history state unavailable")}
		}
		if device == nil || device.ID == "" {
			if openThreadKey > 0 {
				var exhausted bool
				messageCount, exhausted, err = executeLightspeedHistoryFetch(ctx, state, client, openThreadKey, timestamp, beforeMessageID, threadID)
				if err != nil {
					return historyFetchResult{err: err}
				}
				if exhausted {
					_, _ = db.ExecContext(ctx, `INSERT INTO thread_message_ranges (thread_id, has_more_before, updated_at) VALUES (?, 0, ?) ON CONFLICT(thread_id) DO UPDATE SET has_more_before=0, updated_at=excluded.updated_at`, threadIDStr, time.Now().UnixMilli())
				}
			} else {
				return historyFetchResult{restoreRequired: true}
			}
		} else {
			var cursor encryptedBackfillCursor
			var rawCursor string
			_ = db.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key=?`, encryptedBackfillStateKey(userID, threadIDStr)).Scan(&rawCursor)
			if rawCursor != "" {
				_ = json.Unmarshal([]byte(rawCursor), &cursor)
			}
			hasMoreEncrypted := !cursor.Complete
			if hasMoreEncrypted || (beforeMessageID == "" && messageCount == 0) {
				var fetchErr error
				messageCount, hasMoreEncrypted, fetchErr = fetchEncryptedThreadPage(ctx, state, client, userID, threadIDStr, isGroup, timestamp, scrollArchivePageSize)
				if fetchErr != nil {
					return historyFetchResult{err: fetchErr}
				}
			}
			if !hasMoreEncrypted && messageCount == 0 && openThreadKey > 0 {
				var exhausted bool
				messageCount, exhausted, err = executeLightspeedHistoryFetch(ctx, state, client, openThreadKey, timestamp, beforeMessageID, threadID)
				if err != nil {
					return historyFetchResult{err: err}
				}
				if exhausted {
					_, _ = db.ExecContext(ctx, `INSERT INTO thread_message_ranges (thread_id, has_more_before, updated_at) VALUES (?, 0, ?) ON CONFLICT(thread_id) DO UPDATE SET has_more_before=0, updated_at=excluded.updated_at`, threadIDStr, time.Now().UnixMilli())
				}
			}
		}
	} else {
		var exhausted bool
		messageCount, exhausted, err = executeLightspeedHistoryFetch(ctx, state, client, threadID, timestamp, beforeMessageID, 0)
		if err != nil {
			return historyFetchResult{err: err}
		}
		if exhausted {
			if _, err := db.ExecContext(ctx, `INSERT INTO thread_message_ranges (thread_id, has_more_before, updated_at) VALUES (?, 0, ?) ON CONFLICT(thread_id) DO UPDATE SET has_more_before=0, updated_at=excluded.updated_at`, threadIDStr, time.Now().UnixMilli()); err != nil {
				return historyFetchResult{err: err}
			}
		}
	}

	return historyFetchResult{messageCount: messageCount}
}
