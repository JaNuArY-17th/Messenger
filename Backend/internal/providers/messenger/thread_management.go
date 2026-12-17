package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

// threadMgmtTaskExecutor is the subset of *messagix.Client the thread
// management routes use. Overridden in tests via messengerRuntime.threadMgmtTaskExecutor.
type threadMgmtTaskExecutor interface {
	ExecuteTasks(ctx context.Context, tasks ...socket.Task) (*table.LSTable, error)
}

// registerThreadManagementRoutes exposes thread-level operations:
//   - DELETE /v1/threads/{threadID} — archive/remove thread (DeleteThreadTask)
//   - PUT /v1/threads/{threadID}/name — rename thread (RenameThreadTask)
//   - POST /v1/threads/{threadID}/accept-request — accept message request
func registerThreadManagementRoutes(mux *http.ServeMux, state *messengerRuntime) {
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
			// An archive must retain the local history even if the response
			// also contains a thread removal from the inbox.
			if command.RemoveType == 1 {
				copyResponse := *response
				copyResponse.LSDeleteThread = nil
				for _, deleted := range response.LSDeleteThread {
					if deleted.ThreadKey != threadKey {
						copyResponse.LSDeleteThread = append(copyResponse.LSDeleteThread, deleted)
					}
				}
				response = &copyResponse
			}
			if err := persistTable(ctx, state.db, response, state.events); err != nil {
				http.Error(w, "thread action sent but local sync failed", http.StatusInternalServerError)
				return
			}
		}
		var localErr error
		if command.RemoveType == 1 {
			_, localErr = state.db.ExecContext(ctx, `UPDATE threads SET folder='archived' WHERE id=?`, r.PathValue("threadID"))
		} else {
			_, localErr = state.db.ExecContext(ctx, `DELETE FROM threads WHERE id=?`, r.PathValue("threadID"))
		}
		if localErr != nil {
			http.Error(w, "thread action sent but local update failed", http.StatusInternalServerError)
			return
		}
		if state.events != nil {
			state.events.Notify()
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
			state.events.Notify()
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

// Resolve a direct conversation's recipient from synced identities only.
func directThreadPeer(ctx context.Context, state *messengerRuntime, threadID string) (int64, error) {
	var group bool
	if err := state.db.QueryRowContext(ctx, `SELECT is_group FROM threads WHERE id=?`, threadID).Scan(&group); err != nil {
		return 0, err
	}
	if group {
		return 0, sql.ErrNoRows
	}
	state.mu.RLock()
	self := state.userID
	state.mu.RUnlock()
	if self <= 0 {
		return 0, sql.ErrNoRows
	}
	rows, err := state.db.QueryContext(ctx, `SELECT contact_id FROM thread_participants WHERE thread_id=? AND contact_id != ?`, threadID, strconv.FormatInt(self, 10))
	if err != nil {
		return 0, err
	}
	defer rows.Close()
	var peer int64
	for rows.Next() {
		var raw string
		if err := rows.Scan(&raw); err != nil {
			return 0, err
		}
		id, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || id <= 0 || id == self || peer != 0 {
			return 0, sql.ErrNoRows
		}
		peer = id
	}
	if err := rows.Err(); err != nil {
		return 0, err
	}
	if err := rows.Close(); err != nil {
		return 0, err
	}
	if peer == 0 {
		// One-to-one thread keys can also be contact IDs. Require a
		// synced contact row before using that identity.
		var raw string
		if err := state.db.QueryRowContext(ctx, `SELECT id FROM contacts WHERE id=? AND id != ?`, threadID, strconv.FormatInt(self, 10)).Scan(&raw); err != nil {
			return 0, err
		}
		peer, err = strconv.ParseInt(raw, 10, 64)
		if err != nil || peer <= 0 {
			return 0, sql.ErrNoRows
		}
	}
	return peer, nil
}

func registerThreadPeerRoutes(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/threads/{threadID}/peer", func(w http.ResponseWriter, r *http.Request) {
		peer, err := directThreadPeer(r.Context(), state, r.PathValue("threadID"))
		if err != nil {
			http.Error(w, "direct conversation recipient unavailable", http.StatusUnprocessableEntity)
			return
		}
		writeJSON(w, map[string]string{"peerID": strconv.FormatInt(peer, 10)})
	})
	mux.HandleFunc("POST /v1/threads/{threadID}/block", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			Blocked *bool `json:"blocked"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 1024)
		if json.NewDecoder(r.Body).Decode(&command) != nil || command.Blocked == nil {
			http.Error(w, "invalid block request", http.StatusBadRequest)
			return
		}
		peer, err := directThreadPeer(r.Context(), state, r.PathValue("threadID"))
		if err != nil {
			http.Error(w, "direct conversation recipient unavailable", http.StatusUnprocessableEntity)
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
		action := 0
		if *command.Blocked {
			action = 1
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		response, err := executor.ExecuteTasks(ctx, &socket.SetUserBlockStatusTask{BlockeeID: peer, RequestID: uuid.NewString(), UserBlockAction: action})
		if err != nil {
			http.Error(w, "Messenger block update failed", http.StatusBadGateway)
			return
		}
		if response != nil {
			for _, reset := range response.LSResetUserBlockStatus {
				if reset.ContactID == peer && !reset.Success {
					http.Error(w, "Messenger rejected block update", http.StatusBadGateway)
					return
				}
			}
			if err := persistTable(ctx, state.db, response, state.events); err != nil {
				http.Error(w, "block update sent but local sync failed", http.StatusInternalServerError)
				return
			}
		}
		writeJSON(w, map[string]any{"blocked": *command.Blocked})
	})
}
