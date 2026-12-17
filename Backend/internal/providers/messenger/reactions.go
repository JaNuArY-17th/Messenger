package messenger

// Reaction routes: POST /v1/reactions and POST /v1/threads/{threadID}/quick-reaction.
//
// Lightspeed threads use socket.SendReactionTask (connector HandleMatrixReaction
// FB branch, handlematrix.go:318). E2EE threads use the
// ConsumerApplication_ReactionMessage stanza over whatsmeow SendFBMessage
// (connector WA branch, handlematrix.go:333; an empty emoji text removes the
// reaction, :385). After a confirmed E2EE reaction the local reaction state is
// mirrored idempotently (applyLocalE2EEReaction); the realtime echo
// (history.go applyRealtimeE2EEReaction) applies the same update when it lands.

import (
	"context"
	"encoding/json"
	"net/http"
	"strconv"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

func registerReactionRoutes(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("POST /v1/reactions", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			ThreadID  string `json:"threadID"`
			MessageID string `json:"messageID"`
			Emoji     string `json:"emoji"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil || command.ThreadID == "" || command.MessageID == "" {
			http.Error(w, "threadID and messageID are required", http.StatusBadRequest)
			return
		}
		msgCtx, err := loadMessageActionContext(r.Context(), state.db, command.MessageID)
		if err != nil || msgCtx.threadID != command.ThreadID {
			http.Error(w, "reaction target is unavailable in this conversation", http.StatusNotFound)
			return
		}
		if msgCtx.encrypted {
			reactE2EE(w, r, state, msgCtx, command.Emoji)
			return
		}
		state.mu.RLock()
		client, status, actorID, executor := state.client, state.status, state.userID, state.reactionTaskExecutor
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		if executor == nil {
			executor = client
		}
		threadKey, err := strconv.ParseInt(command.ThreadID, 10, 64)
		if err != nil {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		response, err := executor.ExecuteTasks(ctx, &socket.SendReactionTask{
			ThreadKey:       threadKey,
			TimestampMs:     msgCtx.timestamp,
			MessageID:       command.MessageID,
			ActorID:         actorID,
			Reaction:        command.Emoji,
			SyncGroup:       1,
			SendAttribution: table.MESSENGER_INBOX_IN_THREAD,
		})
		if err != nil {
			http.Error(w, "Messenger reaction failed", http.StatusBadGateway)
			return
		}
		if err := persistTable(ctx, state.db, response, state.events); err != nil {
			http.Error(w, "reaction sent but local state update failed", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]string{"state": "sent"})
	})
	mux.HandleFunc("POST /v1/threads/{threadID}/quick-reaction", func(w http.ResponseWriter, r *http.Request) {
		threadID := r.PathValue("threadID")
		threadKey, err := strconv.ParseInt(threadID, 10, 64)
		if err != nil || threadKey <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		isGroup, encrypted, flagsErr := loadThreadRoutingFlags(r.Context(), state.db, threadID)
		if flagsErr == nil && encrypted {
			var msg messageActionContext
			msg.threadID = threadID
			err := state.db.QueryRowContext(r.Context(),
				`SELECT id, timestamp, sender_id FROM messages WHERE thread_id=? ORDER BY timestamp DESC, id DESC LIMIT 1`, threadID).
				Scan(&msg.id, &msg.timestamp, &msg.senderID)
			if err != nil {
				http.Error(w, "conversation has no recent message", http.StatusNotFound)
				return
			}
			msg.isGroup = isGroup
			msg.encrypted = true
			reactE2EE(w, r, state, &msg, "👍")
			return
		}
		state.mu.RLock()
		client, status, actorID, executor := state.client, state.status, state.userID, state.reactionTaskExecutor
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		if executor == nil {
			executor = client
		}
		var messageID string
		var timestamp int64
		if err := state.db.QueryRowContext(r.Context(), `SELECT id, timestamp FROM messages WHERE thread_id=? ORDER BY timestamp DESC, id DESC LIMIT 1`, threadID).Scan(&messageID, &timestamp); err != nil {
			http.Error(w, "conversation has no recent message", http.StatusNotFound)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		response, err := executor.ExecuteTasks(ctx, &socket.SendReactionTask{ThreadKey: threadKey, TimestampMs: timestamp, MessageID: messageID, ActorID: actorID, Reaction: "👍", SyncGroup: 1, SendAttribution: table.MESSENGER_INBOX_IN_THREAD})
		if err != nil {
			http.Error(w, "Messenger quick reaction failed", http.StatusBadGateway)
			return
		}
		if err := persistTable(ctx, state.db, response, state.events); err != nil {
			http.Error(w, "reaction sent but local state could not be updated", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]string{"state": "sent"})
	})
}

// reactE2EE sends a reaction for a message in an E2EE thread over the whatsmeow
// E2EE client and mirrors the result locally. An empty emoji removes the
// reaction (connector HandleMatrixReactionRemove semantics, handlematrix.go:385).
func reactE2EE(w http.ResponseWriter, r *http.Request, state *messengerRuntime, msg *messageActionContext, emoji string) {
	sender, ok := state.e2eeSenderForActions(state.userID)
	if !ok {
		http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
		return
	}
	chatJID, err := e2eeChatJID(msg.threadID, msg.isGroup)
	if err != nil {
		http.Error(w, "thread unavailable", http.StatusBadRequest)
		return
	}
	key, err := buildE2EEMessageKey(chatJID, msg.id, msg.senderID, state.userID, msg.isGroup)
	if err != nil {
		http.Error(w, "message key unavailable", http.StatusInternalServerError)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
	defer cancel()
	ack := sendE2EEActionStanza(ctx, sender, chatJID, e2eeReactionStanza(key, emoji, time.Now().UnixMilli()))
	switch ack.state {
	case "sent":
		// Confirmed by a matching server response.
	case "failed":
		http.Error(w, "Messenger reaction failed", http.StatusBadGateway)
		return
	default:
		// uncertain: the realtime reaction echo
		// (history.go applyRealtimeE2EEReaction) reconciles local state if the
		// reaction did land.
		http.Error(w, "Messenger reaction could not be confirmed", http.StatusBadGateway)
		return
	}
	if err := applyLocalE2EEReaction(r.Context(), state.db, state.events, msg.threadID, msg.id, strconv.FormatInt(state.userID, 10), emoji); err != nil {
		http.Error(w, "reaction sent but local state update failed", http.StatusInternalServerError)
		return
	}
	writeJSON(w, map[string]string{"state": "sent"})
}
