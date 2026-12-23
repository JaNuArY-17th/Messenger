package messenger

import (
	"context"
	"net/http"
	"strconv"
	"time"

	"messenger-native/backend/internal/providers/messenger/storage/schema"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
)

// Refresh older cached threads on selection, including those stored before
// custom emoji was added to the local schema.
func registerThreadEmojiRoute(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("POST /v1/threads/{threadID}/emoji/refresh", func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("threadID")
		key, err := strconv.ParseInt(id, 10, 64)
		if err != nil || key <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		var emoji, imageURL string
		if err := state.db.QueryRowContext(r.Context(), `SELECT custom_emoji, custom_emoji_image_url FROM threads WHERE id=?`, id).Scan(&emoji, &imageURL); err != nil {
			http.Error(w, "thread unavailable", http.StatusNotFound)
			return
		}
		state.mu.RLock()
		client, status := state.client, state.status
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		originalKey := key
		remap := state.backfill.snapshotRemap()
		for fb, wa := range remap {
			if wa == key {
				key = fb
				break
			}
		}
		// The in-memory remap may be empty after a restart.
		if key == originalKey {
			if exists, _ := schema.TableExists(r.Context(), state.db, "hybrid_thread_mappings"); exists {
				var fbID string
				if err := state.db.QueryRowContext(r.Context(), `SELECT fb_thread_key FROM hybrid_thread_mappings WHERE wa_thread_jid=?`, id).Scan(&fbID); err == nil {
					if fbKey, err := strconv.ParseInt(fbID, 10, 64); err == nil && fbKey > 0 {
						key = fbKey
					}
				}
			}
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		batch, err := client.ExecuteTasks(ctx, &socket.FetchAdditionalThreadData{ThreadKey: key})
		if err != nil {
			http.Error(w, "thread emoji refresh failed", http.StatusBadGateway)
			return
		}
		state.clientEventMu.Lock()
		state.mu.RLock()
		current := state.client == client
		state.mu.RUnlock()
		if !current {
			state.clientEventMu.Unlock()
			http.Error(w, "account changed", http.StatusConflict)
			return
		}
		if err := persistTableWithRemap(ctx, state.db, batch, remap, state.events); err != nil {
			state.clientEventMu.Unlock()
			http.Error(w, "thread emoji update failed", http.StatusInternalServerError)
			return
		}
		state.clientEventMu.Unlock()
		theme := readThemeResponse(ctx, state.db, id)
		if theme == nil {
			if hasCutovers, _ := schema.TableExists(ctx, state.db, "thread_cutovers"); hasCutovers {
				var openID string
				if err := state.db.QueryRowContext(ctx, `SELECT open_thread_id FROM thread_cutovers WHERE e2ee_thread_id=? LIMIT 1`, id).Scan(&openID); err == nil {
					if openKey, err := strconv.ParseInt(openID, 10, 64); err == nil && openKey > 0 && openKey != key {
						if openBatch, fetchErr := client.ExecuteTasks(ctx, &socket.FetchAdditionalThreadData{ThreadKey: openKey}); fetchErr == nil && openBatch != nil {
							state.clientEventMu.Lock()
							state.mu.RLock()
							stillCurrent := state.client == client
							state.mu.RUnlock()
							if stillCurrent {
								_ = persistTableWithRemap(ctx, state.db, openBatch, remap, state.events)
							}
							state.clientEventMu.Unlock()
							theme = readThemeResponse(ctx, state.db, id)
						}
					}
				}
			}
		}
		if err := state.db.QueryRowContext(ctx, `SELECT custom_emoji, custom_emoji_image_url FROM threads WHERE id=?`, id).Scan(&emoji, &imageURL); err != nil {
			http.Error(w, "thread unavailable", http.StatusNotFound)
			return
		}
		resp := map[string]any{"customEmoji": emoji, "customEmojiImageURL": imageURL}
		if theme != nil {
			resp["theme"] = theme
		}
		writeJSON(w, resp)
	})
}
