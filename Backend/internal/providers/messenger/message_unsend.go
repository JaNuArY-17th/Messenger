package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	"net/http"
	"strconv"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

// unsendTaskExecutor is the subset of *messagix.Client the unsend routes use.
// Overridden in tests via messengerRuntime.unsendTaskExecutor; nil means use state.client.
type unsendTaskExecutor interface {
	ExecuteTasks(ctx context.Context, tasks ...socket.Task) (*table.LSTable, error)
}

// registerMessageUnsendRoute handles unsending (deleting) a message.
// Two modes:
//   - "everyone": removes the message for all participants. Only allowed for
//     outgoing messages. Lightspeed: socket.DeleteMessageTask (connector
//     handlematrix.go:532). E2EE: ConsumerApplication_ApplicationData_Revoke
//     stanza over whatsmeow (connector handlematrix.go:540).
//   - "me": removes the message only for the current user. Allowed for any
//     message the user can see. Lightspeed: socket.DeleteMessageMeOnlyTask.
//     E2EE: local-only soft delete — bridgev2 removes me-only deletions from
//     the local DB and the Lightspeed task does not accept WA message IDs.
func registerMessageUnsendRoute(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("POST /v1/messages/{messageID}/unsend", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			ThreadID string `json:"threadID"`
			Scope    string `json:"scope"` // "everyone" (default) or "me"
		}
		r.Body = http.MaxBytesReader(w, r.Body, 4*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil {
			http.Error(w, "invalid unsend request", http.StatusBadRequest)
			return
		}
		messageID := r.PathValue("messageID")
		if messageID == "" {
			http.Error(w, "message ID is required", http.StatusBadRequest)
			return
		}
		scope := command.Scope
		if scope == "" {
			scope = "everyone"
		}
		if scope != "everyone" && scope != "me" {
			http.Error(w, "scope must be 'everyone' or 'me'", http.StatusBadRequest)
			return
		}

		// Verify message exists and get thread context.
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

		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()

		if msgCtx.encrypted {
			if scope == "me" {
				// E2EE "remove for me" is a local operation: bridgev2 deletes
				// me-only removals from the local DB, and the Lightspeed
				// DeleteMessageMeOnlyTask does not accept WA message IDs.
				if err := applyLocalUnsend(ctx, state.db, state.events, messageID); err != nil {
					http.Error(w, "remove-for-me failed", http.StatusBadGateway)
					return
				}
				writeJSON(w, map[string]string{"state": "removed_locally", "messageID": messageID, "scope": "me"})
				return
			}
			// scope == "everyone": only own messages can be unsent for everyone.
			if !msgCtx.outgoing {
				http.Error(w, "can only unsend your own messages for everyone", http.StatusForbidden)
				return
			}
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
			ack := sendE2EEActionStanza(ctx, sender, chatJID, e2eeRevokeStanza(key))
			switch ack.state {
			case "sent":
				// Confirmed by a matching server response.
			case "failed":
				http.Error(w, "message unsend failed", http.StatusBadGateway)
				return
			default:
				// uncertain: the realtime revoke echo
				// (history.go applyRealtimeE2EERevoke) reconciles local state
				// if the unsend did land.
				http.Error(w, "message unsend could not be confirmed", http.StatusBadGateway)
				return
			}
			if err := applyLocalUnsend(ctx, state.db, state.events, messageID); err != nil {
				http.Error(w, "unsend sent but local state update failed", http.StatusInternalServerError)
				return
			}
			writeJSON(w, map[string]string{"state": "unsent", "messageID": messageID, "scope": "everyone"})
			return
		}

		state.mu.RLock()
		client, status, executor := state.client, state.status, state.unsendTaskExecutor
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

		if scope == "everyone" {
			// Only own messages can be unsent for everyone.
			if !msgCtx.outgoing {
				http.Error(w, "can only unsend your own messages for everyone", http.StatusForbidden)
				return
			}
			response, err := executor.ExecuteTasks(ctx, &socket.DeleteMessageTask{
				MessageId: messageID,
			})
			if err != nil {
				http.Error(w, "message unsend failed", http.StatusBadGateway)
				return
			}
			if response != nil {
				if err := persistTable(ctx, state.db, response, state.events); err != nil {
					// Non-fatal: the unsend was sent.
				}
			}
			if err := applyLocalUnsend(ctx, state.db, state.events, messageID); err != nil {
				http.Error(w, "unsend sent but local state update failed", http.StatusInternalServerError)
				return
			}
			writeJSON(w, map[string]string{"state": "unsent", "messageID": messageID, "scope": "everyone"})
			return
		}

		// scope == "me": remove locally + send DeleteMessageMeOnlyTask.
		threadKey, parseErr := strconv.ParseInt(msgCtx.threadID, 10, 64)
		if parseErr != nil {
			http.Error(w, "thread ID is not a valid Messenger ID", http.StatusInternalServerError)
			return
		}
		response, err := executor.ExecuteTasks(ctx, &socket.DeleteMessageMeOnlyTask{
			ThreadKey: threadKey,
			MessageId: messageID,
		})
		if err != nil {
			// Even if the upstream task fails, we still remove locally.
			if localErr := applyLocalUnsend(ctx, state.db, state.events, messageID); localErr != nil {
				http.Error(w, "remove-for-me failed", http.StatusBadGateway)
				return
			}
			writeJSON(w, map[string]string{"state": "removed_locally", "messageID": messageID, "scope": "me"})
			return
		}
		if response != nil {
			if err := persistTable(ctx, state.db, response, state.events); err != nil {
				// Non-fatal.
			}
		}
		if err := applyLocalUnsend(ctx, state.db, state.events, messageID); err != nil {
			http.Error(w, "unsend sent but local state update failed", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]string{"state": "removed", "messageID": messageID, "scope": "me"})
	})
}

// applyLocalUnsend marks a message as unsent in the local database.
// For "me" scope this is a soft delete; for "everyone" scope we also
// remove it from the local DB entirely (matching Messenger behavior where
// the message disappears for all parties).
func applyLocalUnsend(ctx context.Context, db *sql.DB, notifier *eventstore.Notifier, messageID string) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var threadID string
	if err := tx.QueryRowContext(ctx, `SELECT thread_id FROM messages WHERE id=?`, messageID).Scan(&threadID); err != nil {
		return err
	}
	// Mark as unsent (soft delete — the row stays but is filtered out in queries).
	if _, err := tx.ExecContext(ctx, `UPDATE messages SET unsent=1, body='' WHERE id=?`, messageID); err != nil {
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
