package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	syncdata "messenger-native/backend/internal/providers/messenger/syncdata"
	"net/http"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

// editTaskExecutor is the subset of *messagix.Client the edit-message route uses.
// Overridden in tests via messengerRuntime.editTaskExecutor; nil means use state.client.
type editTaskExecutor interface {
	ExecuteTasks(ctx context.Context, tasks ...socket.Task) (*table.LSTable, error)
}

// registerMessageEditRoute handles editing an outgoing text message.
// Lightspeed threads: pinned messagix socket.EditMessageTask{MessageID, Text}
// (connector reference handlematrix.go:424).
// E2EE threads: ConsumerApplication_Content_EditMessage stanza over whatsmeow
// SendFBMessage (connector reference handlematrix.go:502) with the message key
// rebuilt from the local message row (message_e2ee.go buildE2EEMessageKey,
// mirroring connector messageIDToWAKey events.go:427).
func registerMessageEditRoute(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("POST /v1/messages/{messageID}/edit", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			ThreadID string `json:"threadID"`
			Text     string `json:"text"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 64*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil {
			http.Error(w, "invalid edit request", http.StatusBadRequest)
			return
		}
		messageID := r.PathValue("messageID")
		if messageID == "" {
			http.Error(w, "message ID is required", http.StatusBadRequest)
			return
		}
		newText := strings.TrimSpace(command.Text)
		if newText == "" {
			http.Error(w, "edited text must not be empty", http.StatusBadRequest)
			return
		}
		if len([]rune(newText)) > 20000 {
			http.Error(w, "edited text exceeds maximum length", http.StatusBadRequest)
			return
		}

		// Verify message exists, belongs to the given thread, and is outgoing.
		msgCtx, err := loadMessageActionContext(r.Context(), state.db, messageID)
		if err == sql.ErrNoRows {
			http.Error(w, "message not found", http.StatusNotFound)
			return
		} else if err != nil {
			http.Error(w, "database unavailable", http.StatusInternalServerError)
			return
		}
		if command.ThreadID != "" && msgCtx.threadID != command.ThreadID {
			http.Error(w, "message does not belong to the specified thread", http.StatusBadRequest)
			return
		}
		if !msgCtx.outgoing {
			http.Error(w, "can only edit your own messages", http.StatusForbidden)
			return
		}
		if msgCtx.body == newText {
			writeJSON(w, map[string]string{"state": "noop", "messageID": messageID})
			return
		}

		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()

		if msgCtx.encrypted {
			// E2EE path: ConsumerApplication_Content_EditMessage over whatsmeow,
			// mirroring the connector's HandleMatrixEdit WA branch
			// (handlematrix.go:502). The Lightspeed client is not involved.
			sender, selfUserID, ok := state.e2eeSenderForActions(ctx)
			if !ok {
				http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
				return
			}
			chatJID, jidErr := e2eeChatJID(msgCtx.threadID, msgCtx.isGroup)
			if jidErr != nil {
				http.Error(w, "thread unavailable", http.StatusBadRequest)
				return
			}
			key, keyErr := buildE2EEMessageKey(chatJID, messageID, msgCtx.senderID, selfUserID, msgCtx.isGroup)
			if keyErr != nil {
				http.Error(w, "message key unavailable", http.StatusInternalServerError)
				return
			}
			ack := sendE2EEActionStanza(ctx, sender, chatJID, e2eeEditStanza(key, newText, time.Now().UnixMilli()))
			switch ack.state {
			case "sent":
				// Confirmed by a matching server response.
			case "failed":
				http.Error(w, "message edit failed", http.StatusBadGateway)
				return
			default:
				// uncertain: the server did not confirm. The realtime edit echo
				// (history.go applyRealtimeE2EEEdit) reconciles local state if
				// the edit did land; reporting success here would not be honest.
				http.Error(w, "message edit could not be confirmed", http.StatusBadGateway)
				return
			}
			if err := applyLocalEdit(ctx, state.db, state.events, messageID, newText); err != nil {
				http.Error(w, "edit sent but local state update failed", http.StatusInternalServerError)
				return
			}
			writeJSON(w, map[string]string{"state": "edited", "messageID": messageID})
			return
		}

		state.mu.RLock()
		client, status, executor := state.client, state.status, state.editTaskExecutor
		state.mu.RUnlock()
		if executor == nil && (client == nil || status != "connected") {
			liveClient, _, ok := waitForLightspeedReady(ctx, state, 8*time.Second)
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

		response, err := executor.ExecuteTasks(ctx, &socket.EditMessageTask{
			MessageID: messageID,
			Text:      newText,
		})
		if err != nil {
			http.Error(w, "message edit failed", http.StatusBadGateway)
			return
		}

		// Update local message body and mark as edited.
		if err := applyLocalEdit(ctx, state.db, state.events, messageID, newText); err != nil {
			http.Error(w, "edit sent but local state update failed", http.StatusInternalServerError)
			return
		}

		// Persist any sync response (LSEditMessage) from the server.
		if response != nil {
			if err := persistTable(ctx, state.db, response, state.events); err != nil {
				// Non-fatal: the edit was sent, local state already updated.
			}
		}

		writeJSON(w, map[string]string{"state": "edited", "messageID": messageID})
	})
}

// applyLocalEdit updates the message body and marks it as edited.
func applyLocalEdit(ctx context.Context, db *sql.DB, notifier *eventstore.Notifier, messageID, newText string) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var threadID string
	if err := tx.QueryRowContext(ctx, `SELECT thread_id FROM messages WHERE id=?`, messageID).Scan(&threadID); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `UPDATE messages SET body=?, is_edited=1 WHERE id=?`, newText, messageID); err != nil {
		return err
	}
	if err := syncdata.ReplaceMessageMentions(ctx, tx, messageID, ""); err != nil {
		return err
	}
	if err := refreshThreadSnippet(ctx, tx, threadID); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `DELETE FROM sync_events WHERE sequence <= COALESCE((SELECT MAX(sequence) - 10000 FROM sync_events), 0)`); err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	if notifier != nil {
		notifier.Notify()
	}
	return nil
}
