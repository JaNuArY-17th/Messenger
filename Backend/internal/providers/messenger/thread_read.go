package messenger

import (
	"context"
	"database/sql"
	"errors"
	"net/http"
	"strconv"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

// readTaskExecutor is the subset of *messagix.Client the mark-as-read route
// uses. messengerRuntime.readTaskExecutor overrides it in tests; nil means use
// state.client, mirroring the typing-send route's override pattern.
type readTaskExecutor interface {
	ExecuteTasks(ctx context.Context, tasks ...socket.Task) (*table.LSTable, error)
}

// registerThreadReadRoute marks a thread read upstream with the newest locally
// cached message timestamp as watermark (pinned messagix socket.ThreadMarkReadTask,
// used by the bridge's read-receipt path), then mirrors the state locally.
//
// Reliability rules:
//   - watermark <= 0 (no locally cached messages yet): never send a zero
//     watermark upstream — it carries no information and could regress the
//     server read state; respond "noop" instead and let the next mark-read
//     (after history loads) carry a real watermark.
//   - remote success + missing local thread row: tolerated. The remote receipt
//     is the source of truth and the next inbox sync reconciles local state;
//     failing the request here would misreport a delivered receipt.
func registerThreadReadRoute(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("POST /v1/threads/{threadID}/read", func(w http.ResponseWriter, r *http.Request) {
		state.mu.RLock()
		client, status, executor := state.client, state.status, state.readTaskExecutor
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		if executor == nil {
			executor = client
		}
		threadID, err := strconv.ParseInt(r.PathValue("threadID"), 10, 64)
		if err != nil || threadID <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		var watermark int64
		if err := state.db.QueryRowContext(r.Context(), `SELECT COALESCE(MAX(timestamp), 0) FROM messages WHERE thread_id=?`, r.PathValue("threadID")).Scan(&watermark); err != nil {
			http.Error(w, "database unavailable", http.StatusInternalServerError)
			return
		}
		if watermark <= 0 {
			writeJSON(w, map[string]string{"state": "noop"})
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		upstreamKey := resolveLightspeedThreadKey(ctx, state.db, r.PathValue("threadID"), threadID)
		response, err := executor.ExecuteTasks(ctx, &socket.ThreadMarkReadTask{ThreadId: upstreamKey, LastReadWatermarkTs: watermark, SyncGroup: 1})
		if err != nil {
			http.Error(w, "Messenger read receipt failed", http.StatusBadGateway)
			return
		}
		if err := persistTable(ctx, state.db, response, state.events); err != nil {
			http.Error(w, "read receipt sent but local state update failed", http.StatusInternalServerError)
			return
		}
		if err := persistLocalReadState(ctx, state.db, state.events, r.PathValue("threadID"), watermark); err != nil && !errors.Is(err, sql.ErrNoRows) {
			http.Error(w, "read receipt was sent but local read state could not be saved", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]string{"state": "read"})
	})
}
