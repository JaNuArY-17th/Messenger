package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"mime"
	"net/http"
	"path"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/securehistory"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waArmadilloApplication"
	"go.mau.fi/whatsmeow/proto/waArmadilloBackupMessage"
	"go.mau.fi/whatsmeow/proto/waMsgApplication"
	"go.mau.fi/whatsmeow/store"
	waTypes "go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"google.golang.org/protobuf/proto"
)

type historyStatus struct {
	Available     bool   `json:"available"`
	Enrolled      bool   `json:"enrolled"`
	BackfillState string `json:"backfillState"`
	State         string `json:"state"`
}

func registerHistoryRoutes(mux *http.ServeMux, state *backendState) {
	mux.HandleFunc("GET /v1/history/status", func(w http.ResponseWriter, r *http.Request) {
		state.historyMu.Lock()
		defer state.historyMu.Unlock()
		client, userID, ok := connectedHistoryClient(state)
		if !ok {
			http.Error(w, "Messenger is not connected", http.StatusUnauthorized)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 45*time.Second)
		defer cancel()
		device, err := readHistoryDevice(ctx, state.db, userID)
		if err != nil {
			http.Error(w, "encrypted history state is unavailable", http.StatusInternalServerError)
			return
		}
		if device != nil && device.ID != "" {
			backfillState, err := encryptedBackfillState(ctx, state.db, userID)
			if err != nil {
				http.Error(w, "encrypted history progress is unavailable", http.StatusInternalServerError)
				return
			}
			writeJSON(w, historyStatus{Available: true, Enrolled: true, BackfillState: backfillState, State: "enrolled"})
			return
		}
		_, err = client.GetSecureHistoryClient().GetBackup(ctx)
		if errors.Is(err, securehistory.ErrNoPINBackup) {
			writeJSON(w, historyStatus{State: "unavailable"})
			return
		}
		if err != nil {
			http.Error(w, "encrypted history status is unavailable", http.StatusBadGateway)
			return
		}
		backfillState, err := encryptedBackfillState(ctx, state.db, userID)
		if err != nil {
			http.Error(w, "encrypted history progress is unavailable", http.StatusInternalServerError)
			return
		}
		writeJSON(w, historyStatus{Available: true, Enrolled: device != nil && device.ID != "", BackfillState: backfillState, State: historyDeviceState(device)})
	})

	mux.HandleFunc("POST /v1/history/restore", func(w http.ResponseWriter, r *http.Request) {
		var input struct {
			PIN          string `json:"pin"`
			RecoveryCode string `json:"recoveryCode"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
		if err := json.NewDecoder(r.Body).Decode(&input); err != nil {
			http.Error(w, "invalid restore request", http.StatusBadRequest)
			return
		}
		input.PIN = strings.TrimSpace(input.PIN)
		input.RecoveryCode = strings.ToUpper(strings.TrimSpace(input.RecoveryCode))
		if (input.PIN == "") == (input.RecoveryCode == "") {
			http.Error(w, "provide either a PIN or a recovery code", http.StatusBadRequest)
			return
		}
		if input.PIN != "" && (len(input.PIN) != 6 || !digitsOnly(input.PIN)) {
			http.Error(w, "PIN must contain exactly six digits", http.StatusBadRequest)
			return
		}
		if input.RecoveryCode != "" && len(input.RecoveryCode) != 40 {
			http.Error(w, "recovery code must contain 40 characters", http.StatusBadRequest)
			return
		}

		state.historyMu.Lock()
		defer state.historyMu.Unlock()
		client, userID, ok := connectedHistoryClient(state)
		if !ok {
			http.Error(w, "Messenger is not connected", http.StatusUnauthorized)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 90*time.Second)
		defer cancel()
		device, err := readHistoryDevice(ctx, state.db, userID)
		if err != nil {
			http.Error(w, "encrypted history state is unavailable", http.StatusInternalServerError)
			return
		}
		if device != nil && device.ID != "" {
			backfillState, _ := encryptedBackfillState(ctx, state.db, userID)
			writeJSON(w, historyStatus{Available: true, Enrolled: true, BackfillState: backfillState, State: "already_enrolled"})
			return
		}
		backup, err := client.GetSecureHistoryClient().GetBackup(ctx)
		if err != nil {
			writeHistoryStageError(w, "backup_load_failed", err)
			return
		}
		var recoveryCode []byte
		if input.PIN != "" {
			recovery, recoverErr := client.GetSecureHistoryClient().RecoverPIN(ctx, backup, []byte(input.PIN))
			if recoverErr != nil {
				writeHistoryRestoreError(w, recoverErr)
				return
			}
			recoveryCode = recovery.Code
		} else {
			recoveryCode = []byte(input.RecoveryCode)
		}

		historyClient := client.GetSecureHistoryClient()
		virtualDevice, err := historyClient.GetVirtualDevice(ctx, backup, userID, recoveryCode)
		if err != nil {
			writeHistoryRestoreError(w, err)
			return
		}
		epochs, err := virtualDevice.DeriveEpochs()
		if err != nil {
			writeHistoryStageError(w, "key_derivation_failed", err)
			return
		}
		waDevice, err := getOrRegisterE2EEDevice(ctx, state, client, userID)
		if err != nil {
			writeHistoryStageError(w, "device_registration_failed", err)
			return
		}
		enrollment, err := virtualDevice.PrepareDevice(backup.ID, historyClient.RegistrationID, waDevice.IdentityKey, epochs)
		if err != nil {
			writeHistoryStageError(w, "device_prepare_failed", err)
			return
		}
		enrolledDevice, err := historyClient.AddDevice(ctx, enrollment)
		if err != nil {
			writeHistoryRestoreError(w, err)
			return
		}
		if err := saveHistoryDevice(ctx, state.db, userID, enrolledDevice); err != nil {
			http.Error(w, "history device was enrolled but local state could not be saved", http.StatusInternalServerError)
			return
		}
		go runEncryptedHistoryBackfill(state, client, userID)
		writeJSON(w, historyStatus{Available: true, Enrolled: true, BackfillState: "pending", State: "enrolled"})
	})
}

func connectedHistoryClient(state *backendState) (*messagix.Client, int64, bool) {
	state.mu.RLock()
	defer state.mu.RUnlock()
	return state.client, state.userID, state.client != nil && state.status == "connected" && state.userID > 0
}

func readHistoryDevice(ctx context.Context, db *sql.DB, userID int64) (*securehistory.Device, error) {
	var raw string
	err := db.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key=?`, historyDeviceKey(userID)).Scan(&raw)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var device securehistory.Device
	if err := json.Unmarshal([]byte(raw), &device); err != nil {
		return nil, err
	}
	return &device, nil
}

func saveHistoryDevice(ctx context.Context, db *sql.DB, userID int64, device *securehistory.Device) error {
	encoded, err := json.Marshal(device)
	if err != nil {
		return err
	}
	_, err = db.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value`, historyDeviceKey(userID), string(encoded))
	return err
}

func historyDeviceKey(userID int64) string {
	return "secure_history_device:" + strconv.FormatInt(userID, 10)
}

func historyDeviceState(device *securehistory.Device) string {
	if device != nil && device.ID != "" {
		return "enrolled"
	}
	return "pin_required"
}

func encryptedBackfillState(ctx context.Context, db *sql.DB, userID int64) (string, error) {
	var total, complete, failed int
	if err := db.QueryRowContext(ctx, `SELECT COUNT(*) FROM threads WHERE is_e2ee=1`).Scan(&total); err != nil {
		return "unknown", err
	}
	if total == 0 {
		return "pending", nil
	}
	rows, err := db.QueryContext(ctx, `SELECT value FROM backend_meta WHERE key LIKE ?`, "secure_history_backfill:"+strconv.FormatInt(userID, 10)+":%")
	if err != nil {
		return "unknown", err
	}
	defer rows.Close()
	for rows.Next() {
		var raw string
		if err := rows.Scan(&raw); err != nil {
			return "unknown", err
		}
		var cursor encryptedBackfillCursor
		if json.Unmarshal([]byte(raw), &cursor) != nil {
			failed++
		} else if cursor.Complete {
			complete++
		}
	}
	if err := rows.Err(); err != nil {
		return "unknown", err
	}
	if failed > 0 {
		return "failed", nil
	}
	if complete >= total {
		return "complete", nil
	}
	return "running", nil
}

func digitsOnly(value string) bool {
	for _, char := range value {
		if char < '0' || char > '9' {
			return false
		}
	}
	return true
}

func writeHistoryStageError(w http.ResponseWriter, stage string, err error) {
	detail := ""
	switch {
	case errors.Is(err, context.DeadlineExceeded):
		detail = "timed_out"
	case errors.Is(err, securehistory.ErrNoPINBackup):
		detail = "no_backup"
	case err != nil && strings.Contains(err.Error(), "timed out"):
		detail = "timed_out"
	case err != nil:
		detail = strings.TrimSpace(err.Error())
		if len(detail) > 220 {
			detail = detail[:220]
		}
	}
	writeJSON(w, map[string]string{"state": stage, "error": detail})
}

func writeHistoryRestoreError(w http.ResponseWriter, err error) {
	var recoveryErr *securehistory.RecoveryError
	if errors.As(err, &recoveryErr) {
		writeJSON(w, map[string]any{"state": "invalid_pin", "error": recoveryErr.Code, "attemptsRemaining": recoveryErr.AttemptsRemaining})
		return
	}
	var enrollmentErr *securehistory.EnrollmentError
	if errors.As(err, &enrollmentErr) {
		writeJSON(w, map[string]string{"state": "enrollment_failed", "error": enrollmentErr.Code})
		return
	}
	if errors.Is(err, context.DeadlineExceeded) {
		writeJSON(w, map[string]string{"state": "restore_failed", "error": "timed_out"})
		return
	}
	writeJSON(w, map[string]string{"state": "restore_failed", "error": "Encrypted history restoration failed."})
}

func getOrRegisterE2EEDevice(ctx context.Context, state *backendState, client *messagix.Client, userID int64) (*store.Device, error) {
	key := "whatsmeow_device_id:" + strconv.FormatInt(userID, 10)
	var rawDeviceID string
	err := state.db.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key=?`, key).Scan(&rawDeviceID)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return nil, err
	}
	var device = state.waStore.NewDevice()
	if rawDeviceID != "" {
		parsedID, parseErr := strconv.ParseUint(rawDeviceID, 10, 16)
		if parseErr == nil {
			jid := waTypes.JID{User: strconv.FormatInt(userID, 10), Device: uint16(parsedID), Server: waTypes.MessengerServer}
			loaded, loadErr := state.waStore.GetDevice(ctx, jid)
			if loadErr != nil {
				return nil, fmt.Errorf("load_device: %w", loadErr)
			}
			if loaded != nil {
				device = loaded
				client.SetDevice(device)
				if err := ensureWhatsmeowConnected(ctx, state, client, userID); err != nil {
					return nil, fmt.Errorf("connect_e2ee: %w", err)
				}
				return device, nil
			}
		}
	}
	if client.MessengerLite != nil {
		if nativeSession := client.MessengerLite.GetNativeSession(); nativeSession != nil {
			device.FacebookUUID = nativeSession.DeviceID
		} else if suggested := client.MessengerLite.GetSuggestedDeviceID(); suggested != [16]byte{} {
			device.FacebookUUID = suggested
		}
	}
	client.SetDevice(device)
	if err := client.RegisterE2EE(ctx, userID); err != nil {
		return nil, fmt.Errorf("register_e2ee: %w", err)
	}
	if err := device.Save(ctx); err != nil {
		return nil, fmt.Errorf("save_device: %w", err)
	}
	jid := device.GetJID()
	if _, err := state.db.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value`, key, strconv.Itoa(int(jid.Device))); err != nil {
		return nil, fmt.Errorf("save_meta: %w", err)
	}
	if err := ensureWhatsmeowConnected(ctx, state, client, userID); err != nil {
		return nil, fmt.Errorf("connect_e2ee: %w", err)
	}
	return device, nil
}

func ensureWhatsmeowConnected(ctx context.Context, state *backendState, client *messagix.Client, userID int64) error {
	state.mu.RLock()
	currentClient, currentUserID := state.waClient, state.waClientUserID
	state.mu.RUnlock()
	if currentClient != nil && currentUserID == userID && currentClient.IsConnected() {
		return nil
	}
	if currentClient != nil {
		currentClient.Disconnect()
		state.mu.Lock()
		if state.waClient == currentClient {
			state.waClient = nil
			state.waClientUserID = 0
		}
		state.mu.Unlock()
	}
	e2eeClient, err := client.PrepareE2EEClient()
	if err != nil {
		return err
	}
	connected := make(chan struct{}, 1)
	e2eeClient.AddEventHandler(func(event any) {
		switch evt := event.(type) {
		case *events.Connected:
			select {
			case connected <- struct{}{}:
			default:
			}
		case *events.FBMessage:
			handleRealtimeE2EEMessage(state, userID, evt)
		}
	})
	if err := e2eeClient.Connect(); err != nil {
		return err
	}
	timer := time.NewTimer(30 * time.Second)
	defer timer.Stop()
	select {
	case <-connected:
	case <-ctx.Done():
		e2eeClient.Disconnect()
		return ctx.Err()
	case <-timer.C:
		e2eeClient.Disconnect()
		return errors.New("E2EE device connection timed out")
	}
	state.mu.Lock()
	if state.client != client || state.userID != userID {
		state.mu.Unlock()
		e2eeClient.Disconnect()
		return errors.New("Messenger account changed during E2EE device setup")
	}
	state.waClient = e2eeClient
	state.waClientUserID = userID
	state.mu.Unlock()
	return nil
}

func startEncryptedHistoryAndRealtime(state *backendState, client *messagix.Client, userID int64) {
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	state.historyMu.Lock()
	var rawDeviceID string
	_ = state.db.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key=?`, "whatsmeow_device_id:"+strconv.FormatInt(userID, 10)).Scan(&rawDeviceID)
	if rawDeviceID != "" {
		_, _ = getOrRegisterE2EEDevice(ctx, state, client, userID)
	}
	state.historyMu.Unlock()
	cancel()
	runEncryptedHistoryBackfill(state, client, userID)
}

func handleRealtimeE2EEMessage(state *backendState, userID int64, evt *events.FBMessage) {
	if evt == nil || evt.Info.ID == "" || evt.Info.Chat.User == "" {
		return
	}
	body := extractFBMessageBody(evt)
	if body == "" {
		return
	}
	threadID := evt.Info.Chat.User
	senderID := evt.Info.Sender.User
	if senderID == "" {
		senderID = strconv.FormatInt(userID, 10)
	}
	timestamp := evt.Info.Timestamp.UnixMilli()
	if timestamp <= 0 {
		timestamp = time.Now().UnixMilli()
	}
	outgoing := evt.Info.IsFromMe || senderID == strconv.FormatInt(userID, 10)

	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	tx, err := state.db.BeginTx(ctx, nil)
	if err != nil {
		return
	}
	defer tx.Rollback()
	var storedAccountID string
	if err := tx.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key='messenger_user_id'`).Scan(&storedAccountID); err != nil || storedAccountID != strconv.FormatInt(userID, 10) {
		return
	}
	isGroup := evt.Info.Chat.Server == waTypes.GroupServer
	if _, err := tx.ExecContext(ctx, `INSERT INTO threads (id, title, snippet, updated_at, unread, folder, last_read_at, is_group, is_e2ee) VALUES (?, '', ?, ?, ?, 'inbox', 0, ?, 1) ON CONFLICT(id) DO UPDATE SET snippet=CASE WHEN excluded.updated_at >= threads.updated_at OR threads.snippet='' THEN excluded.snippet ELSE threads.snippet END, updated_at=MAX(threads.updated_at, excluded.updated_at), unread=CASE WHEN excluded.unread=1 THEN 1 ELSE threads.unread END`, threadID, body, timestamp, !outgoing, isGroup); err != nil {
		return
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing) VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET sender_id=excluded.sender_id, body=CASE WHEN excluded.body='' THEN messages.body ELSE excluded.body END, timestamp=excluded.timestamp, outgoing=excluded.outgoing`, evt.Info.ID, threadID, senderID, body, timestamp, outgoing); err != nil {
		return
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID); err != nil {
		return
	}
	if _, err := tx.ExecContext(ctx, `DELETE FROM sync_events WHERE sequence <= COALESCE((SELECT MAX(sequence) - 10000 FROM sync_events), 0)`); err != nil {
		return
	}
	if err := tx.Commit(); err != nil {
		return
	}
	if state.events != nil {
		state.events.notify()
	}
}

func extractFBMessageBody(decoded *events.FBMessage) string {
	if decoded == nil {
		return ""
	}
	if content := decoded.GetConsumerApplication().GetPayload().GetContent(); content != nil {
		if text := strings.TrimSpace(content.GetMessageText().GetText()); text != "" {
			return text
		}
		if content.GetImageMessage() != nil || content.GetVideoMessage() != nil || content.GetAudioMessage() != nil || content.GetDocumentMessage() != nil || content.GetStickerMessage() != nil {
			return "[Attachment]"
		}
	}
	if armadillo, ok := decoded.Message.(*waArmadilloApplication.Armadillo); ok {
		if content := armadillo.GetPayload().GetContent(); content != nil {
			if text := strings.TrimSpace(content.GetExtendedContentMessage().GetMessageText()); text != "" {
				return text
			}
		}
	}
	return ""
}

type encryptedBackfillCursor struct {
	Before   int64 `json:"before"`
	Complete bool  `json:"complete"`
}

func runEncryptedHistoryBackfill(state *backendState, client *messagix.Client, userID int64) {
	state.historyRunMu.Lock()
	defer state.historyRunMu.Unlock()
	ctx, cancel := context.WithTimeout(context.Background(), 24*time.Hour)
	defer cancel()
	state.historyMu.Lock()
	device, err := readHistoryDevice(ctx, state.db, userID)
	state.historyMu.Unlock()
	if err != nil || device == nil || device.ID == "" {
		return
	}
	rows, err := state.db.QueryContext(ctx, `SELECT id, is_group FROM threads WHERE is_e2ee=1 ORDER BY updated_at DESC`)
	if err != nil {
		return
	}
	type historyThread struct {
		id      string
		isGroup bool
	}
	var threads []historyThread
	for rows.Next() {
		var thread historyThread
		if err := rows.Scan(&thread.id, &thread.isGroup); err != nil {
			rows.Close()
			return
		}
		threads = append(threads, thread)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return
	}
	if err := rows.Close(); err != nil {
		return
	}
	for _, thread := range threads {
		if ctx.Err() != nil {
			return
		}
		if err := backfillEncryptedThread(ctx, state, client, userID, device, thread.id, thread.isGroup); err != nil {
			log.Printf("encrypted backfill thread %s (isGroup=%v) failed: %v", thread.id, thread.isGroup, err)
			_, _ = state.db.ExecContext(context.Background(), `INSERT INTO backend_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value='failed'`, encryptedBackfillStateKey(userID, thread.id), "failed")
			continue
		}
		if updated, loadErr := readHistoryDevice(ctx, state.db, userID); loadErr == nil && updated != nil {
			device = updated
		}
	}
}

func backfillEncryptedThread(ctx context.Context, state *backendState, client *messagix.Client, userID int64, device *securehistory.Device, threadID string, isGroup bool) error {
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
		page, err := client.GetSecureHistoryClient().FetchMessages(ctx, device, threadID, true, before, 50)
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

func persistEncryptedHistoryPage(ctx context.Context, db *sql.DB, userID int64, threadID string, messages []*securehistory.DecryptedMessage, device *securehistory.Device, cursorKey string, cursor encryptedBackfillCursor, notifier *eventNotifier) error {
	encodedDevice, err := json.Marshal(device)
	if err != nil {
		return err
	}
	encodedCursor, err := json.Marshal(cursor)
	if err != nil {
		return err
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var storedAccountID string
	if err := tx.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key='messenger_user_id'`).Scan(&storedAccountID); err != nil {
		return err
	}
	if storedAccountID != strconv.FormatInt(userID, 10) {
		return errors.New("Messenger account changed during encrypted history backfill")
	}
	selfID := strconv.FormatInt(userID, 10)
	inserted := false
	var newestTimestamp int64
	var newestSnippet string
	for _, decrypted := range messages {
		if decrypted == nil || decrypted.Message == nil || decrypted.Message.Message == nil {
			continue
		}
		backup := decrypted.Message.Message
		metadata := backup.GetMetadata()
		if metadata == nil || metadata.GetMessageID() == "" || metadata.GetSenderID() == "" {
			return errors.New("encrypted history message omitted required metadata")
		}
		decoded, err := decodeEncryptedBackupMessage(backup)
		if err != nil {
			return errors.New("encrypted history message could not be decoded")
		}
		var body string
		if content := decoded.GetConsumerApplication().GetPayload().GetContent(); content != nil {
			body = content.GetMessageText().GetText()
		}
		if body == "" {
			if armadillo, ok := decoded.Message.(*waArmadilloApplication.Armadillo); ok {
				body = armadillo.GetPayload().GetContent().GetExtendedContentMessage().GetMessageText()
			}
		}
		if body == "" && len(decrypted.Attachments) == 0 {
			if len(decrypted.Supplementals) == 0 {
				continue
			}
		}
		messageID := metadata.GetMessageID()
		senderID := metadata.GetSenderID()
		timestamp := metadata.GetTimestampMS()
		outgoing := senderID == selfID
		latestEditTimestamp := int64(0)
		var latestEditBody string
		var reactions []archivedReaction
		for _, supplemental := range decrypted.Supplementals {
			if supplemental == nil || supplemental.Message == nil {
				continue
			}
			supplementMetadata := supplemental.Message.GetMetadata()
			if supplementMetadata == nil {
				continue
			}
			supplementMessage, decodeErr := decodeEncryptedBackupMessage(supplemental.Message)
			if decodeErr != nil || supplementMessage.GetConsumerApplication() == nil {
				continue
			}
			content := supplementMessage.GetConsumerApplication().GetPayload().GetContent()
			if content == nil {
				continue
			}
			if reaction := content.GetReactionMessage(); reaction != nil && reaction.GetKey().GetID() == messageID {
				reactions = append(reactions, archivedReaction{actorID: supplementMetadata.GetSenderID(), emoji: reaction.GetText()})
			}
			if edit := content.GetEditMessage(); edit != nil && edit.GetKey().GetID() == messageID && supplementMetadata.GetSenderID() == senderID && edit.GetMessage() != nil && supplementMetadata.GetTimestampMS() > latestEditTimestamp {
				latestEditTimestamp = supplementMetadata.GetTimestampMS()
				latestEditBody = edit.GetMessage().GetText()
			}
		}
		if latestEditTimestamp > 0 {
			body = latestEditBody
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing) VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET sender_id=excluded.sender_id, body=CASE WHEN excluded.body='' THEN messages.body ELSE excluded.body END, timestamp=excluded.timestamp, outgoing=excluded.outgoing`, messageID, threadID, senderID, body, timestamp, outgoing); err != nil {
			return err
		}
		for _, reaction := range reactions {
			if reaction.emoji == "" {
				if _, err := tx.ExecContext(ctx, `DELETE FROM reactions WHERE message_id=? AND actor_id=?`, messageID, reaction.actorID); err != nil {
					return err
				}
			} else if _, err := tx.ExecContext(ctx, `INSERT INTO reactions (message_id, actor_id, emoji, count) VALUES (?, ?, ?, 1) ON CONFLICT(message_id, actor_id) DO UPDATE SET emoji=excluded.emoji`, messageID, reaction.actorID, reaction.emoji); err != nil {
				return err
			}
		}
		for index, attachment := range decrypted.Attachments {
			attachmentID := attachment.ObjectID
			if attachmentID == "" {
				attachmentID = messageID + ":" + strconv.Itoa(index)
			}
			mimeType := mime.TypeByExtension(path.Ext(attachment.URL))
			if _, err := tx.ExecContext(ctx, `INSERT INTO message_attachments (attachment_id, message_id, filename, mime_type, playable_url) VALUES (?, ?, '', ?, ?) ON CONFLICT(attachment_id) DO UPDATE SET message_id=excluded.message_id, playable_url=excluded.playable_url`, attachmentID, messageID, mimeType, attachment.URL); err != nil {
				return err
			}
		}
		inserted = true
		preview := strings.TrimSpace(body)
		if preview == "" && len(decrypted.Attachments) > 0 {
			preview = "[Attachment]"
		}
		if preview != "" && timestamp >= newestTimestamp {
			newestTimestamp = timestamp
			newestSnippet = preview
		}
	}
	if newestTimestamp > 0 && newestSnippet != "" {
		if _, err := tx.ExecContext(ctx, `UPDATE threads SET snippet=CASE WHEN ? >= updated_at OR snippet='' THEN ? ELSE snippet END, updated_at=MAX(updated_at, ?) WHERE id=?`, newestTimestamp, newestSnippet, newestTimestamp, threadID); err != nil {
			return err
		}
	}
	if inserted {
		if _, err := tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM sync_events WHERE sequence <= COALESCE((SELECT MAX(sequence) - 10000 FROM sync_events), 0)`); err != nil {
			return err
		}
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value`, historyDeviceKey(userID), string(encodedDevice)); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value`, cursorKey, string(encodedCursor)); err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	if inserted && notifier != nil {
		notifier.notify()
	}
	return nil
}

type archivedReaction struct {
	actorID string
	emoji   string
}

func decodeEncryptedBackupMessage(backup *waArmadilloBackupMessage.BackupMessage) (*events.FBMessage, error) {
	applicationPayload, ok := backup.GetPayload().(*waArmadilloBackupMessage.BackupMessage_EncryptedTransportMessage)
	if !ok || len(applicationPayload.EncryptedTransportMessage) == 0 {
		return nil, errors.New("encrypted history entry is not a Messenger application message")
	}
	var application waMsgApplication.MessageApplication
	if err := proto.Unmarshal(applicationPayload.EncryptedTransportMessage, &application); err != nil {
		return nil, err
	}
	decoded, err := whatsmeow.DecodeFBApplication(&application)
	if err != nil {
		return nil, err
	}
	return &decoded, nil
}

func encryptedBackfillStateKey(userID int64, threadID string) string {
	return "secure_history_backfill:" + strconv.FormatInt(userID, 10) + ":" + threadID
}
