package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	msgstore "messenger-native/backend/internal/providers/messenger/storage/messages"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/securehistory"
)

const defaultArchivePageSize = 50
const scrollArchivePageSize = 60

func fetchArchiveMessagesWithHybridFallback(ctx context.Context, db *sql.DB, client *messagix.Client, device *securehistory.Device, threadID string, before int64, count int) (*securehistory.MessageRange, error) {
	shClient := client.GetSecureHistoryClient()
	page, err := shClient.FetchMessages(ctx, device, threadID, true, before, count)
	if err == nil {
		return page, nil
	}
	isRetryable := strings.Contains(err.Error(), "archive thread was not found") || strings.Contains(err.Error(), "archive server rejected the range request")
	if isRetryable && db != nil {
		if hasHybrid, tblErr := msgstore.TableExistsInDB(ctx, db, "hybrid_thread_mappings"); tblErr == nil && hasHybrid {
			var altID string
			_ = db.QueryRowContext(ctx, `SELECT fb_thread_key FROM hybrid_thread_mappings WHERE wa_thread_jid=? LIMIT 1`, threadID).Scan(&altID)
			if altID == "" {
				_ = db.QueryRowContext(ctx, `SELECT wa_thread_jid FROM hybrid_thread_mappings WHERE fb_thread_key=? LIMIT 1`, threadID).Scan(&altID)
			}
			if altID != "" && altID != threadID {
				if altPage, altErr := shClient.FetchMessages(ctx, device, altID, true, before, count); altErr == nil {
					return altPage, nil
				}
			}
		}
	}
	if strings.Contains(err.Error(), "archive server rejected the range request") {
		if detail := inspectArchiveRangeException(ctx, shClient, device, threadID, before, count); detail != "" {
			return nil, fmt.Errorf("archive server rejected the range request (%s)", detail)
		}
	}
	return nil, err
}

func inspectArchiveRangeException(ctx context.Context, shClient *securehistory.Client, device *securehistory.Device, threadID string, timestampMS int64, count int) string {
	if shClient == nil || shClient.HTTP == nil || device == nil || shClient.AppID == "" {
		return ""
	}
	threadKey, err := strconv.ParseInt(threadID, 10, 64)
	if err != nil || threadKey <= 0 {
		return ""
	}
	epochs := make([]string, 0, len(device.Epochs))
	for id := range device.Epochs {
		epochs = append(epochs, id)
	}
	sort.Strings(epochs)
	payload, err := json.Marshal(map[string]any{
		"restore_context": map[string]any{
			"act_thread_id":      threadID,
			"site":               "www",
			"source":             -1,
			"tam_thread_subtype": 0,
		},
		"success": map[string]any{
			"device_context": map[string]any{
				"device_id":                device.ID,
				"locally_available_epochs": epochs,
				"raw_tokens": map[string]any{
					"mailbox_root_key":       device.MailboxRootKey,
					"ocmf_client_state_blob": device.OCMFClientState,
				},
			},
			"direction":           1,
			"query_num_messages":  count,
			"reference_timestamp": strconv.FormatInt(timestampMS, 10),
			"server_thread_key":   threadKey,
			"source":              -1,
		},
	})
	if err != nil {
		return ""
	}
	resp, body, reqErr := shClient.HTTP.MakeGraphQLRequest(ctx, "EBMessageRangeQueryForThreadsQuery", map[string]any{
		"app_id":                  shClient.AppID,
		"includeAttachmentData":   true,
		"restore_payload_strings": []string{string(payload)},
		"restore_type":            "RANGE_QUERY_RESTORE",
	})
	if reqErr != nil {
		return fmt.Sprintf("graphql_err=%v", reqErr)
	}
	if resp != nil && resp.StatusCode != http.StatusOK {
		return fmt.Sprintf("http_status=%d", resp.StatusCode)
	}
	return parseArchiveRangeException(body)
}

func clearHistoryAndBackfillState(ctx context.Context, db *sql.DB) error {
	if db == nil {
		return nil
	}
	_, err := db.ExecContext(ctx, `DELETE FROM backend_meta WHERE key LIKE 'history_device_%' OR key LIKE 'encrypted_backfill_%' OR key LIKE 'thread_backfill_%'`)
	return err
}

func parseArchiveRangeException(body []byte) string {
	var parsed struct {
		Errors []struct {
			Message string `json:"message"`
			Code    int    `json:"code"`
		} `json:"errors"`
		Data struct {
			Viewer struct {
				Backup struct {
					Mailbox struct {
						Ranges []struct {
							Exception     *string `json:"exception_string"`
							ThreadMissing bool    `json:"thread_not_found"`
							DeleteMailbox bool    `json:"should_delete_mailbox"`
						} `json:"messages_from_selected_threads"`
					} `json:"mailbox"`
				} `json:"encrypted_backup"`
			} `json:"viewer"`
		} `json:"data"`
	}
	if json.Unmarshal(body, &parsed) != nil {
		return ""
	}
	if len(parsed.Data.Viewer.Backup.Mailbox.Ranges) > 0 {
		r := parsed.Data.Viewer.Backup.Mailbox.Ranges[0]
		if r.Exception != nil && strings.TrimSpace(*r.Exception) != "" {
			return strings.TrimSpace(*r.Exception)
		}
		if r.DeleteMailbox {
			return "should_delete_mailbox=true"
		}
		if r.ThreadMissing {
			return "thread_not_found=true"
		}
	}
	if len(parsed.Errors) > 0 && strings.TrimSpace(parsed.Errors[0].Message) != "" {
		return fmt.Sprintf("gql_error=%s (code=%d)", strings.TrimSpace(parsed.Errors[0].Message), parsed.Errors[0].Code)
	}
	return ""
}

// fetchEncryptedThreadPage fetches a single E2EE archive page on demand or during backfill.
func fetchEncryptedThreadPage(ctx context.Context, state *messengerRuntime, client *messagix.Client, userID int64, threadID string, isGroup bool, beforeOverride int64, count int) (int, bool, error) {
	state.historyMu.Lock()
	device, err := readHistoryDevice(ctx, state.db, userID)
	state.historyMu.Unlock()
	if err != nil || device == nil || device.ID == "" {
		return 0, false, errors.New("encrypted history device is not enrolled")
	}
	key := encryptedBackfillStateKey(userID, threadID)
	var cursor encryptedBackfillCursor
	var rawCursor string
	_ = state.db.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key=?`, key).Scan(&rawCursor)
	if rawCursor != "" {
		_ = json.Unmarshal([]byte(rawCursor), &cursor)
	}
	before := beforeOverride
	if before <= 0 {
		if cursor.Complete && cursor.Before > 0 {
			return 0, false, nil
		}
		before = cursor.Before
	}
	if before <= 0 {
		before = time.Now().Add(time.Minute).UnixMilli()
	}

	page, err := fetchArchiveMessagesWithHybridFallback(ctx, state.db, client, device, threadID, before, count)
	if err != nil {
		if strings.Contains(err.Error(), "archive thread was not found") {
			encodedCursor, _ := json.Marshal(encryptedBackfillCursor{Before: before, Complete: true})
			_, _ = state.db.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value`, key, string(encodedCursor))
			return 0, false, nil
		}
		return 0, false, err
	}
	if page == nil {
		return 0, false, errors.New("encrypted history returned an empty page")
	}
	if page.Epochs != nil {
		updated, err := device.WithEpochs(page.Epochs)
		if err != nil {
			return 0, false, err
		}
		device = updated
	}
	decrypted := page.Decrypt(ctx, device, threadID, userID, isGroup)
	expected := expectedEncryptedHistoryMessageCount(page.Messages)
	if len(decrypted) < expected {
		return 0, false, fmt.Errorf("encrypted history incomplete: decrypted %d of %d entries", len(decrypted), expected)
	}
	next, complete, err := encryptedHistoryNextCursor(page.Range, before)
	if err != nil {
		return 0, false, err
	}
	if err := persistEncryptedHistoryPage(ctx, state.db, userID, threadID, decrypted, device, key, encryptedBackfillCursor{Before: next, Complete: complete}, state.events); err != nil {
		return 0, false, err
	}
	if len(decrypted) > 0 {
		go hydrateMissingContactsAsync(state)
	}
	return len(decrypted), !complete, nil
}

func backfillEncryptedThread(ctx context.Context, state *messengerRuntime, client *messagix.Client, userID int64, device *securehistory.Device, threadID string, isGroup bool) error {
	key := encryptedBackfillStateKey(userID, threadID)
	var rawCursor string
	_ = state.db.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key=?`, key).Scan(&rawCursor)
	var cursor encryptedBackfillCursor
	if rawCursor != "" {
		if err := json.Unmarshal([]byte(rawCursor), &cursor); err == nil && cursor.Complete {
			return nil
		}
	}
	before := cursor.Before
	if before <= 0 {
		before = time.Now().Add(time.Minute).UnixMilli()
	}
	for {
		page, err := fetchArchiveMessagesWithHybridFallback(ctx, state.db, client, device, threadID, before, defaultArchivePageSize)
		if err != nil {
			if strings.Contains(err.Error(), "archive thread was not found") {
				encodedCursor, _ := json.Marshal(encryptedBackfillCursor{Before: before, Complete: true})
				_, _ = state.db.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value`, key, string(encodedCursor))
				return nil
			}
			return err
		}
		if page == nil {
			return errors.New("encrypted history returned an empty page")
		}
		if page.Epochs != nil {
			updated, err := device.WithEpochs(page.Epochs)
			if err != nil {
				return err
			}
			device = updated
		}
		decrypted := page.Decrypt(ctx, device, threadID, userID, isGroup)
		expected := expectedEncryptedHistoryMessageCount(page.Messages)
		if len(decrypted) < expected {
			return fmt.Errorf("encrypted history incomplete: decrypted %d of %d entries", len(decrypted), expected)
		}
		next, complete, err := encryptedHistoryNextCursor(page.Range, before)
		if err != nil {
			return err
		}
		if err := persistEncryptedHistoryPage(ctx, state.db, userID, threadID, decrypted, device, key, encryptedBackfillCursor{Before: next, Complete: complete}, state.events); err != nil {
			return err
		}
		if complete {
			return nil
		}
		before = next
		select {
		case <-time.After(150 * time.Millisecond):
		case <-ctx.Done():
			return ctx.Err()
		}
	}
}

func expectedEncryptedHistoryMessageCount(messages []*securehistory.ArchiveMessage) int {
	count := 0
	for _, message := range messages {
		if message == nil {
			continue
		}
		ignored := false
		if message.Protobufs != nil {
			for _, tag := range message.Protobufs.Tags {
				if tag == "EB_VISIBILITY_METADATA" {
					ignored = true
					break
				}
			}
		}
		if !ignored {
			count++
		}
	}
	return count
}

func encryptedHistoryNextCursor(rng *securehistory.MessageRangeInfo, before int64) (int64, bool, error) {
	if rng == nil || rng.HasMoreBefore == nil {
		return 0, false, errors.New("encrypted history page omitted its range cursor")
	}
	if rng.Before < 0 {
		return 0, false, errors.New("encrypted history cursor is negative")
	}
	if *rng.HasMoreBefore && rng.Before >= before {
		return 0, false, errors.New("encrypted history cursor did not move backwards")
	}
	return rng.Before, !*rng.HasMoreBefore, nil
}
