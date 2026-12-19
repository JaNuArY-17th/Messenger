package messenger

import (
	"context"
	"encoding/json"
	"net/http"
	"strconv"
	"strings"
	"time"
	"unicode"
)

// The pinned mautrix-meta version does not define this task. Label and queue
// match the task documented in https://github.com/mewisme/meta-extra/blob/v0.260910.0/pkg/messagix/socket/threads.go#L339-L346
type setThreadEmojiTask struct {
	ThreadKey   string `json:"thread_key"`
	CustomEmoji string `json:"custom_emoji"`
	SyncGroup   int64  `json:"sync_group"`
}

func (*setThreadEmojiTask) GetLabel() string        { return "53" }
func (t *setThreadEmojiTask) Create() (any, string) { return t, "thread_custom_emoji" }

func validThreadEmoji(value string) bool {
	if value == "" || len(value) > 64 {
		return false
	}
	hasSymbol := false
	for _, r := range value {
		if unicode.IsSpace(r) || unicode.IsControl(r) {
			return false
		}
		if unicode.Is(unicode.So, r) || r == '\u20e3' {
			hasSymbol = true
		}
	}
	return hasSymbol
}

func registerSetThreadEmojiRoute(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("PUT /v1/threads/{threadID}/emoji", func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("threadID")
		key, err := strconv.ParseInt(id, 10, 64)
		var command struct {
			Emoji string `json:"emoji"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 1024)
		if err != nil || key <= 0 || json.NewDecoder(r.Body).Decode(&command) != nil {
			http.Error(w, "invalid thread or emoji", http.StatusBadRequest)
			return
		}
		command.Emoji = strings.TrimSpace(command.Emoji)
		if !validThreadEmoji(command.Emoji) {
			http.Error(w, "invalid emoji", http.StatusBadRequest)
			return
		}
		var exists int
		if err := state.db.QueryRowContext(r.Context(), "SELECT 1 FROM threads WHERE id=?", id).Scan(&exists); err != nil {
			http.Error(w, "thread unavailable", http.StatusNotFound)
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
		// Hybrid chats may use a WhatsApp ID locally and a Facebook thread key upstream.
		if mapped, _ := threadMappingExists(ctx, state, id); mapped != "" {
			if parsed, err := strconv.ParseInt(mapped, 10, 64); err == nil && parsed > 0 {
				key = parsed
			}
		}
		response, err := executor.ExecuteTasks(ctx, &setThreadEmojiTask{ThreadKey: strconv.FormatInt(key, 10), CustomEmoji: command.Emoji, SyncGroup: 1})
		if err != nil || (response != nil && len(response.LSHandleFailedTask) > 0) {
			http.Error(w, "thread emoji update failed", http.StatusBadGateway)
			return
		}
		state.clientEventMu.Lock()
		defer state.clientEventMu.Unlock()
		state.mu.RLock()
		current := state.client == client
		state.mu.RUnlock()
		if !current {
			http.Error(w, "account changed", http.StatusConflict)
			return
		}
		if response != nil {
			if err := persistTableWithRemap(ctx, state.db, response, state.backfill.snapshotRemap(), state.events); err != nil {
				http.Error(w, "emoji sent but local update failed", http.StatusInternalServerError)
				return
			}
		}
		tx, err := state.db.BeginTx(ctx, nil)
		if err != nil {
			http.Error(w, "local update failed", http.StatusInternalServerError)
			return
		}
		defer tx.Rollback()
		if _, err = tx.ExecContext(ctx, `UPDATE threads SET custom_emoji_image_url=CASE WHEN custom_emoji=? THEN custom_emoji_image_url ELSE '' END, custom_emoji=? WHERE id=?`, command.Emoji, command.Emoji, id); err == nil {
			_, err = tx.ExecContext(ctx, "INSERT INTO sync_events(thread_id) VALUES (?)", id)
		}
		if err != nil || tx.Commit() != nil {
			http.Error(w, "emoji sent but local update failed", http.StatusInternalServerError)
			return
		}
		if state.events != nil {
			state.events.Notify()
		}
		writeJSON(w, map[string]string{"state": "updated", "emoji": command.Emoji})
	})
}

func threadMappingExists(ctx context.Context, state *messengerRuntime, id string) (string, error) {
	// The mapping table is optional in older databases.
	var key string
	if err := state.db.QueryRowContext(ctx, "SELECT fb_thread_key FROM hybrid_thread_mappings WHERE wa_thread_jid=?", id).Scan(&key); err != nil {
		return "", err
	}
	return key, nil
}

var _ interface {
	GetLabel() string
	Create() (any, string)
} = (*setThreadEmojiTask)(nil)
