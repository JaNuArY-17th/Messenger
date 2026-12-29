package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	msgstore "messenger-native/backend/internal/providers/messenger/storage/messages"
	"net/http"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

type forwardTaskExecutor interface {
	WaitUntilCanSendMessages(context.Context, time.Duration) error
	ExecuteTasks(context.Context, ...socket.Task) (*table.LSTable, error)
}

// Forwarding by message ID is available on the Lightspeed transport. Encrypted
// messages need a separate verified protocol implementation.
func registerMessageForwardRoutes(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/messages/{messageID}/forward-targets", func(w http.ResponseWriter, r *http.Request) {
		source, err := loadMessageActionContext(r.Context(), state.db, r.PathValue("messageID"))
		if err != nil {
			http.Error(w, "message not found", http.StatusNotFound)
			return
		}
		if source.encrypted {
			http.Error(w, "forwarding encrypted messages is unavailable", http.StatusUnprocessableEntity)
			return
		}
		query := strings.TrimSpace(r.URL.Query().Get("q"))
		if len(query) > 256 {
			http.Error(w, "query too long", http.StatusBadRequest)
			return
		}
		hasHybrid, err := msgstore.TableExistsInDB(r.Context(), state.db, "hybrid_thread_mappings")
		if err != nil {
			http.Error(w, "database unavailable", http.StatusInternalServerError)
			return
		}
		hybridFilter := ""
		if hasHybrid {
			hybridFilter = ` AND NOT EXISTS (SELECT 1 FROM hybrid_thread_mappings h WHERE h.wa_thread_jid=t.id)`
		}
		rows, err := state.db.QueryContext(r.Context(), `SELECT t.id, COALESCE(NULLIF(t.title,''),NULLIF(c.name,''),t.id), t.snippet, COALESCE(NULLIF(t.avatar_url,''),c.avatar_url,'')
            FROM threads t LEFT JOIN contacts c ON c.id=t.id WHERE t.folder IN ('inbox','archived') AND t.is_e2ee=0 AND t.id!=?`+hybridFilter+`
            AND (?='' OR instr(lower(COALESCE(t.title,'') || ' ' || COALESCE(c.name,'')),lower(?))>0) ORDER BY t.updated_at DESC LIMIT 100`, source.threadID, query, query)
		if err != nil {
			http.Error(w, "targets unavailable", http.StatusInternalServerError)
			return
		}
		defer rows.Close()
		targets := make([]map[string]string, 0)
		for rows.Next() {
			var id, title, snippet, avatar string
			if err := rows.Scan(&id, &title, &snippet, &avatar); err != nil {
				http.Error(w, "targets unavailable", http.StatusInternalServerError)
				return
			}
			targets = append(targets, map[string]string{"threadID": id, "title": title, "snippet": snippet, "avatarURL": avatar})
		}
		if rows.Err() != nil {
			http.Error(w, "targets unavailable", http.StatusInternalServerError)
			return
		}
		writeJSON(w, targets)
	})

	mux.HandleFunc("POST /v1/messages/{messageID}/forward", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			ClientRequestID string `json:"clientRequestID"`
			TargetThreadID  string `json:"targetThreadID"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 4096)
		if json.NewDecoder(r.Body).Decode(&command) != nil || command.ClientRequestID == "" || len(command.ClientRequestID) > 128 {
			http.Error(w, "invalid forward request", http.StatusBadRequest)
			return
		}
		sourceID := r.PathValue("messageID")
		source, err := loadMessageActionContext(r.Context(), state.db, sourceID)
		if errors.Is(err, sql.ErrNoRows) {
			http.Error(w, "message not found", http.StatusNotFound)
			return
		}
		if err != nil {
			http.Error(w, "message unavailable", http.StatusInternalServerError)
			return
		}
		var unsent, sending bool
		if err := state.db.QueryRowContext(r.Context(), `SELECT unsent,send_status=1 FROM messages WHERE id=?`, sourceID).Scan(&unsent, &sending); err != nil || unsent || sending {
			http.Error(w, "message cannot be forwarded", http.StatusBadRequest)
			return
		}
		_, targetEncrypted, err := loadThreadRoutingFlags(r.Context(), state.db, command.TargetThreadID)
		targetID, parseErr := strconv.ParseInt(command.TargetThreadID, 10, 64)
		if err != nil || parseErr != nil || targetID <= 0 || source.threadID == command.TargetThreadID || source.encrypted || targetEncrypted {
			http.Error(w, "forwarding is unavailable for this conversation", http.StatusUnprocessableEntity)
			return
		}
		var pollCount int
		if err := state.db.QueryRowContext(r.Context(), `SELECT COUNT(*) FROM polls WHERE message_id=?`, sourceID).Scan(&pollCount); err != nil || pollCount != 0 {
			http.Error(w, "message type cannot be forwarded", http.StatusUnprocessableEntity)
			return
		}
		state.mu.RLock()
		client, status, executor := state.client, state.status, state.forwardTaskExecutor
		state.mu.RUnlock()
		if executor == nil && (client == nil || status != "connected") {
			liveClient, _, ok := waitForLightspeedReady(r.Context(), state, 8*time.Second)
			if !ok {
				http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
				return
			}
			client = liveClient
			executor = liveClient
		} else if executor == nil {
			executor = client
		}
		if executor == nil || status != "connected" && client == nil {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		if err := executor.WaitUntilCanSendMessages(ctx, 15*time.Second); err != nil {
			http.Error(w, "Messenger is not ready", http.StatusServiceUnavailable)
			return
		}

		// Reserve before dispatch. A repeated request can never send twice,
		// including after a process restart or a lost response.
		otid := methods.GenerateEpochID()
		result, err := state.db.ExecContext(ctx, `INSERT OR IGNORE INTO forward_requests(request_id,source_id,target_id,offline_id,state) VALUES (?,?,?,?,'uncertain')`, command.ClientRequestID, sourceID, command.TargetThreadID, strconv.FormatInt(otid, 10))
		if err != nil {
			http.Error(w, "forward storage unavailable", http.StatusInternalServerError)
			return
		}
		inserted, _ := result.RowsAffected()
		if inserted == 0 {
			var storedSource, storedTarget, status, id string
			err := state.db.QueryRowContext(ctx, `SELECT source_id,target_id,state,message_id FROM forward_requests WHERE request_id=?`, command.ClientRequestID).Scan(&storedSource, &storedTarget, &status, &id)
			if errors.Is(err, sql.ErrNoRows) {
				// Another request for this pair is still unresolved.
				writeJSON(w, map[string]string{"state": "uncertain", "messageID": ""})
				return
			}
			if err != nil || storedSource != sourceID || storedTarget != command.TargetThreadID {
				http.Error(w, "forward request conflict", http.StatusConflict)
				return
			}
			writeJSON(w, map[string]string{"state": status, "messageID": id})
			return
		}
		response, sendErr := executor.ExecuteTasks(ctx, &socket.SendMessageTask{
			ThreadId: targetID, Otid: otid, Source: table.MESSENGER_INBOX_IN_THREAD,
			SendType: table.FORWARD, SyncGroup: 1, ForwardedMsgId: sourceID, InitiatingSource: table.FACEBOOK_INBOX,
		})
		ack := lightspeedAck(response, otid)
		if sendErr != nil {
			ack = sendAck{state: "uncertain"}
		}
		// Record the result even if the HTTP caller has disconnected.
		saveCtx, done := context.WithTimeout(context.Background(), 5*time.Second)
		defer done()
		_, _ = state.db.ExecContext(saveCtx, `UPDATE forward_requests SET state=?,message_id=? WHERE request_id=? AND state='uncertain'`, ack.state, ack.id, command.ClientRequestID)
		if response != nil {
			_ = persistTable(saveCtx, state.db, response, state.events)
		}
		var savedState, savedID string
		if err := state.db.QueryRowContext(saveCtx, `SELECT state,message_id FROM forward_requests WHERE request_id=?`, command.ClientRequestID).Scan(&savedState, &savedID); err != nil {
			writeJSON(w, map[string]string{"state": "uncertain", "messageID": ""})
			return
		}
		writeJSON(w, map[string]string{"state": savedState, "messageID": savedID})
	})
}
