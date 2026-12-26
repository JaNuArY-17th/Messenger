package messenger

import (
	"context"
	"database/sql"
	"strconv"
	"strings"
	"sync"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

const (
	headGapCooldown          = 8 * time.Second
	headGapUnchangedBackoff  = 60 * time.Second
	activeThreadTTL          = 10 * time.Minute
	sequenceBumpDebounce     = 450 * time.Millisecond
	sequenceBumpMinInterval  = 3 * time.Second
	maxHeadGapConcurrency    = 2
	maxHeadGapTrackedThreads = 512
	headGapFetchTimeout      = 20 * time.Second
)

type headGapState struct {
	mu                     sync.Mutex
	inFlight               map[string]struct{}
	lastAttempt            map[string]time.Time
	lastAttemptUpdatedAt   map[string]int64
	lastAttemptGrew        map[string]bool
	activeThreadID         string
	activeThreadAt         time.Time
	sem                    chan struct{}
	sequenceBumpTimer      *time.Timer
	sequenceBumpGeneration uint64
	lastSequenceBumpFetch  time.Time
	// Test overrides (nil / zero in production).
	fetchOverride                func(ctx context.Context, threadID string) (*table.LSTable, error)
	cooldownOverride             time.Duration
	sequenceBumpDebounceOverride time.Duration
	sequenceBumpCooldownOverride time.Duration
}

func (s *headGapState) ensureLocked() {
	if s.inFlight == nil {
		s.inFlight = make(map[string]struct{})
	}
	if s.lastAttempt == nil {
		s.lastAttempt = make(map[string]time.Time)
	}
	if s.lastAttemptUpdatedAt == nil {
		s.lastAttemptUpdatedAt = make(map[string]int64)
	}
	if s.lastAttemptGrew == nil {
		s.lastAttemptGrew = make(map[string]bool)
	}
	if s.sem == nil {
		s.sem = make(chan struct{}, maxHeadGapConcurrency)
	}
}

func (s *headGapState) pruneLocked(now time.Time) {
	if len(s.lastAttempt) < maxHeadGapTrackedThreads {
		return
	}
	for id, attempted := range s.lastAttempt {
		if now.Sub(attempted) >= headGapUnchangedBackoff {
			delete(s.lastAttempt, id)
			delete(s.lastAttemptUpdatedAt, id)
			delete(s.lastAttemptGrew, id)
		}
	}
}

func resetHeadGapState(state *messengerRuntime) {
	if state == nil {
		return
	}
	h := &state.headGap
	h.mu.Lock()
	if h.sequenceBumpTimer != nil {
		h.sequenceBumpTimer.Stop()
		h.sequenceBumpTimer = nil
	}
	h.sequenceBumpGeneration++
	h.inFlight = nil
	h.lastAttempt = nil
	h.lastAttemptUpdatedAt = nil
	h.lastAttemptGrew = nil
	h.activeThreadID = ""
	h.activeThreadAt = time.Time{}
	h.lastSequenceBumpFetch = time.Time{}
	h.mu.Unlock()
}

func setActiveNonE2EEThread(state *messengerRuntime, threadID string) {
	if state == nil || threadID == "" {
		return
	}
	if _, err := strconv.ParseInt(threadID, 10, 64); err != nil {
		return
	}
	h := &state.headGap
	h.mu.Lock()
	h.activeThreadID = threadID
	h.activeThreadAt = time.Now()
	h.mu.Unlock()
}

// isSequenceOnlyMailboxBump matches mautrix-meta's sequence-only db=1 transaction
// detection (pkg/messagix/mailboxresnapshot.go:isSequenceOnlyMailboxTransaction).
// On MessengerOpenWrite accounts, Meta sends this bump instead of message rows
// over the web DGW stream.
func isSequenceOnlyMailboxBump(tbl *table.LSTable) bool {
	if tbl == nil {
		return false
	}
	blocks := tbl.GetLSExecuteFirstBlockForSyncTransactionV4()
	if len(blocks) != 1 || blocks[0].DatabaseID != 1 || len(tbl.LSUpsertSequenceId) == 0 {
		return false
	}
	for _, field := range tbl.NonNilFields() {
		switch field {
		case "LSExecuteFirstBlockForSyncTransaction", "LSExecuteFirstBlockForSyncTransactionV4",
			"LSExecuteFinallyBlockForSyncTransaction", "LSUpsertSequenceId", "LSDisableSyncForSyncGroup":
		default:
			return false
		}
	}
	return true
}

func collectThreadIDsFromTable(tbl *table.LSTable, remap map[int64]int64) []string {
	if tbl == nil {
		return nil
	}
	seen := make(map[int64]struct{})
	add := func(raw int64) {
		if raw == 0 {
			return
		}
		if remap != nil {
			if mapped, ok := remap[raw]; ok && mapped != 0 {
				raw = mapped
			}
		}
		if raw > 0 {
			seen[raw] = struct{}{}
		}
	}
	for _, t := range tbl.LSDeleteThenInsertThread {
		if t != nil {
			add(t.ThreadKey)
		}
	}
	for _, t := range tbl.LSUpdateOrInsertThread {
		if t != nil {
			add(t.ThreadKey)
		}
	}
	for _, s := range tbl.LSUpdateThreadSnippet {
		if s != nil {
			add(s.ThreadKey)
		}
	}
	for _, b := range tbl.LSBumpThread {
		if b != nil {
			add(b.ThreadKey)
		}
	}
	for _, r := range tbl.LSRefreshLastActivityTimestamp {
		if r != nil {
			add(r.ThreadKey)
		}
	}
	if len(seen) == 0 {
		return nil
	}
	out := make([]string, 0, len(seen))
	for id := range seen {
		out = append(out, strconv.FormatInt(id, 10))
	}
	return out
}

func readThreadHeadGap(ctx context.Context, db *sql.DB, threadID string) (threadKey int64, isGap bool, updatedAt int64, maxMsgTS int64, ok bool) {
	if db == nil || strings.TrimSpace(threadID) == "" {
		return 0, false, 0, 0, false
	}
	parsed, err := strconv.ParseInt(threadID, 10, 64)
	if err != nil || parsed <= 0 {
		return 0, false, 0, 0, false
	}
	var isE2EE bool
	if err := db.QueryRowContext(ctx, `SELECT is_e2ee, updated_at FROM threads WHERE id=?`, threadID).Scan(&isE2EE, &updatedAt); err != nil {
		return 0, false, 0, 0, false
	}
	if isE2EE {
		return 0, false, 0, 0, false
	}
	maxQuery := `SELECT COALESCE(MAX(timestamp), 0) FROM messages WHERE thread_id=?`
	if hasUnsentColumn(ctx, db) {
		maxQuery += ` AND unsent=0`
	}
	if err := db.QueryRowContext(ctx, maxQuery, threadID).Scan(&maxMsgTS); err != nil {
		return 0, false, 0, 0, false
	}
	return parsed, updatedAt > maxMsgTS, updatedAt, maxMsgTS, true
}

func hasUnsentColumn(ctx context.Context, db *sql.DB) bool {
	rows, err := db.QueryContext(ctx, `PRAGMA table_info(messages)`)
	if err != nil {
		return false
	}
	defer rows.Close()
	for rows.Next() {
		var cid, notNull, pk int
		var name, colType string
		var dflt any
		if err := rows.Scan(&cid, &name, &colType, &notNull, &dflt, &pk); err == nil && name == "unsent" {
			return true
		}
	}
	return false
}

func scheduleHeadGapRecoveryForThreads(state *messengerRuntime, threadIDs []string) {
	for _, threadID := range threadIDs {
		scheduleHeadGapRecovery(state, threadID, false)
	}
}

func scheduleActiveThreadSequenceBumpSync(state *messengerRuntime) {
	if state == nil || state.db == nil {
		return
	}
	h := &state.headGap
	h.mu.Lock()
	activeID := h.activeThreadID
	activeAt := h.activeThreadAt
	debounce := h.sequenceBumpDebounceOverride
	if debounce <= 0 {
		debounce = sequenceBumpDebounce
	}
	cooldown := h.sequenceBumpCooldownOverride
	if cooldown <= 0 {
		cooldown = sequenceBumpMinInterval
	}
	if activeID == "" || time.Since(activeAt) > activeThreadTTL {
		h.mu.Unlock()
		return
	}
	if h.sequenceBumpTimer != nil {
		// Timer already armed; let the coalesced trigger run promptly instead of
		// starving updates during continuous group chatter.
		h.mu.Unlock()
		return
	}
	delay := debounce
	if !h.lastSequenceBumpFetch.IsZero() {
		if wait := cooldown - time.Since(h.lastSequenceBumpFetch); wait > delay {
			delay = wait
		}
	}
	generation := h.sequenceBumpGeneration
	h.sequenceBumpTimer = time.AfterFunc(delay, func() {
		h.mu.Lock()
		if h.sequenceBumpGeneration != generation {
			h.mu.Unlock()
			return
		}
		h.sequenceBumpTimer = nil
		target := h.activeThreadID
		targetAt := h.activeThreadAt
		if target == "" || time.Since(targetAt) > activeThreadTTL {
			h.mu.Unlock()
			return
		}
		h.lastSequenceBumpFetch = time.Now()
		h.mu.Unlock()
		scheduleHeadGapRecovery(state, target, true)
	})
	h.mu.Unlock()
}

func scheduleHeadGapRecovery(state *messengerRuntime, threadID string, forceRefresh bool) {
	if state == nil || state.db == nil || threadID == "" {
		return
	}
	h := &state.headGap
	state.mu.RLock()
	client, status, userID := state.client, state.status, state.userID
	state.mu.RUnlock()

	h.mu.Lock()
	hasOverride := h.fetchOverride != nil
	cooldown := h.cooldownOverride
	if cooldown <= 0 {
		cooldown = headGapCooldown
	}
	if forceRefresh {
		if h.sequenceBumpCooldownOverride > 0 {
			cooldown = h.sequenceBumpCooldownOverride
		} else {
			cooldown = sequenceBumpMinInterval
		}
	}
	h.mu.Unlock()

	if !hasOverride && (client == nil || status != "connected" || userID <= 0) {
		return
	}

	readCtx, readCancel := context.WithTimeout(context.Background(), 5*time.Second)
	threadKey, isGap, updatedAt, prevMaxTS, ok := readThreadHeadGap(readCtx, state.db, threadID)
	readCancel()
	if !ok || (!forceRefresh && !isGap) {
		return
	}

	now := time.Now()
	h.mu.Lock()
	h.ensureLocked()
	if _, busy := h.inFlight[threadID]; busy {
		h.mu.Unlock()
		return
	}
	if last, seen := h.lastAttempt[threadID]; seen {
		if now.Sub(last) < cooldown {
			h.mu.Unlock()
			return
		}
		if !forceRefresh && h.lastAttemptUpdatedAt[threadID] == updatedAt && !h.lastAttemptGrew[threadID] && now.Sub(last) < headGapUnchangedBackoff {
			h.mu.Unlock()
			return
		}
	}
	h.pruneLocked(now)
	h.inFlight[threadID] = struct{}{}
	h.lastAttempt[threadID] = now
	h.lastAttemptUpdatedAt[threadID] = updatedAt
	h.lastAttemptGrew[threadID] = false
	sem := h.sem
	fetchOverride := h.fetchOverride
	h.mu.Unlock()

	go func() {
		grew := false
		defer func() {
			h.mu.Lock()
			delete(h.inFlight, threadID)
			if grew && h.lastAttemptUpdatedAt[threadID] == updatedAt {
				h.lastAttemptGrew[threadID] = true
			}
			h.mu.Unlock()
		}()

		select {
		case sem <- struct{}{}:
			defer func() { <-sem }()
		default:
			// Concurrency cap reached; let the next event or view retry instead of
			// piling up queued goroutines.
			return
		}

		ctx, cancel := context.WithTimeout(context.Background(), headGapFetchTimeout)
		defer cancel()
		if userID > 0 {
			ctx = context.WithValue(ctx, accountIDContextKey{}, strconv.FormatInt(userID, 10))
		}

		var resp *table.LSTable
		var err error
		if fetchOverride != nil {
			resp, err = fetchOverride(ctx, threadID)
		} else {
			resp, err = client.ExecuteTasks(ctx, buildLightspeedHistoryTask(client, threadKey, 0, ""))
		}
		if err != nil {
			state.recordHeadGapRecovery(err)
			return
		}
		if resp != nil {
			state.clientEventMu.Lock()
			current := true
			if fetchOverride == nil {
				state.mu.RLock()
				current = state.client == client && state.userID == userID
				state.mu.RUnlock()
			}
			if current {
				beforeSnap := readThreadContentSnapshot(ctx, state.db, threadID)
				persistErr := persistTableWithOptions(
					ctx,
					state.db,
					resp,
					state.backfill.snapshotRemap(),
					persistTableOptions{
						preserveExistingTheme: true,
						suppressSyncEvents:    true,
					},
				)
				if persistErr != nil {
					state.clientEventMu.Unlock()
					state.recordHeadGapRecovery(persistErr)
					return
				}
				afterSnap := readThreadContentSnapshot(ctx, state.db, threadID)
				if afterSnap != beforeSnap {
					if _, evErr := state.db.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID); evErr == nil {
						_, _ = state.db.ExecContext(ctx, `DELETE FROM sync_events WHERE sequence <= COALESCE((SELECT MAX(sequence) - 10000 FROM sync_events), 0)`)
						if state.events != nil {
							state.events.Notify()
						}
					}
				}
				if client != nil {
					client.PostHandlePublishResponse(resp)
				}
				state.recordLightspeedTableStats(resp, isSequenceOnlyMailboxBump(resp))
			}
			state.clientEventMu.Unlock()
			if !current {
				return
			}
		}

		state.recordHeadGapRecovery(nil)
		_, _, _, newMaxTS, checkOK := readThreadHeadGap(ctx, state.db, threadID)
		if checkOK && newMaxTS > prevMaxTS {
			grew = true
		}
	}()
}

type threadContentSnapshot struct {
	msgCount      int64
	maxTimestamp  int64
	maxID         string
	editedCount   int64
	reactionCount int64
	snippet       string
	title         string
}

func readThreadContentSnapshot(ctx context.Context, db *sql.DB, threadID string) threadContentSnapshot {
	var snap threadContentSnapshot
	if db == nil || threadID == "" {
		return snap
	}
	_ = db.QueryRowContext(ctx, `SELECT COALESCE(title, ''), COALESCE(snippet, '') FROM threads WHERE id=?`, threadID).Scan(&snap.title, &snap.snippet)
	unsentFilter := ""
	if hasUnsentColumn(ctx, db) {
		unsentFilter = " AND unsent=0"
	}
	_ = db.QueryRowContext(ctx, `SELECT COUNT(*), COALESCE(MAX(timestamp), 0), COALESCE(MAX(id), '') FROM messages WHERE thread_id=?`+unsentFilter, threadID).Scan(&snap.msgCount, &snap.maxTimestamp, &snap.maxID)
	_ = db.QueryRowContext(ctx, `SELECT COALESCE(SUM(is_edited), 0) FROM messages WHERE thread_id=?`+unsentFilter, threadID).Scan(&snap.editedCount)
	_ = db.QueryRowContext(ctx, `SELECT COUNT(*) FROM reactions r JOIN messages m ON m.id=r.message_id WHERE m.thread_id=?`+unsentFilter, threadID).Scan(&snap.reactionCount)
	return snap
}

// Helper for tests to wait until a scheduled head-gap fetch completes.
func isHeadGapInFlight(state *messengerRuntime, threadID string) bool {
	if state == nil {
		return false
	}
	state.headGap.mu.Lock()
	defer state.headGap.mu.Unlock()
	_, ok := state.headGap.inFlight[threadID]
	return ok
}

// Keep unused imports guard irrelevant; messagix used for future client helpers.
var _ = (*messagix.Client)(nil)
