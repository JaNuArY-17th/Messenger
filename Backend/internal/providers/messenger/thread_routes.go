package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	msgstore "messenger-native/backend/internal/providers/messenger/storage/messages"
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
		writeJSON(w, map[string]string{"threadID": strconv.FormatInt(threadID, 10)})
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
		var isE2EE, isGroup bool
		_ = db.QueryRowContext(r.Context(), `SELECT is_e2ee, is_group FROM threads WHERE id=?`, threadIDStr).Scan(&isE2EE, &isGroup)
		var openThreadIDStr string
		if hasCutovers, tblErr := msgstore.TableExistsInDB(r.Context(), db, "thread_cutovers"); tblErr == nil && hasCutovers {
			_ = db.QueryRowContext(r.Context(), `SELECT open_thread_id FROM thread_cutovers WHERE e2ee_thread_id=?`, threadIDStr).Scan(&openThreadIDStr)
		}
		openThreadKey, _ := strconv.ParseInt(openThreadIDStr, 10, 64)

		ctx, cancel := context.WithTimeout(r.Context(), 35*time.Second)
		defer cancel()

		messageCount := 0
		if isE2EE {
			state.historyMu.Lock()
			device, devErr := readHistoryDevice(ctx, db, userID)
			state.historyMu.Unlock()
			if devErr != nil {
				http.Error(w, "encrypted history state unavailable", http.StatusInternalServerError)
				return
			}
			if device == nil || device.ID == "" {
				if openThreadKey > 0 {
					var exhausted bool
					messageCount, exhausted, err = executeLightspeedHistoryFetch(ctx, state, client, openThreadKey, timestamp, command.BeforeMessageID, threadID)
					if err != nil {
						http.Error(w, "Messenger history fetch failed", http.StatusBadGateway)
						return
					}
					if exhausted {
						_, _ = db.ExecContext(ctx, `INSERT INTO thread_message_ranges (thread_id, has_more_before, updated_at) VALUES (?, 0, ?) ON CONFLICT(thread_id) DO UPDATE SET has_more_before=0, updated_at=excluded.updated_at`, threadIDStr, time.Now().UnixMilli())
					}
				} else {
					writeJSON(w, map[string]any{"state": "restore_required", "historyState": "restore_required", "hasMoreBefore": false, "messagesFetched": 0})
					return
				}
			} else {
				var cursor encryptedBackfillCursor
				var rawCursor string
				_ = db.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key=?`, encryptedBackfillStateKey(userID, threadIDStr)).Scan(&rawCursor)
				if rawCursor != "" {
					_ = json.Unmarshal([]byte(rawCursor), &cursor)
				}
				hasMoreEncrypted := !cursor.Complete
				if hasMoreEncrypted || (command.BeforeMessageID == "" && messageCount == 0) {
					var fetchErr error
					messageCount, hasMoreEncrypted, fetchErr = fetchEncryptedThreadPage(ctx, state, client, userID, threadIDStr, isGroup, timestamp, scrollArchivePageSize)
					if fetchErr != nil {
						http.Error(w, "Encrypted Messenger history fetch failed", http.StatusBadGateway)
						return
					}
				}
				if !hasMoreEncrypted && messageCount == 0 && openThreadKey > 0 {
					var exhausted bool
					messageCount, exhausted, err = executeLightspeedHistoryFetch(ctx, state, client, openThreadKey, timestamp, command.BeforeMessageID, threadID)
					if err != nil {
						http.Error(w, "Messenger history fetch failed", http.StatusBadGateway)
						return
					}
					if exhausted {
						_, _ = db.ExecContext(ctx, `INSERT INTO thread_message_ranges (thread_id, has_more_before, updated_at) VALUES (?, 0, ?) ON CONFLICT(thread_id) DO UPDATE SET has_more_before=0, updated_at=excluded.updated_at`, threadIDStr, time.Now().UnixMilli())
					}
				}
			}
		} else {
			var exhausted bool
			messageCount, exhausted, err = executeLightspeedHistoryFetch(ctx, state, client, threadID, timestamp, command.BeforeMessageID, 0)
			if err != nil {
				http.Error(w, "Messenger history fetch failed", http.StatusBadGateway)
				return
			}
			if exhausted {
				if _, err := db.ExecContext(r.Context(), `INSERT INTO thread_message_ranges (thread_id, has_more_before, updated_at) VALUES (?, 0, ?) ON CONFLICT(thread_id) DO UPDATE SET has_more_before=0, updated_at=excluded.updated_at`, threadIDStr, time.Now().UnixMilli()); err != nil {
					http.Error(w, "history was empty but its boundary could not be saved", http.StatusInternalServerError)
					return
				}
			}
		}
		availability, err := msgstore.ReadMessageHistoryAvailability(r.Context(), db, threadIDStr)
		if err != nil {
			http.Error(w, "history loaded but status could not be read", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]any{"state": "loaded", "historyState": availability.State, "hasMoreBefore": availability.HasMoreBefore, "messagesFetched": messageCount})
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
		response, err := client.ExecuteTasks(ctx, &socket.MuteThreadTask{ThreadKey: threadID, MailboxType: 0, MuteExpireTimeMS: muteUntil, SyncGroup: 1})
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
