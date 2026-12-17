package main

import (
	"context"
	"encoding/json"
	"net/http"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

// threadMgmtTaskExecutor is the subset of *messagix.Client the thread
// management routes use. Overridden in tests via backendState.threadMgmtTaskExecutor.
type threadMgmtTaskExecutor interface {
	ExecuteTasks(ctx context.Context, tasks ...socket.Task) (*table.LSTable, error)
}

// registerThreadManagementRoutes exposes thread-level operations:
//   - DELETE /v1/threads/{threadID} — archive/remove thread (DeleteThreadTask)
//   - PUT /v1/threads/{threadID}/name — rename thread (RenameThreadTask)
//   - POST /v1/threads/{threadID}/accept-request — accept message request
func registerThreadManagementRoutes(mux *http.ServeMux, state *backendState) {
	// DELETE /v1/threads/{threadID} — archive or remove a thread.
	// removeType: 1 = archive (hide from inbox), 2 = delete permanently.
	mux.HandleFunc("DELETE /v1/threads/{threadID}", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			RemoveType int `json:"removeType"` // 1=archive, 2=delete
		}
		r.Body = http.MaxBytesReader(w, r.Body, 1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil {
			command.RemoveType = 1
		}
		if command.RemoveType != 1 && command.RemoveType != 2 {
			command.RemoveType = 1
		}
		threadKey, err := strconv.ParseInt(r.PathValue("threadID"), 10, 64)
		if err != nil || threadKey <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status, executor := state.client, state.status, state.threadMgmtTaskExecutor
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		if executor == nil {
			executor = client
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		response, err := executor.ExecuteTasks(ctx, &socket.DeleteThreadTask{
			ThreadKey:  threadKey,
			RemoveType: int64(command.RemoveType),
			SyncGroup:  1,
		})
		if err != nil {
			http.Error(w, "thread removal failed", http.StatusBadGateway)
			return
		}
		if response != nil {
			if err := persistTable(ctx, state.db, response, state.events); err != nil {
				// Non-fatal.
			}
		}
		// Remove locally.
		_, _ = state.db.ExecContext(ctx, `DELETE FROM threads WHERE id=?`, r.PathValue("threadID"))
		if state.events != nil {
			state.events.notify()
		}
		writeJSON(w, map[string]any{"state": "removed", "removeType": command.RemoveType})
	})

	// PUT /v1/threads/{threadID}/name — rename a thread.
	mux.HandleFunc("PUT /v1/threads/{threadID}/name", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			Name string `json:"name"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 4*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil {
			http.Error(w, "invalid request", http.StatusBadRequest)
			return
		}
		newName := strings.TrimSpace(command.Name)
		if newName == "" || len([]rune(newName)) > 100 {
			http.Error(w, "thread name must be 1-100 characters", http.StatusBadRequest)
			return
		}
		threadKey, err := strconv.ParseInt(r.PathValue("threadID"), 10, 64)
		if err != nil || threadKey <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status, executor := state.client, state.status, state.threadMgmtTaskExecutor
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		if executor == nil {
			executor = client
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		response, err := executor.ExecuteTasks(ctx, &socket.RenameThreadTask{
			ThreadKey:  threadKey,
			ThreadName: newName,
			SyncGroup:  1,
		})
		if err != nil {
			http.Error(w, "thread rename failed", http.StatusBadGateway)
			return
		}
		if response != nil {
			if err := persistTable(ctx, state.db, response, state.events); err != nil {
				// Non-fatal.
			}
		}
		// Update local thread title.
		_, _ = state.db.ExecContext(ctx, `UPDATE threads SET title=? WHERE id=?`, newName, r.PathValue("threadID"))
		if state.events != nil {
			state.events.notify()
		}
		writeJSON(w, map[string]string{"state": "renamed", "name": newName})
	})

	// POST /v1/threads/{threadID}/accept-request — accept a message request.
	mux.HandleFunc("POST /v1/threads/{threadID}/accept-request", func(w http.ResponseWriter, r *http.Request) {
		threadKey, err := strconv.ParseInt(r.PathValue("threadID"), 10, 64)
		if err != nil || threadKey <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status, executor := state.client, state.status, state.threadMgmtTaskExecutor
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		if executor == nil {
			executor = client
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		response, err := executor.ExecuteTasks(ctx, &socket.AcceptMessageRequestTask{
			ThreadKey: threadKey,
			SyncGroup: 1,
		})
		if err != nil {
			http.Error(w, "accept message request failed", http.StatusBadGateway)
			return
		}
		if response != nil {
			if err := persistTable(ctx, state.db, response, state.events); err != nil {
				// Non-fatal.
			}
		}
		writeJSON(w, map[string]string{"state": "accepted"})
	})
}
