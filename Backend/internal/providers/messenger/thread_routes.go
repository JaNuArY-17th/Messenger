package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	msgstore "messenger-native/backend/internal/providers/messenger/storage/messages"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"net/http"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

func registerUserSearchRoute(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/search/users", func(w http.ResponseWriter, r *http.Request) {
		query := strings.TrimSpace(r.URL.Query().Get("q"))
		if len(query) > 256 {
			http.Error(w, "search query is too long", http.StatusBadRequest)
			return
		}
		if len([]rune(query)) < 2 {
			writeJSON(w, []any{})
			return
		}
		state.mu.RLock()
		client, status := state.client, state.status
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		response, err := client.ExecuteTasks(ctx, &socket.SearchUserTask{Query: query, SupportedTypes: []table.SearchType{table.SearchTypeContact, table.SearchTypeGroup, table.SearchTypePage, table.SearchTypeNonContact, table.SearchTypeIGContactFollowing, table.SearchTypeIGContactNonFollowing, table.SearchTypeIGNonContactFollowing, table.SearchTypeIGNonContactNonFollowing, table.SearchTypeCommunityMessagingThread}, SurfaceType: 5})
		if err != nil {
			http.Error(w, "Messenger user search failed", http.StatusBadGateway)
			return
		}
		results := make([]map[string]any, 0, len(response.LSInsertSearchResult))
		seen := make(map[int64]bool)
		for _, result := range response.LSInsertSearchResult {
			userID := result.GetFBID()
			canMessage := result.CanViewerMessage || (result.OtherUserId != 0 && result.BlockedByViewerStatus == 0)
			if userID == 0 || !result.ThreadType.IsOneToOne() || !canMessage || seen[userID] {
				continue
			}
			seen[userID] = true
			results = append(results, map[string]any{"userID": strconv.FormatInt(userID, 10), "title": result.DisplayName, "avatarURL": result.ProfilePicUrl})
		}
		writeJSON(w, results)
	})
}

func registerOpenChatRoute(mux *http.ServeMux, state *messengerRuntime, db *sql.DB) {
	mux.HandleFunc("POST /v1/chats", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			UserID string `json:"userID"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil || command.UserID == "" {
			http.Error(w, "userID is required", http.StatusBadRequest)
			return
		}
		userID, err := strconv.ParseInt(command.UserID, 10, 64)
		if err != nil || userID <= 0 {
			http.Error(w, "invalid user ID", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status := state.client, state.status
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		response, err := client.ExecuteTasks(ctx, &socket.CreateThreadTask{ThreadFBID: userID, SyncGroup: 1})
		if err != nil {
			http.Error(w, "Messenger could not open this conversation", http.StatusBadGateway)
			return
		}
		if err := persistTable(ctx, db, response, state.events); err != nil {
			http.Error(w, "conversation opened but local state could not be updated", http.StatusInternalServerError)
			return
		}
		threadID := userID
		if len(response.LSUpdateOrInsertThread) > 0 {
			threadID = response.LSUpdateOrInsertThread[len(response.LSUpdateOrInsertThread)-1].ThreadKey
		} else if len(response.LSDeleteThenInsertThread) > 0 {
			threadID = response.LSDeleteThenInsertThread[len(response.LSDeleteThenInsertThread)-1].ThreadKey
		}
		resolvedID := strconv.FormatInt(threadID, 10)
		if exists, _ := schema.TableExists(ctx, db, "hybrid_thread_mappings"); exists {
			var waID string
			if err := db.QueryRowContext(ctx, `SELECT wa_thread_jid FROM hybrid_thread_mappings WHERE fb_thread_key=? LIMIT 1`, resolvedID).Scan(&waID); err == nil && waID != "" {
				resolvedID = waID
			}
		}
		writeJSON(w, map[string]string{"threadID": resolvedID})
	})
}

func registerThreadHistoryRoute(mux *http.ServeMux, state *messengerRuntime, db *sql.DB) {
	mux.HandleFunc("POST /v1/threads/{threadID}/history", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			BeforeMessageID string `json:"beforeMessageID"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil {
			http.Error(w, "invalid history request", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status, userID := state.client, state.status, state.userID
		state.mu.RUnlock()
		if client == nil || status != "connected" || userID <= 0 {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		threadIDStr := r.PathValue("threadID")
		threadID, err := strconv.ParseInt(threadIDStr, 10, 64)
		if err != nil || threadID <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		var timestamp int64
		if command.BeforeMessageID != "" {
			if err := db.QueryRowContext(r.Context(), `SELECT timestamp FROM messages WHERE id=? AND thread_id=?`, command.BeforeMessageID, threadIDStr).Scan(&timestamp); err != nil {
				http.Error(w, "history anchor is unavailable", http.StatusNotFound)
				return
			}
		}

		ctx, cancel := context.WithTimeout(r.Context(), 35*time.Second)
		defer cancel()

		res := ensureThreadHistoryFetch(ctx, state, db, threadIDStr, command.BeforeMessageID, timestamp)
		if res.err != nil {
			http.Error(w, "Messenger history fetch failed", http.StatusBadGateway)
			return
		}
		if res.restoreRequired {
			writeJSON(w, map[string]any{"state": "restore_required", "historyState": "restore_required", "hasMoreBefore": false, "messagesFetched": 0})
			return
		}
		availability, err := msgstore.ReadMessageHistoryAvailability(r.Context(), db, threadIDStr)
		if err != nil {
			http.Error(w, "history loaded but status could not be read", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]any{"state": "loaded", "historyState": availability.State, "hasMoreBefore": availability.HasMoreBefore, "messagesFetched": res.messageCount})
	})
}

func registerThreadMuteRoute(mux *http.ServeMux, state *messengerRuntime, db *sql.DB) {
	mux.HandleFunc("POST /v1/threads/{threadID}/mute", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			Muted bool `json:"muted"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil {
			http.Error(w, "invalid mute request", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status := state.client, state.status
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		threadID, err := strconv.ParseInt(r.PathValue("threadID"), 10, 64)
		if err != nil || threadID <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		muteUntil := int64(0)
		if command.Muted {
			muteUntil = time.Now().AddDate(100, 0, 0).UnixMilli()
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		upstreamKey := resolveLightspeedThreadKey(ctx, db, r.PathValue("threadID"), threadID)
		response, err := client.ExecuteTasks(ctx, &socket.MuteThreadTask{ThreadKey: upstreamKey, MailboxType: 0, MuteExpireTimeMS: muteUntil, SyncGroup: 1})
		if err != nil {
			http.Error(w, "Messenger mute update failed", http.StatusBadGateway)
			return
		}
		if err := persistTable(ctx, db, response, state.events); err != nil {
			http.Error(w, "mute update sent but local state could not be updated", http.StatusInternalServerError)
			return
		}
		if err := persistLocalMuteState(ctx, db, state.events, r.PathValue("threadID"), command.Muted); err != nil {
			http.Error(w, "mute update was sent but local mute state could not be saved", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]bool{"muted": command.Muted})
	})
}
