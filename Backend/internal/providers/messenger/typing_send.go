package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	waTypes "go.mau.fi/whatsmeow/types"
)

// statelessTaskExecutor is the subset of *messagix.Client the typing-send
// route uses. Mirrors how mautrix-meta's own bridge sends typing indicators
// for unencrypted threads (pkg/connector/handlematrix.go HandleMatrixTyping:
// Client.ExecuteStatelessTask with socket.UpdatePresenceTask).
type statelessTaskExecutor interface {
	ExecuteStatelessTask(ctx context.Context, task socket.Task) error
}

// chatPresenceSender is the subset of *whatsmeow.Client the typing-send route
// uses for encrypted (E2EE) threads, mirroring the bridge's
// E2EEClient.SendChatPresence branch of HandleMatrixTyping.
type chatPresenceSender interface {
	SendChatPresence(ctx context.Context, jid waTypes.JID, state waTypes.ChatPresence, media waTypes.ChatPresenceMedia) error
}

// buildTypingPresenceTask maps a local thread row onto the Lightspeed
// presence task. The backend does not persist the full Meta ThreadType enum,
// so threads are reported with the plain ONE_TO_ONE/GROUP_THREAD types the
// same way the bridge reports non-E2EE one-to-one vs group threads.
func buildTypingPresenceTask(threadKey int64, isGroup, isTyping bool) *socket.UpdatePresenceTask {
	threadType := table.ONE_TO_ONE
	isGroupThread := int64(0)
	if isGroup {
		threadType = table.GROUP_THREAD
		isGroupThread = 1
	}
	typing := int64(0)
	if isTyping {
		typing = 1
	}
	return &socket.UpdatePresenceTask{
		ThreadKey:     threadKey,
		IsGroupThread: isGroupThread,
		IsTyping:      typing,
		Attribution:   0,
		SyncGroup:     1,
		ThreadType:    int64(threadType),
	}
}

// registerTypingSendRoute exposes outgoing typing indicators. Receiving is
// handled by the existing GET /v1/threads/{threadID}/typing route fed by
// LSUpdateTypingIndicator sync events.
func registerTypingSendRoute(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("POST /v1/threads/{threadID}/typing", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			Typing bool `json:"typing"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 4*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil {
			http.Error(w, "invalid typing request", http.StatusBadRequest)
			return
		}
		threadKey, err := strconv.ParseInt(r.PathValue("threadID"), 10, 64)
		if err != nil || threadKey <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		var isGroup, isE2EE bool
		err = state.db.QueryRowContext(r.Context(), `SELECT is_group, is_e2ee FROM threads WHERE id=?`, r.PathValue("threadID")).Scan(&isGroup, &isE2EE)
		if errors.Is(err, sql.ErrNoRows) {
			http.Error(w, "unknown thread", http.StatusNotFound)
			return
		} else if err != nil {
			http.Error(w, "database unavailable", http.StatusInternalServerError)
			return
		}
		state.mu.RLock()
		client, waClient, status := state.client, state.waClient, state.status
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 10*time.Second)
		defer cancel()
		if isE2EE {
			sender := state.typingPresenceSender
			if sender == nil {
				if waClient == nil || !waClient.IsConnected() || !waClient.IsLoggedIn() {
					http.Error(w, "encrypted Messenger session is not ready", http.StatusServiceUnavailable)
					return
				}
				sender = waClient
			}
			server := waTypes.MessengerServer
			if isGroup {
				server = waTypes.GroupServer
			}
			chatState := waTypes.ChatPresencePaused
			if command.Typing {
				chatState = waTypes.ChatPresenceComposing
			}
			jid := waTypes.NewJID(r.PathValue("threadID"), server)
			if err := sender.SendChatPresence(ctx, jid, chatState, waTypes.ChatPresenceMediaText); err != nil {
				http.Error(w, "encrypted typing indicator failed", http.StatusBadGateway)
				return
			}
			writeJSON(w, map[string]bool{"typing": command.Typing, "encrypted": true})
			return
		}
		executor := state.typingTaskExecutor
		if executor == nil {
			executor = client
		}
		if err := executor.ExecuteStatelessTask(ctx, buildTypingPresenceTask(threadKey, isGroup, command.Typing)); err != nil {
			http.Error(w, "typing indicator failed", http.StatusBadGateway)
			return
		}
		writeJSON(w, map[string]bool{"typing": command.Typing})
	})
}
