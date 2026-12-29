package messenger

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"slices"
	"strconv"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

// groupTaskExecutor is the subset of *messagix.Client the group management
// routes use. Overridden in tests via messengerRuntime.groupTaskExecutor.
type groupTaskExecutor interface {
	ExecuteTasks(ctx context.Context, tasks ...socket.Task) (*table.LSTable, error)
}

// randomRequestID produces a hex request ID for SetUserBlockStatusTask.
// The connector uses a UUID (pkg/connector/handlematrix.go); the server only
// needs a unique correlation ID, so a crypto-random hex string is used to
// avoid a direct dependency change.
func randomRequestID() string {
	buf := make([]byte, 16)
	if _, err := rand.Read(buf); err != nil {
		return strconv.FormatInt(time.Now().UnixNano(), 16)
	}
	return hex.EncodeToString(buf)
}

// registerGroupManagementRoutes exposes group and contact-level operations:
//   - POST /v1/groups — create a group (CreateGroupTask)
//   - POST /v1/threads/{threadID}/participants — add members (AddParticipantsTask)
//   - DELETE /v1/threads/{threadID}/participants/{contactID} — remove member (RemoveParticipantTask)
//   - PUT /v1/threads/{threadID}/participants/{contactID}/admin — admin toggle (UpdateAdminTask)
//   - POST /v1/users/{userID}/block — block/unblock a user (SetUserBlockStatusTask)
//
// Task payloads mirror the upstream connector (pkg/connector/startchat.go
// CreateGroup, pkg/connector/handlematrix.go participant/block handlers).
func registerGroupManagementRoutes(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("POST /v1/groups", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			ParticipantIDs []int64 `json:"participantIDs"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil {
			http.Error(w, "invalid request", http.StatusBadRequest)
			return
		}
		participants := make([]int64, 0, len(command.ParticipantIDs))
		for _, id := range command.ParticipantIDs {
			if id <= 0 {
				http.Error(w, "invalid participant ID", http.StatusBadRequest)
				return
			}
			if !slices.Contains(participants, id) {
				participants = append(participants, id)
			}
		}
		if len(participants) == 0 {
			http.Error(w, "at least one participant is required", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status, executor := state.client, state.status, state.groupTaskExecutor
		state.mu.RUnlock()
		if executor == nil && (client == nil || status != "connected") {
			liveClient, _, ok := waitForLightspeedReady(r.Context(), state, 8*time.Second)
			if !ok {
				http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
				return
			}
			client = liveClient
		} else if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		if executor == nil {
			executor = client
		}
		// Mirrors connector CreateGroup (startchat.go): epoch IDs for the
		// optimistic thread key and OTID, Source 0 / SendType 8.
		threadID := methods.GenerateEpochID()
		otid := methods.GenerateEpochID()
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		response, err := executor.ExecuteTasks(ctx, &socket.CreateGroupTask{
			Participants: participants,
			SendPayload: socket.CreateGroupPayload{
				ThreadID: threadID,
				OTID:     strconv.FormatInt(otid, 10),
				Source:   0,
				SendType: 8,
			},
		})
		if err != nil {
			http.Error(w, "group creation failed", http.StatusBadGateway)
			return
		}
		if response != nil && len(response.LSIssueNewError) > 0 {
			http.Error(w, "Messenger rejected the group creation", http.StatusForbidden)
			return
		}
		realThreadID := int64(0)
		if response != nil && len(response.LSReplaceOptimisticThread) > 0 {
			// Connector contract: ThreadKey1 is the requested optimistic key,
			// ThreadKey2 the real server thread ID.
			if response.LSReplaceOptimisticThread[0].ThreadKey1 == threadID && response.LSReplaceOptimisticThread[0].ThreadKey2 > 0 {
				realThreadID = response.LSReplaceOptimisticThread[0].ThreadKey2
			}
		}
		if response != nil {
			if err := persistTable(ctx, state.db, response, state.events); err != nil {
				// Non-fatal; sync will reconcile.
				_ = err
			}
		}
		resultID := threadID
		if realThreadID > 0 {
			resultID = realThreadID
		}
		writeJSON(w, map[string]string{"threadID": strconv.FormatInt(resultID, 10)})
	})

	mux.HandleFunc("POST /v1/threads/{threadID}/participants", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			ContactIDs []int64 `json:"contactIDs"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil {
			http.Error(w, "invalid request", http.StatusBadRequest)
			return
		}
		contactIDs := make([]int64, 0, len(command.ContactIDs))
		for _, id := range command.ContactIDs {
			if id <= 0 {
				http.Error(w, "invalid contact ID", http.StatusBadRequest)
				return
			}
			if !slices.Contains(contactIDs, id) {
				contactIDs = append(contactIDs, id)
			}
		}
		if len(contactIDs) == 0 {
			http.Error(w, "at least one contact is required", http.StatusBadRequest)
			return
		}
		threadKey, err := strconv.ParseInt(r.PathValue("threadID"), 10, 64)
		if err != nil || threadKey <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status, executor := state.client, state.status, state.groupTaskExecutor
		state.mu.RUnlock()
		if executor == nil && (client == nil || status != "connected") {
			liveClient, _, ok := waitForLightspeedReady(r.Context(), state, 8*time.Second)
			if !ok {
				http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
				return
			}
			client = liveClient
		} else if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		if executor == nil {
			executor = client
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		response, err := executor.ExecuteTasks(ctx, &socket.AddParticipantsTask{
			ThreadKey:  threadKey,
			ContactIDs: contactIDs,
			SyncGroup:  1,
		})
		if err != nil {
			http.Error(w, "adding participants failed", http.StatusBadGateway)
			return
		}
		if response != nil {
			if err := persistTable(ctx, state.db, response, state.events); err != nil {
				_ = err
			}
		}
		writeJSON(w, map[string]any{"state": "added", "count": len(contactIDs)})
	})

	mux.HandleFunc("DELETE /v1/threads/{threadID}/participants/{contactID}", func(w http.ResponseWriter, r *http.Request) {
		threadKey, err := strconv.ParseInt(r.PathValue("threadID"), 10, 64)
		if err != nil || threadKey <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		contactID, err := strconv.ParseInt(r.PathValue("contactID"), 10, 64)
		if err != nil || contactID <= 0 {
			http.Error(w, "invalid contact ID", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status, executor := state.client, state.status, state.groupTaskExecutor
		state.mu.RUnlock()
		if executor == nil && (client == nil || status != "connected") {
			liveClient, _, ok := waitForLightspeedReady(r.Context(), state, 8*time.Second)
			if !ok {
				http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
				return
			}
			client = liveClient
		} else if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		if executor == nil {
			executor = client
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		response, err := executor.ExecuteTasks(ctx, &socket.RemoveParticipantTask{
			ThreadID:  threadKey,
			ContactID: contactID,
		})
		if err != nil {
			http.Error(w, "removing participant failed", http.StatusBadGateway)
			return
		}
		if response != nil {
			if err := persistTable(ctx, state.db, response, state.events); err != nil {
				_ = err
			}
		}
		writeJSON(w, map[string]any{"state": "removed", "contactID": contactID})
	})

	mux.HandleFunc("PUT /v1/threads/{threadID}/participants/{contactID}/admin", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			IsAdmin bool `json:"isAdmin"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil {
			http.Error(w, "invalid request", http.StatusBadRequest)
			return
		}
		threadKey, err := strconv.ParseInt(r.PathValue("threadID"), 10, 64)
		if err != nil || threadKey <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		contactID, err := strconv.ParseInt(r.PathValue("contactID"), 10, 64)
		if err != nil || contactID <= 0 {
			http.Error(w, "invalid contact ID", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status, executor := state.client, state.status, state.groupTaskExecutor
		state.mu.RUnlock()
		if executor == nil && (client == nil || status != "connected") {
			liveClient, _, ok := waitForLightspeedReady(r.Context(), state, 8*time.Second)
			if !ok {
				http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
				return
			}
			client = liveClient
		} else if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		if executor == nil {
			executor = client
		}
		adminValue := 0
		if command.IsAdmin {
			adminValue = 1
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		response, err := executor.ExecuteTasks(ctx, &socket.UpdateAdminTask{
			ThreadKey: threadKey,
			ContactID: contactID,
			IsAdmin:   adminValue,
		})
		if err != nil {
			// Server rejects non-admin attempts; surface as rejection.
			http.Error(w, "admin update failed or was rejected", http.StatusBadGateway)
			return
		}
		if response != nil {
			if err := persistTable(ctx, state.db, response, state.events); err != nil {
				_ = err
			}
		}
		writeJSON(w, map[string]any{"state": "updated", "isAdmin": command.IsAdmin})
	})

	mux.HandleFunc("POST /v1/users/{userID}/block", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			Block bool `json:"block"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil {
			http.Error(w, "invalid request", http.StatusBadRequest)
			return
		}
		userID, err := strconv.ParseInt(r.PathValue("userID"), 10, 64)
		if err != nil || userID <= 0 {
			http.Error(w, "invalid user ID", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status, executor := state.client, state.status, state.groupTaskExecutor
		state.mu.RUnlock()
		if executor == nil && (client == nil || status != "connected") {
			liveClient, _, ok := waitForLightspeedReady(r.Context(), state, 8*time.Second)
			if !ok {
				http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
				return
			}
			client = liveClient
		} else if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		if executor == nil {
			executor = client
		}
		action := 0
		if command.Block {
			action = 1
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		response, err := executor.ExecuteTasks(ctx, &socket.SetUserBlockStatusTask{
			BlockeeID:       userID,
			RequestID:       randomRequestID(),
			UserBlockAction: action,
		})
		if err != nil {
			http.Error(w, "block status update failed", http.StatusBadGateway)
			return
		}
		// The connector checks LSResetUserBlockStatus for a server-side reject
		// (handlematrix.go); mirror that here.
		if response != nil {
			for _, reset := range response.LSResetUserBlockStatus {
				if reset.ContactID == userID && !reset.Success {
					http.Error(w, "Messenger rejected the block status update", http.StatusForbidden)
					return
				}
			}
			if err := persistTable(ctx, state.db, response, state.events); err != nil {
				_ = err
			}
		}
		writeJSON(w, map[string]any{"state": "updated", "blocked": command.Block})
	})
}
