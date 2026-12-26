package messenger

import (
	"log"
	msgstore "messenger-native/backend/internal/providers/messenger/storage/messages"
	"net/http"
	"slices"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

func (s *messengerRuntime) recordDiagnosticError(stage string, err error) {
	if err == nil {
		return
	}
	log.Printf("%s: %v", stage, err)
	if s == nil {
		return
	}
	entry := time.Now().Format(time.RFC3339) + " | " + stage + " | " + err.Error()
	s.diagMu.Lock()
	s.recentErrors = append(s.recentErrors, entry)
	if len(s.recentErrors) > 20 {
		s.recentErrors = s.recentErrors[len(s.recentErrors)-20:]
	}
	s.diagMu.Unlock()
}

func (s *messengerRuntime) recordLightspeedTableStats(tbl *table.LSTable, sequenceOnly bool) {
	if s == nil || tbl == nil {
		return
	}
	s.diagMu.Lock()
	s.lastLightspeedTableAt = time.Now()
	if sequenceOnly {
		s.sequenceOnlyBumpCount++
	}
	if len(tbl.LSHandleSyncFailure) > 0 {
		s.syncFailureCount += int64(len(tbl.LSHandleSyncFailure))
	}
	for _, dis := range tbl.LSDisableSyncForSyncGroup {
		if dis != nil && !slices.Contains(s.disabledSyncGroups, dis.SyncGroup) {
			s.disabledSyncGroups = append(s.disabledSyncGroups, dis.SyncGroup)
		}
	}
	s.diagMu.Unlock()
}

func (s *messengerRuntime) recordHeadGapRecovery(err error) {
	if s == nil {
		return
	}
	s.diagMu.Lock()
	if err != nil {
		s.headGapLastError = syncFailureKind(err)
	} else {
		s.headGapRecoveryCount++
		s.headGapLastError = ""
	}
	s.diagMu.Unlock()
}

func registerDiagnosticsRoute(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/diagnostics", func(w http.ResponseWriter, r *http.Request) {
		ctx := r.Context()
		var totalThreads, e2eeThreads, emptyTitleThreads, emptySnippetThreads, zeroMessageE2EEThreads int
		var contactsCount, hybridMappingsCount, cutoversCount int
		_ = state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM threads`).Scan(&totalThreads)
		_ = state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM threads WHERE is_e2ee=1`).Scan(&e2eeThreads)
		_ = state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM threads WHERE title=''`).Scan(&emptyTitleThreads)
		_ = state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM threads WHERE snippet=''`).Scan(&emptySnippetThreads)
		_ = state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM threads t WHERE t.is_e2ee=1 AND NOT EXISTS (SELECT 1 FROM messages m WHERE m.thread_id=t.id)`).Scan(&zeroMessageE2EEThreads)
		_ = state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM contacts`).Scan(&contactsCount)
		if hasHybrid, _ := msgstore.TableExistsInDB(ctx, state.db, "hybrid_thread_mappings"); hasHybrid {
			_ = state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM hybrid_thread_mappings`).Scan(&hybridMappingsCount)
		}
		if hasCutovers, _ := msgstore.TableExistsInDB(ctx, state.db, "thread_cutovers"); hasCutovers {
			_ = state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM thread_cutovers`).Scan(&cutoversCount)
		}
		state.mu.RLock()
		userID := state.userID
		status := state.status
		waConnected := state.waClient != nil && state.waClient.IsConnected()
		platform := ""
		hasNativeSession := false
		if state.client != nil {
			platform = state.client.GetPlatform().String()
			if state.client.MessengerLite != nil {
				if ns := state.client.MessengerLite.GetNativeSession(); ns != nil && ns.AccessToken != "" {
					hasNativeSession = true
				}
			}
		}
		state.mu.RUnlock()

		historyEnrolled := false
		backfillState := "unknown"
		if userID > 0 {
			if dev, err := readHistoryDevice(ctx, state.db, userID); err == nil && dev != nil && dev.ID != "" {
				historyEnrolled = true
			}
			backfillState, _ = encryptedBackfillState(ctx, state.db, userID)
		}
		state.diagMu.Lock()
		recentErrs := append([]string(nil), state.recentErrors...)
		lastTableAt := ""
		if !state.lastLightspeedTableAt.IsZero() {
			lastTableAt = state.lastLightspeedTableAt.Format(time.RFC3339)
		}
		seqBumpCount := state.sequenceOnlyBumpCount
		syncFailureCount := state.syncFailureCount
		disabledGroups := append([]int64(nil), state.disabledSyncGroups...)
		headGapCount := state.headGapRecoveryCount
		headGapLastErr := state.headGapLastError
		state.diagMu.Unlock()
		if recentErrs == nil {
			recentErrs = []string{}
		}
		if disabledGroups == nil {
			disabledGroups = []int64{}
		}

		writeJSON(w, map[string]any{
			"connectionStatus":        status,
			"platform":                platform,
			"hasNativeSession":        hasNativeSession,
			"nativeMailboxConfigured": nativeMailboxEnabled,
			"lastLightspeedTableAt":   lastTableAt,
			"sequenceOnlyBumpCount":   seqBumpCount,
			"syncFailureCount":        syncFailureCount,
			"disabledSyncGroups":      disabledGroups,
			"headGapRecoveryCount":    headGapCount,
			"headGapLastError":        headGapLastErr,
			"totalThreads":            totalThreads,
			"e2eeThreads":             e2eeThreads,
			"emptyTitleThreads":       emptyTitleThreads,
			"emptySnippetThreads":     emptySnippetThreads,
			"zeroMessageE2EEThreads":  zeroMessageE2EEThreads,
			"contactsCount":           contactsCount,
			"hybridMappingsCount":     hybridMappingsCount,
			"cutoversCount":           cutoversCount,
			"waConnected":             waConnected,
			"historyDeviceEnrolled":   historyEnrolled,
			"e2eeBackfillState":       backfillState,
			"threadBackfill":          readThreadBackfillSnapshot(ctx, state),
			"recentErrors":            recentErrs,
		})
	})
}
