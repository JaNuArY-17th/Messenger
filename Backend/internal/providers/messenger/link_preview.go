package messenger

import (
	"context"
	"database/sql"
	"messenger-native/backend/internal/domain"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"net/url"
	"strconv"
	"strings"
	"time"
)

func validPreviewURL(raw string) bool {
	u, err := url.Parse(strings.TrimSpace(raw))
	return err == nil && (u.Scheme == "https" || u.Scheme == "http") && u.Hostname() != "" && u.User == nil
}

// A link can already have an attachment while its XMA metadata is still missing.
func incompleteLinkPreview(attachments []map[string]any) bool {
	for _, attachment := range attachments {
		if attachment["kind"] != "link" {
			continue
		}
		raw, _ := attachment["url"].(string)
		if !validPreviewURL(raw) {
			continue
		}
		title, _ := attachment["title"].(string)
		preview, _ := attachment["previewURL"].(string)
		parsed, _ := url.Parse(raw)
		title = strings.TrimSpace(title)
		if preview == "" && (title == "" || title == raw || title == parsed.Hostname() || title == "...") {
			return true
		}
	}
	return false
}

// Refresh only when the cached message is at least as recent as the server's
// thread snapshot. Older history pages must never replace a newer snippet.
func refreshThreadSnippet(ctx context.Context, tx *sql.Tx, threadID string) error {
	var body, title, kind string
	var timestamp int64
	var unsent int
	if !schema.TxTableExists(ctx, tx, "messages") {
		return nil
	}
	unsentSelect := "0"
	if schema.TxColumnExists(ctx, tx, "messages", "unsent") {
		unsentSelect = "COALESCE(m.unsent, 0)"
	}
	titleQuery, kindQuery := "''", "''"
	if schema.TxTableExists(ctx, tx, "message_attachments") && schema.TxColumnExists(ctx, tx, "message_attachments", "attachment_kind") {
		titleQuery = "COALESCE((SELECT a.filename FROM message_attachments a WHERE a.message_id=m.id ORDER BY CASE WHEN a.attachment_kind='link' THEN 0 ELSE 1 END, a.attachment_id LIMIT 1),'')"
		kindQuery = "COALESCE((SELECT a.attachment_kind FROM message_attachments a WHERE a.message_id=m.id ORDER BY CASE WHEN a.attachment_kind='link' THEN 0 ELSE 1 END, a.attachment_id LIMIT 1),'')"
	}
	err := tx.QueryRowContext(ctx, "SELECT m.body, m.timestamp, "+unsentSelect+", "+titleQuery+", "+kindQuery+
		" FROM messages m WHERE m.thread_id=? ORDER BY m.timestamp DESC, m.id DESC LIMIT 1", threadID).Scan(&body, &timestamp, &unsent, &title, &kind)
	if err == sql.ErrNoRows {
		return nil
	}
	if err != nil {
		return err
	}
	var snippet string
	if unsent != 0 {
		snippet = "[Message unsent]"
	} else {
		snippet, _, _ = domain.InferMessagePreview(body, kind, title)
		if (strings.TrimSpace(body) == "" || strings.TrimSpace(body) == "...") && kind == "link" && strings.TrimSpace(title) != "" {
			snippet = strings.TrimSpace(title)
		}
	}
	if snippet == "" {
		return nil
	}
	_, err = tx.ExecContext(ctx, `UPDATE threads SET snippet=?, updated_at=MAX(updated_at,?) WHERE id=? AND (updated_at<=? OR (? >= 1000000000000 AND ?/1000 >= updated_at/1000))`, snippet, timestamp, threadID, timestamp, timestamp, timestamp)
	return err
}

// Refresh a small latest page for legacy placeholders when a conversation is
// opened. The recovery leaves the historical pagination cursor untouched.
func scheduleLinkPreviewRecovery(state *messengerRuntime, threadID string) {
	if state == nil || state.db == nil {
		return
	}
	state.mu.RLock()
	client, userID, status := state.client, state.userID, state.status
	state.mu.RUnlock()
	if client == nil || userID <= 0 || status != "connected" {
		return
	}
	key := strconv.FormatInt(userID, 10) + ":" + threadID
	state.previewRecoveryMu.Lock()
	if state.previewRecovery == nil {
		state.previewRecovery = make(map[string]time.Time)
	}
	if last, ok := state.previewRecovery[key]; ok && time.Since(last) < 10*time.Minute {
		state.previewRecoveryMu.Unlock()
		return
	}
	if len(state.previewRecovery) >= 512 {
		for k, t := range state.previewRecovery {
			if time.Since(t) >= 10*time.Minute {
				delete(state.previewRecovery, k)
			}
		}
		if len(state.previewRecovery) >= 512 {
			state.previewRecoveryMu.Unlock()
			return
		}
	}
	state.previewRecovery[key] = time.Now()
	state.previewRecoveryMu.Unlock()
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		var encrypted, group bool
		if err := state.db.QueryRowContext(ctx, `SELECT is_e2ee, is_group FROM threads WHERE id=?`, threadID).Scan(&encrypted, &group); err != nil {
			return
		}
		if encrypted {
			state.historyMu.Lock()
			device, err := readHistoryDevice(ctx, state.db, userID)
			state.historyMu.Unlock()
			if err != nil || device == nil || device.ID == "" {
				return
			}
			page, err := fetchArchiveMessagesWithHybridFallback(ctx, state.db, client, device, threadID, time.Now().Add(time.Minute).UnixMilli(), defaultArchivePageSize)
			if err != nil || page == nil {
				return
			}
			if page.Epochs != nil {
				device, err = device.WithEpochs(page.Epochs)
				if err != nil {
					return
				}
			}
			messages := page.Decrypt(ctx, device, threadID, userID, group)
			state.mu.RLock()
			same := state.client == client && state.userID == userID
			state.mu.RUnlock()
			if !same {
				return
			}
			_ = persistEncryptedHistoryPage(ctx, state.db, userID, threadID, messages, device, "", encryptedBackfillCursor{}, state.events)
			return
		}
		threadKey, err := strconv.ParseInt(threadID, 10, 64)
		if err != nil || threadKey <= 0 {
			return
		}
		response, err := client.ExecuteTasks(ctx, buildLightspeedHistoryTask(client, threadKey, 0, ""))
		if err != nil || response == nil {
			return
		}
		state.clientEventMu.Lock()
		defer state.clientEventMu.Unlock()
		state.mu.RLock()
		same := state.client == client && state.userID == userID
		state.mu.RUnlock()
		if !same {
			return
		}
		_ = persistTableWithOptions(ctx, state.db, response, nil, persistTableOptions{preserveExistingTheme: true}, state.events)
	}()
}
