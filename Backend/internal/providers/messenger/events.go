package messenger

import (
	"messenger-native/backend/internal/domain"
	"net/http"
	"strconv"
	"time"
)

func registerEventRoute(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/events/cursor", func(w http.ResponseWriter, r *http.Request) {
		var cursor int64
		if err := state.db.QueryRowContext(r.Context(), `SELECT COALESCE(MAX(sequence), 0) FROM sync_events`).Scan(&cursor); err != nil {
			http.Error(w, "event cursor unavailable", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]int64{"cursor": cursor})
	})
	mux.HandleFunc("GET /v1/events", func(w http.ResponseWriter, r *http.Request) {
		after, err := strconv.ParseInt(r.URL.Query().Get("after"), 10, 64)
		if err != nil || after < 0 {
			http.Error(w, "invalid event cursor", http.StatusBadRequest)
			return
		}
		waitSeconds := 0
		if rawWait := r.URL.Query().Get("wait"); rawWait != "" {
			waitSeconds, err = strconv.Atoi(rawWait)
			if err != nil || waitSeconds < 0 || waitSeconds > 20 {
				http.Error(w, "wait must be between 0 and 20 seconds", http.StatusBadRequest)
				return
			}
		}
		limit := 250
		if rawLimit := r.URL.Query().Get("limit"); rawLimit != "" {
			limit, err = strconv.Atoi(rawLimit)
			if err != nil || limit < 1 || limit > 1000 {
				http.Error(w, "invalid event limit", http.StatusBadRequest)
				return
			}
		}
		var waitTimer *time.Timer
		var waitC <-chan time.Time
		if waitSeconds > 0 {
			waitTimer = time.NewTimer(time.Duration(waitSeconds) * time.Second)
			waitC = waitTimer.C
			defer waitTimer.Stop()
		}
		initialStatus := ""
		for {
			changed := state.events.Snapshot()
			var minSequence, maxSequence int64
			if err := state.db.QueryRowContext(r.Context(), `SELECT COALESCE(MIN(sequence), 0), COALESCE(MAX(sequence), 0) FROM sync_events`).Scan(&minSequence, &maxSequence); err != nil {
				http.Error(w, "event cursor unavailable", http.StatusInternalServerError)
				return
			}
			state.mu.RLock()
			connectionStatus := state.status
			state.mu.RUnlock()
			if connectionStatus == "" {
				connectionStatus = "disconnected"
			}
			if initialStatus == "" {
				initialStatus = connectionStatus
			}
			response := domain.SyncEventResponse{Cursor: after, ConnectionStatus: connectionStatus, Events: []domain.SyncEvent{}}
			if after > maxSequence || (after > 0 && minSequence > 0 && after < minSequence-1) {
				response.ResetRequired = true
				response.Cursor = maxSequence
				writeJSON(w, response)
				return
			}
			rows, err := state.db.QueryContext(r.Context(), `SELECT sequence, thread_id FROM sync_events WHERE sequence > ? ORDER BY sequence LIMIT ?`, after, limit)
			if err != nil {
				http.Error(w, "event stream unavailable", http.StatusInternalServerError)
				return
			}
			for rows.Next() {
				var event domain.SyncEvent
				if err := rows.Scan(&event.Sequence, &event.ThreadID); err != nil {
					rows.Close()
					http.Error(w, "event stream unavailable", http.StatusInternalServerError)
					return
				}
				response.Events = append(response.Events, event)
				response.Cursor = event.Sequence
			}
			queryErr := rows.Err()
			closeErr := rows.Close()
			if queryErr != nil || closeErr != nil {
				http.Error(w, "event stream unavailable", http.StatusInternalServerError)
				return
			}
			if len(response.Events) > 0 || waitTimer == nil || connectionStatus != initialStatus {
				writeJSON(w, response)
				return
			}
			select {
			case <-changed:
				continue
			case <-waitC:
				writeJSON(w, response)
				return
			case <-r.Context().Done():
				return
			}
		}
	})
}
