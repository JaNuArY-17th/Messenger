package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix"
)

const (
	defaultThreadBackfillBatchCount = -1 // -1 = unlimited, 0 = disabled, N > 0 = max pages
	defaultThreadBackfillDelayMS    = 2000
	minThreadBackfillDelayMS        = 500
	maxThreadBackfillDelayMS        = 30000

	threadBackfillConfigKey = "thread_backfill_config"
)

type threadBackfillConfig struct {
	BatchCount   int `json:"batchCount"`
	BatchDelayMS int `json:"batchDelayMs"`
}

type threadBackfillStateSnapshot struct {
	BatchCount         int    `json:"batchCount"`
	BatchDelayMS       int    `json:"batchDelayMs"`
	Status             string `json:"status"` // "idle" | "running" | "complete" | "disabled"
	RegularCompleted   bool   `json:"regularCompleted"`
	E2EECompleted      bool   `json:"e2eeCompleted"`
	RegularPagesLoaded int    `json:"regularPagesLoaded"`
	E2EEPagesLoaded    int    `json:"e2eePagesLoaded"`
}

func defaultThreadBackfillSettings() threadBackfillConfig {
	return threadBackfillConfig{
		BatchCount:   defaultThreadBackfillBatchCount,
		BatchDelayMS: defaultThreadBackfillDelayMS,
	}
}

func normalizeThreadBackfillConfig(cfg threadBackfillConfig) threadBackfillConfig {
	if cfg.BatchCount < -1 {
		cfg.BatchCount = -1
	}
	if cfg.BatchDelayMS <= 0 {
		cfg.BatchDelayMS = defaultThreadBackfillDelayMS
	}
	if cfg.BatchDelayMS < minThreadBackfillDelayMS {
		cfg.BatchDelayMS = minThreadBackfillDelayMS
	} else if cfg.BatchDelayMS > maxThreadBackfillDelayMS {
		cfg.BatchDelayMS = maxThreadBackfillDelayMS
	}
	return cfg
}

func readThreadBackfillConfig(ctx context.Context, db *sql.DB) threadBackfillConfig {
	cfg := defaultThreadBackfillSettings()
	if db == nil {
		return cfg
	}
	var raw string
	if err := db.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key=?`, threadBackfillConfigKey).Scan(&raw); err != nil || raw == "" {
		return cfg
	}
	if err := json.Unmarshal([]byte(raw), &cfg); err != nil {
		return defaultThreadBackfillSettings()
	}
	return normalizeThreadBackfillConfig(cfg)
}

func saveThreadBackfillConfig(ctx context.Context, db *sql.DB, cfg threadBackfillConfig) error {
	cfg = normalizeThreadBackfillConfig(cfg)
	encoded, err := json.Marshal(cfg)
	if err != nil {
		return err
	}
	_, err = db.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value`, threadBackfillConfigKey, string(encoded))
	return err
}

func regularThreadBackfillKey(userID int64) string {
	return "thread_backfill_completed:" + strconv.FormatInt(userID, 10)
}

func e2eeThreadBackfillKey(userID int64) string {
	return "e2ee_thread_backfill_completed:" + strconv.FormatInt(userID, 10)
}

func readThreadBackfillCompletion(ctx context.Context, db *sql.DB, userID int64) (regularDone, e2eeDone bool) {
	if db == nil || userID <= 0 {
		return false, false
	}
	var regVal, e2eeVal string
	_ = db.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key=?`, regularThreadBackfillKey(userID)).Scan(&regVal)
	_ = db.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key=?`, e2eeThreadBackfillKey(userID)).Scan(&e2eeVal)
	return regVal == "1" || regVal == "true", e2eeVal == "1" || e2eeVal == "true"
}

func markThreadBackfillCompleted(ctx context.Context, db *sql.DB, key string) {
	if db == nil || key == "" {
		return
	}
	_, _ = db.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES (?, '1') ON CONFLICT(key) DO UPDATE SET value='1'`, key)
}

func resetThreadBackfillState(ctx context.Context, db *sql.DB, userID int64) {
	if db == nil || userID <= 0 {
		return
	}
	_, _ = db.ExecContext(ctx, `DELETE FROM backend_meta WHERE key IN (?, ?)`, regularThreadBackfillKey(userID), e2eeThreadBackfillKey(userID))
}

func cancelThreadBackfill(state *messengerRuntime) {
	if state == nil {
		return
	}
	state.threadListBackfillMu.Lock()
	cancel := state.threadBackfillCancel
	state.threadBackfillCancel = nil
	state.threadBackfillGeneration++
	state.threadBackfillRunning = false
	state.threadListBackfillMu.Unlock()
	if cancel != nil {
		cancel()
	}
}

func startThreadBackfill(state *messengerRuntime, client *messagix.Client, userID int64) {
	if state == nil || state.db == nil || client == nil || userID <= 0 {
		return
	}
	cfg := readThreadBackfillConfig(context.Background(), state.db)

	state.clientEventMu.Lock()
	state.mu.RLock()
	current := state.client == client && state.userID == userID
	state.mu.RUnlock()
	if !current {
		state.clientEventMu.Unlock()
		return
	}
	state.threadListBackfillMu.Lock()
	state.threadBackfillGeneration++
	generation := state.threadBackfillGeneration
	if state.threadBackfillCancel != nil {
		state.threadBackfillCancel()
		state.threadBackfillCancel = nil
	}
	if cfg.BatchCount == 0 {
		state.threadBackfillRunning = false
		state.threadListBackfillMu.Unlock()
		state.clientEventMu.Unlock()
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	state.threadBackfillCancel = cancel
	state.threadBackfillRunning = true
	state.threadBackfillRegularPages = 0
	state.threadBackfillE2EEPages = 0
	state.threadListBackfillMu.Unlock()
	state.clientEventMu.Unlock()

	defer func() {
		cancel()
		state.threadListBackfillMu.Lock()
		if state.threadBackfillGeneration == generation {
			state.threadBackfillRunning = false
			state.threadBackfillCancel = nil
		}
		state.threadListBackfillMu.Unlock()
	}()

	regularDone, e2eeDone := readThreadBackfillCompletion(ctx, state.db, userID)
	batchDelay := time.Duration(cfg.BatchDelayMS) * time.Millisecond

	if !regularDone {
		if err := runRegularThreadBackfill(ctx, state, client, userID, cfg.BatchCount, batchDelay); err != nil && !errors.Is(err, context.Canceled) {
			state.recordDiagnosticError("thread_backfill_regular", err)
		}
	}

	if ctx.Err() != nil {
		return
	}

	if !e2eeDone {
		if err := runE2EEThreadBackfill(ctx, state, client, userID, cfg.BatchCount, batchDelay); err != nil && !errors.Is(err, context.Canceled) {
			state.recordDiagnosticError("thread_backfill_e2ee", err)
		}
	}

	go hydrateMissingContactsAsync(state)
	go runEncryptedHistoryPreviewBackfill(state, client, userID)
}

func runRegularThreadBackfill(ctx context.Context, state *messengerRuntime, client *messagix.Client, userID int64, batchLimit int, batchDelay time.Duration) error {
	var prevMinThreadKey int64
	batchCount := 0
	for {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if batchLimit > 0 && batchCount >= batchLimit {
			markThreadBackfillCompleted(ctx, state.db, regularThreadBackfillKey(userID))
			return nil
		}
		keyStore, tbl, err := client.FetchMoreThreads(ctx, 1)
		if err != nil {
			return err
		}
		if tbl == nil {
			markThreadBackfillCompleted(ctx, state.db, regularThreadBackfillKey(userID))
			return nil
		}
		batchCount++
		state.threadListBackfillMu.Lock()
		state.threadBackfillRegularPages = batchCount
		state.threadListBackfillMu.Unlock()

		if err := persistTable(ctx, state.db, tbl, state.events); err != nil {
			return err
		}
		if keyStore == nil || !keyStore.HasMoreBefore || keyStore.MinThreadKey == prevMinThreadKey {
			markThreadBackfillCompleted(ctx, state.db, regularThreadBackfillKey(userID))
			return nil
		}
		prevMinThreadKey = keyStore.MinThreadKey
		if batchLimit > 0 && batchCount >= batchLimit {
			markThreadBackfillCompleted(ctx, state.db, regularThreadBackfillKey(userID))
			return nil
		}
		select {
		case <-time.After(batchDelay):
		case <-ctx.Done():
			return ctx.Err()
		}
	}
}

func runE2EEThreadBackfill(ctx context.Context, state *messengerRuntime, client *messagix.Client, userID int64, batchLimit int, batchDelay time.Duration) error {
	const syncGroup = 95
	waitCtx, waitCancel := context.WithTimeout(ctx, 8*time.Second)
	err := client.WaitForInitialThreadRange(waitCtx, syncGroup)
	waitCancel()
	if err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if client.GetSyncGroupKeyStore(syncGroup) == nil {
			return nil
		}
	}
	batchCount := 0
	for {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		keyStore := client.GetSyncGroupKeyStore(syncGroup)
		if keyStore == nil || !keyStore.HasMoreBefore {
			markThreadBackfillCompleted(ctx, state.db, e2eeThreadBackfillKey(userID))
			return nil
		}
		if batchLimit > 0 && batchCount >= batchLimit {
			markThreadBackfillCompleted(ctx, state.db, e2eeThreadBackfillKey(userID))
			return nil
		}
		prevMinThreadKey := keyStore.MinThreadKey
		gen := client.ThreadRangeGeneration(syncGroup)
		_, tbl, err := client.FetchMoreThreads(ctx, syncGroup)
		if err != nil {
			return err
		}
		if tbl != nil {
			if err := persistTable(ctx, state.db, tbl, state.events); err != nil {
				return err
			}
		}
		rangeWaitCtx, rangeWaitCancel := context.WithTimeout(ctx, 8*time.Second)
		waitErr := client.WaitForThreadRange(rangeWaitCtx, syncGroup, gen)
		rangeWaitCancel()
		updatedKS := client.GetSyncGroupKeyStore(syncGroup)
		if waitErr != nil {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			// Meta may return thread rows in tbl without emitting LSUpsertSyncGroupThreadsRange,
			// or signal no additional older threads by leaving MinThreadKey unchanged.
			if tbl == nil && (updatedKS == nil || !updatedKS.HasMoreBefore || updatedKS.MinThreadKey == prevMinThreadKey) {
				markThreadBackfillCompleted(ctx, state.db, e2eeThreadBackfillKey(userID))
				return nil
			}
		}
		batchCount++
		state.threadListBackfillMu.Lock()
		state.threadBackfillE2EEPages = batchCount
		state.threadListBackfillMu.Unlock()

		// Hydrate names/avatars & fetch latest preview messages for newly discovered E2EE threads right away.
		go hydrateMissingContactsAsync(state)
		go runEncryptedHistoryPreviewBackfill(state, client, userID)
		if updatedKS == nil || !updatedKS.HasMoreBefore || updatedKS.MinThreadKey == prevMinThreadKey {
			markThreadBackfillCompleted(ctx, state.db, e2eeThreadBackfillKey(userID))
			return nil
		}

		updatedStore := client.GetSyncGroupKeyStore(syncGroup)
		if updatedStore == nil || !updatedStore.HasMoreBefore || updatedStore.MinThreadKey == prevMinThreadKey {
			markThreadBackfillCompleted(ctx, state.db, e2eeThreadBackfillKey(userID))
			return nil
		}
		if batchLimit > 0 && batchCount >= batchLimit {
			markThreadBackfillCompleted(ctx, state.db, e2eeThreadBackfillKey(userID))
			return nil
		}
		select {
		case <-time.After(batchDelay):
		case <-ctx.Done():
			return ctx.Err()
		}
	}
}

func fetchMoreThreadsOnDemand(ctx context.Context, state *messengerRuntime, client *messagix.Client, userID int64) (int, bool, error) {
	if state == nil || state.db == nil || client == nil || userID <= 0 {
		return 0, false, errors.New("Messenger is not connected")
	}
	fetchedThreads := 0
	hasMore := false

	if ks, tbl, err := client.FetchMoreThreads(ctx, 1); err == nil && tbl != nil {
		fetchedThreads += len(tbl.LSDeleteThenInsertThread) + len(tbl.LSUpdateOrInsertThread)
		_ = persistTable(ctx, state.db, tbl, state.events)
		if ks != nil && ks.HasMoreBefore {
			hasMore = true
		}
	}
	if ks95 := client.GetSyncGroupKeyStore(95); ks95 != nil && ks95.HasMoreBefore {
		gen := client.ThreadRangeGeneration(95)
		if _, tbl95, err := client.FetchMoreThreads(ctx, 95); err == nil {
			if tbl95 != nil {
				fetchedThreads += len(tbl95.LSDeleteThenInsertThread) + len(tbl95.LSUpdateOrInsertThread)
				_ = persistTable(ctx, state.db, tbl95, state.events)
			}
			waitCtx, waitCancel := context.WithTimeout(ctx, 15*time.Second)
			_ = client.WaitForThreadRange(waitCtx, 95, gen)
			waitCancel()
			if updated95 := client.GetSyncGroupKeyStore(95); updated95 != nil && updated95.HasMoreBefore {
				hasMore = true
			}
		}
	}
	go hydrateMissingContactsAsync(state)
	go runEncryptedHistoryPreviewBackfill(state, client, userID)
	return fetchedThreads, hasMore, nil
}

func readThreadBackfillSnapshot(ctx context.Context, state *messengerRuntime) threadBackfillStateSnapshot {
	cfg := readThreadBackfillConfig(ctx, state.db)
	state.mu.RLock()
	userID := state.userID
	state.mu.RUnlock()

	regDone, e2eeDone := readThreadBackfillCompletion(ctx, state.db, userID)
	state.threadListBackfillMu.Lock()
	running := state.threadBackfillRunning
	regPages := state.threadBackfillRegularPages
	e2eePages := state.threadBackfillE2EEPages
	state.threadListBackfillMu.Unlock()

	status := "idle"
	if cfg.BatchCount == 0 {
		status = "disabled"
	} else if running {
		status = "running"
	} else if regDone && e2eeDone {
		status = "complete"
	}
	return threadBackfillStateSnapshot{
		BatchCount:         cfg.BatchCount,
		BatchDelayMS:       cfg.BatchDelayMS,
		Status:             status,
		RegularCompleted:   regDone,
		E2EECompleted:      e2eeDone,
		RegularPagesLoaded: regPages,
		E2EEPagesLoaded:    e2eePages,
	}
}

func registerThreadBackfillRoutes(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/settings/thread-backfill", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, readThreadBackfillSnapshot(r.Context(), state))
	})
	mux.HandleFunc("PUT /v1/settings/thread-backfill", func(w http.ResponseWriter, r *http.Request) {
		var req threadBackfillConfig
		r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, "invalid thread backfill settings", http.StatusBadRequest)
			return
		}
		cfg := normalizeThreadBackfillConfig(req)
		if err := saveThreadBackfillConfig(r.Context(), state.db, cfg); err != nil {
			http.Error(w, "failed to save thread backfill settings", http.StatusInternalServerError)
			return
		}
		state.mu.RLock()
		client, status, userID := state.client, state.status, state.userID
		state.mu.RUnlock()
		if cfg.BatchCount == 0 {
			cancelThreadBackfill(state)
		} else if client != nil && status == "connected" && userID > 0 {
			go startThreadBackfill(state, client, userID)
		}
		writeJSON(w, readThreadBackfillSnapshot(r.Context(), state))
	})
	mux.HandleFunc("POST /v1/threads/fetch-more", func(w http.ResponseWriter, r *http.Request) {
		state.mu.RLock()
		client, status, userID := state.client, state.status, state.userID
		state.mu.RUnlock()
		if client == nil || status != "connected" || userID <= 0 {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		fetched, hasMore, err := fetchMoreThreadsOnDemand(ctx, state, client, userID)
		if err != nil {
			http.Error(w, "failed to fetch older conversations", http.StatusBadGateway)
			return
		}
		writeJSON(w, map[string]any{
			"state":          "loaded",
			"threadsFetched": fetched,
			"hasMore":        hasMore,
		})
	})
}
