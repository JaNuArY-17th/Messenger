package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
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
		threadIDStr := r.PathValue("threadID")
		upstreamKey := resolveLightspeedThreadKey(ctx, state.db, threadIDStr, threadKey)
		response, err := executor.ExecuteTasks(ctx, &socket.DeleteThreadTask{
			ThreadKey:  upstreamKey,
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
					if deleted.ThreadKey != threadKey && deleted.ThreadKey != upstreamKey {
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
		tx, localErr := state.db.BeginTx(ctx, nil)
		if localErr == nil {
			defer tx.Rollback()
			if command.RemoveType == 1 {
				_, localErr = tx.ExecContext(ctx, `UPDATE threads SET folder='archived' WHERE id=?`, threadIDStr)
			} else {
				localErr = deleteThreadCascade(ctx, tx, threadIDStr)
			}
			if localErr == nil {
				_, localErr = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadIDStr)
			}
			if localErr == nil {
				_, localErr = tx.ExecContext(ctx, `DELETE FROM sync_events WHERE sequence <= COALESCE((SELECT MAX(sequence) - 10000 FROM sync_events), 0)`)
			}
			if localErr == nil {
				localErr = tx.Commit()
			}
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
		threadIDStr := r.PathValue("threadID")
		threadKey, err := strconv.ParseInt(threadIDStr, 10, 64)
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
		upstreamKey := resolveLightspeedThreadKey(ctx, state.db, threadIDStr, threadKey)
		response, err := executor.ExecuteTasks(ctx, &socket.RenameThreadTask{
			ThreadKey:  upstreamKey,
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
		// Update local thread title and emit a sync event so clients refresh immediately.
		if tx, txErr := state.db.BeginTx(ctx, nil); txErr == nil {
			defer tx.Rollback()
			_, _ = tx.ExecContext(ctx, `UPDATE threads SET title=? WHERE id=?`, newName, threadIDStr)
			_, _ = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadIDStr)
			_, _ = tx.ExecContext(ctx, `DELETE FROM sync_events WHERE sequence <= COALESCE((SELECT MAX(sequence) - 10000 FROM sync_events), 0)`)
			_ = tx.Commit()
		}
		if state.events != nil {
			state.events.Notify()
		}
		writeJSON(w, map[string]string{"state": "renamed", "name": newName})
	})

	// POST /v1/threads/{threadID}/accept-request — accept a message request.
	mux.HandleFunc("POST /v1/threads/{threadID}/accept-request", func(w http.ResponseWriter, r *http.Request) {
		threadIDStr := r.PathValue("threadID")
		threadKey, err := strconv.ParseInt(threadIDStr, 10, 64)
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
		upstreamKey := resolveLightspeedThreadKey(ctx, state.db, threadIDStr, threadKey)
		response, err := executor.ExecuteTasks(ctx, &socket.AcceptMessageRequestTask{
			ThreadKey: upstreamKey,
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
		if tx, txErr := state.db.BeginTx(ctx, nil); txErr == nil {
			defer tx.Rollback()
			_, _ = tx.ExecContext(ctx, `UPDATE threads SET folder='inbox' WHERE id=?`, threadIDStr)
			_, _ = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadIDStr)
			_, _ = tx.ExecContext(ctx, `DELETE FROM sync_events WHERE sequence <= COALESCE((SELECT MAX(sequence) - 10000 FROM sync_events), 0)`)
			_ = tx.Commit()
		}
		if state.events != nil {
			state.events.Notify()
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
		// Hybrid 1:1 threads store the WhatsApp JID in threads.id while
		// hybrid_thread_mappings links back to the peer's Facebook user ID.
		if exists, _ := schema.TableExists(ctx, state.db, "hybrid_thread_mappings"); exists {
			var fbID string
			if err := state.db.QueryRowContext(ctx, `SELECT fb_thread_key FROM hybrid_thread_mappings WHERE wa_thread_jid=? AND fb_thread_key != ? LIMIT 1`, threadID, strconv.FormatInt(self, 10)).Scan(&fbID); err == nil {
				if parsed, parseErr := strconv.ParseInt(fbID, 10, 64); parseErr == nil && parsed > 0 && parsed != self {
					return parsed, nil
				}
			}
		}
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
