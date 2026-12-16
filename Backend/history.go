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
	"net/url"
	"path"
	"sort"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/securehistory"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waArmadilloApplication"
	"go.mau.fi/whatsmeow/proto/waArmadilloBackupMessage"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/proto/waMediaTransport"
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

	mux.HandleFunc("POST /v1/history/reset", func(w http.ResponseWriter, r *http.Request) {
		state.historyMu.Lock()
		defer state.historyMu.Unlock()
		if state.db != nil {
			_ = clearHistoryAndBackfillState(r.Context(), state.db)
		}
		writeJSON(w, historyStatus{Available: true, Enrolled: false, State: "pin_required"})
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
		case *events.GroupInfo:
			handleRealtimeE2EEGroupInfo(state, userID, evt)
		case *events.ChatPresence:
			handleRealtimeE2EEChatPresence(state, userID, evt)
		case *events.Receipt:
			handleRealtimeE2EEReceipt(state, userID, evt)
		case *events.LoggedOut, *events.ConnectFailure:
			state.mu.Lock()
			if state.waClient == e2eeClient {
				state.waClient = nil
				state.waClientUserID = 0
			}
			state.mu.Unlock()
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
	if _, err := getOrRegisterE2EEDevice(ctx, state, client, userID); err != nil {
		log.Printf("E2EE realtime connection setup failed: %v", err)
		state.recordDiagnosticError("e2ee_connect", err)
	}
	state.historyMu.Unlock()
	cancel()

	go hydrateMissingContactsAsync(state)
	go startThreadBackfill(state, client, userID)
	runEncryptedHistoryBackfill(state, client, userID)
}

type e2eeAttachmentRecord struct {
	ObjectID        string
	Kind            string // "image" | "video" | "audio" | "file" | "sticker"
	MediaType       string // "image" | "video" | "audio" | "document"
	ServerMediaType string // "image" | "video" | "gif" | "audio" | "sticker" | "file"
	ReceiverFetchID string
	Filename        string
	MimeType        string
	DirectPath      string
	MediaKey        []byte
	FileSHA256      []byte
	FileEncSHA256   []byte
	Width           int64
	Height          int64
	FileSize        int64
}

func handleRealtimeE2EEMessage(state *backendState, userID int64, evt *events.FBMessage) {
	if evt == nil || evt.Info.ID == "" || evt.Info.Chat.User == "" {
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
	isGroup := evt.Info.Chat.Server == waTypes.GroupServer

	consumer := evt.GetConsumerApplication()
	if appData := consumer.GetPayload().GetApplicationData(); appData != nil {
		if revoke := appData.GetRevoke(); revoke != nil {
			targetID := revoke.GetKey().GetID()
			if targetID == "" {
				targetID = evt.Info.ID
			}
			applyRealtimeE2EERevoke(state, userID, threadID, targetID)
			return
		}
	}
	if content := consumer.GetPayload().GetContent(); content != nil {
		if reaction := content.GetReactionMessage(); reaction != nil {
			targetID := reaction.GetKey().GetID()
			if targetID != "" {
				applyRealtimeE2EEReaction(state, userID, threadID, targetID, senderID, reaction.GetText())
			}
			return
		}
		if edit := content.GetEditMessage(); edit != nil && edit.GetMessage() != nil {
			targetID := edit.GetKey().GetID()
			if targetID != "" {
				applyRealtimeE2EEEdit(state, userID, threadID, targetID, edit.GetMessage().GetText())
			}
			return
		}
	}

	body, attachments := extractFBMessageContent(consumer, evt.Message)
	if body == "" && len(attachments) == 0 {
		return
	}
	snippet := body
	if snippet == "" && len(attachments) > 0 {
		snippet = "[Attachment]"
	}

	var replyToID, replyToSenderID string
	if qm := evt.FBApplication.GetMetadata().GetQuotedMessage(); qm != nil {
		replyToID = qm.GetStanzaID()
		if pcp, err := waTypes.ParseJID(qm.GetParticipant()); err == nil {
			replyToSenderID = pcp.User
		}
	}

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
	if _, err := tx.ExecContext(ctx, `INSERT INTO threads (id, title, snippet, updated_at, unread, folder, last_read_at, is_group, is_e2ee) VALUES (?, '', ?, ?, ?, 'inbox', 0, ?, 1) ON CONFLICT(id) DO UPDATE SET snippet=CASE WHEN excluded.updated_at >= threads.updated_at OR threads.snippet='' THEN excluded.snippet ELSE threads.snippet END, updated_at=MAX(threads.updated_at, excluded.updated_at), unread=CASE WHEN excluded.unread=1 THEN 1 ELSE threads.unread END`, threadID, snippet, timestamp, !outgoing, isGroup); err != nil {
		return
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, reply_to_id, reply_to_sender_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET sender_id=excluded.sender_id, body=CASE WHEN excluded.body='' THEN messages.body ELSE excluded.body END, timestamp=excluded.timestamp, outgoing=excluded.outgoing, reply_to_id=CASE WHEN excluded.reply_to_id!='' THEN excluded.reply_to_id ELSE messages.reply_to_id END, reply_to_sender_id=CASE WHEN excluded.reply_to_sender_id!='' THEN excluded.reply_to_sender_id ELSE messages.reply_to_sender_id END`, evt.Info.ID, threadID, senderID, body, timestamp, outgoing, replyToID, replyToSenderID); err != nil {
		return
	}
	if senderID != "" && senderID != strconv.FormatInt(userID, 10) && txTableExists(ctx, tx, "thread_participants") {
		_, _ = tx.ExecContext(ctx, `INSERT OR IGNORE INTO thread_participants (thread_id, contact_id, nickname) VALUES (?, ?, '')`, threadID, senderID)
	}
	for index, att := range attachments {
		attachmentID := att.ObjectID
		if attachmentID == "" {
			attachmentID = evt.Info.ID + ":" + strconv.Itoa(index)
		}
		playableURL := ""
		if att.ReceiverFetchID != "" {
			playableURL = "receiver-fetch://" + att.ReceiverFetchID
		}
		if err := persistE2EEAttachment(ctx, tx, attachmentID, evt.Info.ID, playableURL, att); err != nil {
			return
		}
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
	go hydrateMissingContactsAsync(state)
}

func applyRealtimeE2EERevoke(state *backendState, userID int64, threadID, targetID string) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	_ = persistLocalThreadMutation(ctx, state.db, state.events, threadID, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, `DELETE FROM message_attachments WHERE message_id=?`, targetID); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, `UPDATE messages SET body='', unsent=1 WHERE id=? AND thread_id=?`, targetID, threadID)
		return err
	})
}

func applyRealtimeE2EEReaction(state *backendState, userID int64, threadID, targetID, actorID, emoji string) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	_ = persistLocalThreadMutation(ctx, state.db, state.events, threadID, func(tx *sql.Tx) error {
		if strings.TrimSpace(emoji) == "" {
			_, err := tx.ExecContext(ctx, `DELETE FROM reactions WHERE message_id=? AND actor_id=?`, targetID, actorID)
			return err
		}
		_, err := tx.ExecContext(ctx, `INSERT INTO reactions (message_id, actor_id, emoji, count) VALUES (?, ?, ?, 1) ON CONFLICT(message_id, actor_id) DO UPDATE SET emoji=excluded.emoji`, targetID, actorID, emoji)
		return err
	})
}

func applyRealtimeE2EEEdit(state *backendState, userID int64, threadID, targetID, newText string) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	_ = persistLocalThreadMutation(ctx, state.db, state.events, threadID, func(tx *sql.Tx) error {
		_, err := tx.ExecContext(ctx, `UPDATE messages SET body=? WHERE id=? AND thread_id=?`, strings.TrimSpace(newText), targetID, threadID)
		return err
	})
}

func handleRealtimeE2EEGroupInfo(state *backendState, userID int64, evt *events.GroupInfo) {
	if state == nil || state.db == nil || evt == nil || evt.JID.User == "" {
		return
	}
	threadID := evt.JID.User
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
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
	if evt.Name != nil && strings.TrimSpace(evt.Name.Name) != "" {
		_, _ = tx.ExecContext(ctx, `UPDATE threads SET title=? WHERE id=?`, strings.TrimSpace(evt.Name.Name), threadID)
	}
	for _, member := range evt.Join {
		if member.User != "" {
			_, _ = tx.ExecContext(ctx, `INSERT OR IGNORE INTO thread_participants (thread_id, contact_id, nickname) VALUES (?, ?, '')`, threadID, member.User)
		}
	}
	for _, member := range evt.Leave {
		if member.User != "" {
			_, _ = tx.ExecContext(ctx, `DELETE FROM thread_participants WHERE thread_id=? AND contact_id=?`, threadID, member.User)
		}
	}
	_, _ = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID)
	if err := tx.Commit(); err != nil {
		return
	}
	if state.events != nil {
		state.events.notify()
	}
	go hydrateMissingContactsAsync(state)
}

func handleRealtimeE2EEChatPresence(state *backendState, userID int64, evt *events.ChatPresence) {
	if state == nil || state.db == nil || evt == nil || evt.Chat.User == "" || evt.Sender.User == "" {
		return
	}
	if evt.Sender.User == strconv.FormatInt(userID, 10) {
		return
	}
	threadID := evt.Chat.User
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if evt.State == waTypes.ChatPresencePaused {
		_, _ = state.db.ExecContext(ctx, `DELETE FROM typing_indicators WHERE thread_id=? AND sender_id=?`, threadID, evt.Sender.User)
	} else {
		_, _ = state.db.ExecContext(ctx, `INSERT INTO typing_indicators (thread_id, sender_id, expires_at) VALUES (?, ?, ?) ON CONFLICT(thread_id, sender_id) DO UPDATE SET expires_at=excluded.expires_at`, threadID, evt.Sender.User, time.Now().Add(8*time.Second).UnixMilli())
	}
	_, _ = state.db.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, "typing:"+threadID)
	if state.events != nil {
		state.events.notify()
	}
}

func handleRealtimeE2EEReceipt(state *backendState, userID int64, evt *events.Receipt) {
	if state == nil || state.db == nil || evt == nil || evt.Chat.User == "" {
		return
	}
	if evt.Type != waTypes.ReceiptTypeRead && evt.Type != waTypes.ReceiptTypeReadSelf {
		return
	}
	threadID := evt.Chat.User
	readAt := evt.Timestamp.UnixMilli()
	if readAt <= 0 {
		readAt = time.Now().UnixMilli()
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	selfStr := strconv.FormatInt(userID, 10)
	_ = persistLocalThreadMutation(ctx, state.db, state.events, threadID, func(tx *sql.Tx) error {
		if evt.Type == waTypes.ReceiptTypeReadSelf || evt.Sender.User == "" || evt.Sender.User == selfStr {
			_, err := tx.ExecContext(ctx, `UPDATE threads SET unread=0, last_read_at=MAX(last_read_at, ?) WHERE id=?`, readAt, threadID)
			return err
		}
		_, err := tx.ExecContext(ctx, `INSERT INTO thread_read_receipts (thread_id, contact_id, read_at) VALUES (?, ?, ?) ON CONFLICT(thread_id, contact_id) DO UPDATE SET read_at=MAX(thread_read_receipts.read_at, excluded.read_at)`, threadID, evt.Sender.User, readAt)
		return err
	})
}

func extractFBMessageBody(decoded *events.FBMessage) string {
	if decoded == nil {
		return ""
	}
	body, attachments := extractFBMessageContent(decoded.GetConsumerApplication(), decoded.Message)
	if body != "" {
		return body
	}
	if len(attachments) > 0 {
		return "[Attachment]"
	}
	return ""
}

func extractFBMessageContent(consumer *waConsumerApplication.ConsumerApplication, rawMessage any) (string, []e2eeAttachmentRecord) {
	var body string
	var attachments []e2eeAttachmentRecord
	if content := consumer.GetPayload().GetContent(); content != nil {
		if text := strings.TrimSpace(content.GetMessageText().GetText()); text != "" {
			body = text
		}
		if img := content.GetImageMessage(); img != nil {
			if body == "" {
				body = strings.TrimSpace(img.GetCaption().GetText())
			}
			rec := e2eeAttachmentRecord{Kind: "image", MediaType: "image", ServerMediaType: "image", MimeType: "image/jpeg"}
			if dec, err := img.Decode(); err == nil && dec != nil {
				fillMediaTransport(&rec, dec.GetIntegral().GetTransport())
				if anc := dec.GetAncillary(); anc != nil {
					rec.Width = int64(anc.GetWidth())
					rec.Height = int64(anc.GetHeight())
				}
			}
			attachments = append(attachments, rec)
		}
		if vid := content.GetVideoMessage(); vid != nil {
			if body == "" {
				body = strings.TrimSpace(vid.GetCaption().GetText())
			}
			rec := e2eeAttachmentRecord{Kind: "video", MediaType: "video", ServerMediaType: "video", MimeType: "video/mp4"}
			if dec, err := vid.Decode(); err == nil && dec != nil {
				fillMediaTransport(&rec, dec.GetIntegral().GetTransport())
				if anc := dec.GetAncillary(); anc != nil {
					rec.Width = int64(anc.GetWidth())
					rec.Height = int64(anc.GetHeight())
					if anc.GetGifPlayback() {
						rec.ServerMediaType = "gif"
					}
				}
			}
			attachments = append(attachments, rec)
		}
		if aud := content.GetAudioMessage(); aud != nil {
			rec := e2eeAttachmentRecord{Kind: "audio", MediaType: "audio", ServerMediaType: "audio", MimeType: "audio/ogg"}
			if dec, err := aud.Decode(); err == nil && dec != nil {
				fillMediaTransport(&rec, dec.GetIntegral().GetTransport())
			}
			attachments = append(attachments, rec)
		}
		if doc := content.GetDocumentMessage(); doc != nil {
			rec := e2eeAttachmentRecord{Kind: "file", MediaType: "document", ServerMediaType: "file", Filename: doc.GetFileName()}
			if dec, err := doc.Decode(); err == nil && dec != nil {
				fillMediaTransport(&rec, dec.GetIntegral().GetTransport())
			}
			attachments = append(attachments, rec)
		}
		if stk := content.GetStickerMessage(); stk != nil {
			rec := e2eeAttachmentRecord{Kind: "sticker", MediaType: "image", ServerMediaType: "sticker", MimeType: "image/webp"}
			if dec, err := stk.Decode(); err == nil && dec != nil {
				fillMediaTransport(&rec, dec.GetIntegral().GetTransport())
				if anc := dec.GetAncillary(); anc != nil {
					rec.Width = int64(anc.GetWidth())
					rec.Height = int64(anc.GetHeight())
					rec.ReceiverFetchID = strings.TrimSpace(anc.GetReceiverFetchID())
				}
			}
			attachments = append(attachments, rec)
		}
	}
	if body == "" {
		if armadillo, ok := rawMessage.(*waArmadilloApplication.Armadillo); ok {
			if content := armadillo.GetPayload().GetContent(); content != nil {
				if text := strings.TrimSpace(content.GetExtendedContentMessage().GetMessageText()); text != "" {
					body = text
				}
			}
		}
	}
	return body, attachments
}

func fillMediaTransport(rec *e2eeAttachmentRecord, transport *waMediaTransport.WAMediaTransport) {
	if transport == nil {
		return
	}
	if integral := transport.GetIntegral(); integral != nil {
		rec.DirectPath = integral.GetDirectPath()
		rec.MediaKey = integral.GetMediaKey()
		rec.FileSHA256 = integral.GetFileSHA256()
		rec.FileEncSHA256 = integral.GetFileEncSHA256()
	}
	if anc := transport.GetAncillary(); anc != nil {
		if mt := strings.TrimSpace(anc.GetMimetype()); mt != "" {
			rec.MimeType = mt
		}
		if oid := strings.TrimSpace(anc.GetObjectID()); oid != "" {
			rec.ObjectID = oid
		}
		if fl := anc.GetFileLength(); fl > 0 {
			rec.FileSize = int64(fl)
		}
	}
}

func persistE2EEAttachment(ctx context.Context, tx *sql.Tx, attachmentID, messageID, playableURL string, rec e2eeAttachmentRecord) error {
	isEncrypted := 0
	if len(rec.MediaKey) > 0 && rec.ReceiverFetchID == "" {
		isEncrypted = 1
	}
	_, err := tx.ExecContext(ctx, `INSERT INTO message_attachments (attachment_id, message_id, filename, mime_type, attachment_kind, playable_url, preview_width, preview_height, file_size, media_key, file_sha256, file_enc_sha256, direct_path, media_type, object_id, server_media_type, is_encrypted) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(attachment_id) DO UPDATE SET message_id=excluded.message_id, filename=CASE WHEN excluded.filename!='' THEN excluded.filename ELSE message_attachments.filename END, mime_type=CASE WHEN excluded.mime_type!='' THEN excluded.mime_type ELSE message_attachments.mime_type END, attachment_kind=CASE WHEN excluded.attachment_kind!='' THEN excluded.attachment_kind ELSE message_attachments.attachment_kind END, playable_url=CASE WHEN excluded.playable_url!='' THEN excluded.playable_url ELSE message_attachments.playable_url END, preview_width=CASE WHEN excluded.preview_width>0 THEN excluded.preview_width ELSE message_attachments.preview_width END, preview_height=CASE WHEN excluded.preview_height>0 THEN excluded.preview_height ELSE message_attachments.preview_height END, file_size=CASE WHEN excluded.file_size>0 THEN excluded.file_size ELSE message_attachments.file_size END, media_key=CASE WHEN excluded.media_key IS NOT NULL AND length(excluded.media_key)>0 THEN excluded.media_key ELSE message_attachments.media_key END, file_sha256=CASE WHEN excluded.file_sha256 IS NOT NULL AND length(excluded.file_sha256)>0 THEN excluded.file_sha256 ELSE message_attachments.file_sha256 END, file_enc_sha256=CASE WHEN excluded.file_enc_sha256 IS NOT NULL AND length(excluded.file_enc_sha256)>0 THEN excluded.file_enc_sha256 ELSE message_attachments.file_enc_sha256 END, direct_path=CASE WHEN excluded.direct_path!='' THEN excluded.direct_path ELSE message_attachments.direct_path END, media_type=CASE WHEN excluded.media_type!='' THEN excluded.media_type ELSE message_attachments.media_type END, object_id=CASE WHEN excluded.object_id!='' THEN excluded.object_id ELSE message_attachments.object_id END, server_media_type=CASE WHEN excluded.server_media_type!='' THEN excluded.server_media_type ELSE message_attachments.server_media_type END, is_encrypted=MAX(message_attachments.is_encrypted, excluded.is_encrypted)`,
		attachmentID, messageID, rec.Filename, rec.MimeType, rec.Kind, playableURL, rec.Width, rec.Height, rec.FileSize, rec.MediaKey, rec.FileSHA256, rec.FileEncSHA256, rec.DirectPath, rec.MediaType, rec.ObjectID, rec.ServerMediaType, isEncrypted)
	return err
}

func mimeFromURL(rawURL string) string {
	if parsed, err := url.Parse(rawURL); err == nil && parsed.Path != "" {
		if mt := mime.TypeByExtension(path.Ext(parsed.Path)); mt != "" {
			return mt
		}
	}
	return mime.TypeByExtension(path.Ext(rawURL))
}

type encryptedBackfillCursor struct {
	Before   int64 `json:"before"`
	Complete bool  `json:"complete"`
}

type historyThreadItem struct {
	id      string
	isGroup bool
}

func listE2EEThreadsOrdered(ctx context.Context, db *sql.DB) ([]historyThreadItem, error) {
	rows, err := db.QueryContext(ctx, `SELECT id, is_group FROM threads WHERE is_e2ee=1 ORDER BY updated_at DESC`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var threads []historyThreadItem
	for rows.Next() {
		var thread historyThreadItem
		if err := rows.Scan(&thread.id, &thread.isGroup); err != nil {
			return nil, err
		}
		threads = append(threads, thread)
	}
	return threads, rows.Err()
}

// runEncryptedHistoryPreviewBackfill fetches 1 latest page for every E2EE thread with 0 local messages.
// It uses historyPreviewMu so it is never blocked by deep Phase 2 backfill.
func runEncryptedHistoryPreviewBackfill(state *backendState, client *messagix.Client, userID int64) {
	if state == nil || state.db == nil || client == nil || userID <= 0 {
		return
	}
	state.historyPreviewMu.Lock()
	defer state.historyPreviewMu.Unlock()

	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Minute)
	defer cancel()

	state.historyMu.Lock()
	device, err := readHistoryDevice(ctx, state.db, userID)
	state.historyMu.Unlock()
	if err != nil || device == nil || device.ID == "" {
		return
	}

	threads, err := listE2EEThreadsOrdered(ctx, state.db)
	if err != nil {
		return
	}

	fetchedAny := false
	for _, thread := range threads {
		if ctx.Err() != nil {
			return
		}
		var msgCount int
		if err := state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM messages WHERE thread_id=?`, thread.id).Scan(&msgCount); err == nil && msgCount > 0 {
			continue
		}
		fetched, _, fetchErr := fetchEncryptedThreadPage(ctx, state, client, userID, thread.id, thread.isGroup, 0)
		if fetchErr != nil {
			state.recordDiagnosticError("e2ee_preview_backfill", fetchErr)
		} else if fetched > 0 {
			fetchedAny = true
		}
		select {
		case <-time.After(100 * time.Millisecond):
		case <-ctx.Done():
			return
		}
	}
	if fetchedAny {
		go hydrateMissingContactsAsync(state)
	}
}

func runEncryptedHistoryBackfill(state *backendState, client *messagix.Client, userID int64) {
	runEncryptedHistoryPreviewBackfill(state, client, userID)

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
	threads, err := listE2EEThreadsOrdered(ctx, state.db)
	if err != nil {
		return
	}

	// Phase 2 (deep backfill pass): paginate remaining older pages for all E2EE threads.
	for _, thread := range threads {
		if ctx.Err() != nil {
			return
		}
		if updated, loadErr := readHistoryDevice(ctx, state.db, userID); loadErr == nil && updated != nil {
			device = updated
		}
		if err := backfillEncryptedThread(ctx, state, client, userID, device, thread.id, thread.isGroup); err != nil {
			state.recordDiagnosticError("e2ee_deep_backfill", err)
			continue
		}
	}
}

func fetchArchiveMessagesWithHybridFallback(ctx context.Context, db *sql.DB, client *messagix.Client, device *securehistory.Device, threadID string, before int64) (*securehistory.MessageRange, error) {
	shClient := client.GetSecureHistoryClient()
	page, err := shClient.FetchMessages(ctx, device, threadID, true, before, 50)
	if err == nil {
		return page, nil
	}
	isRetryable := strings.Contains(err.Error(), "archive thread was not found") || strings.Contains(err.Error(), "archive server rejected the range request")
	if isRetryable && db != nil {
		if hasHybrid, tblErr := tableExistsInDB(ctx, db, "hybrid_thread_mappings"); tblErr == nil && hasHybrid {
			var altID string
			_ = db.QueryRowContext(ctx, `SELECT fb_thread_key FROM hybrid_thread_mappings WHERE wa_thread_jid=? LIMIT 1`, threadID).Scan(&altID)
			if altID == "" {
				_ = db.QueryRowContext(ctx, `SELECT wa_thread_jid FROM hybrid_thread_mappings WHERE fb_thread_key=? LIMIT 1`, threadID).Scan(&altID)
			}
			if altID != "" && altID != threadID {
				if altPage, altErr := shClient.FetchMessages(ctx, device, altID, true, before, 50); altErr == nil {
					return altPage, nil
				}
			}
		}
	}
	if strings.Contains(err.Error(), "archive server rejected the range request") {
		if detail := inspectArchiveRangeException(ctx, shClient, device, threadID, before, 50); detail != "" {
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

// fetchEncryptedThreadPage fetches a single 50-message E2EE archive page on demand or during backfill.
func fetchEncryptedThreadPage(ctx context.Context, state *backendState, client *messagix.Client, userID int64, threadID string, isGroup bool, beforeOverride int64) (int, bool, error) {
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

	page, err := fetchArchiveMessagesWithHybridFallback(ctx, state.db, client, device, threadID, before)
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
		page, err := fetchArchiveMessagesWithHybridFallback(ctx, state.db, client, device, threadID, before)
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
	hasParticipantsTable := txTableExists(ctx, tx, "thread_participants")
	for _, decrypted := range messages {
		if decrypted == nil || decrypted.Message == nil || decrypted.Message.Message == nil {
			continue
		}
		backup := decrypted.Message.Message
		metadata := backup.GetMetadata()
		if metadata == nil || metadata.GetMessageID() == "" || metadata.GetSenderID() == "" {
			log.Printf("skipping encrypted history entry missing required metadata (id=%q)", decrypted.ID)
			continue
		}
		decoded, err := decodeEncryptedBackupMessage(backup)
		if err != nil {
			log.Printf("skipping undecodable encrypted history message %s: %v", metadata.GetMessageID(), err)
			continue
		}
		if decoded == nil {
			continue
		}
		body, protoAttachments := extractFBMessageContent(decoded.GetConsumerApplication(), decoded.Message)
		if body == "" && len(decrypted.Attachments) == 0 && len(protoAttachments) == 0 {
			if len(decrypted.Supplementals) == 0 {
				continue
			}
		}
		messageID := metadata.GetMessageID()
		senderID := metadata.GetSenderID()
		timestamp := decrypted.Message.TimestampMS
		if timestamp <= 0 {
			timestamp = metadata.GetTimestampMS()
		}
		outgoing := senderID == selfID
		latestEditTimestamp := int64(0)
		var latestEditBody string
		var reactions []archivedReaction
		revoked := false
		for _, supplemental := range decrypted.Supplementals {
			if supplemental == nil || supplemental.Message == nil {
				continue
			}
			supplementMetadata := supplemental.Message.GetMetadata()
			if supplementMetadata == nil {
				continue
			}
			supplementMessage, decodeErr := decodeEncryptedBackupMessage(supplemental.Message)
			if decodeErr != nil || supplementMessage == nil || supplementMessage.GetConsumerApplication() == nil {
				continue
			}
			if appData := supplementMessage.GetConsumerApplication().GetPayload().GetApplicationData(); appData != nil {
				if revoke := appData.GetRevoke(); revoke != nil {
					target := revoke.GetKey().GetID()
					if target == "" || target == messageID {
						revoked = true
						break
					}
				}
			}
			content := supplementMessage.GetConsumerApplication().GetPayload().GetContent()
			if content == nil {
				continue
			}
			if reaction := content.GetReactionMessage(); reaction != nil && (reaction.GetKey().GetID() == "" || reaction.GetKey().GetID() == messageID) {
				reactions = append(reactions, archivedReaction{actorID: supplementMetadata.GetSenderID(), emoji: reaction.GetText()})
			}
			if edit := content.GetEditMessage(); edit != nil && (edit.GetKey().GetID() == "" || edit.GetKey().GetID() == messageID) && supplementMetadata.GetSenderID() == senderID && edit.GetMessage() != nil && supplementMetadata.GetTimestampMS() > latestEditTimestamp {
				latestEditTimestamp = supplementMetadata.GetTimestampMS()
				latestEditBody = edit.GetMessage().GetText()
			}
		}
		if revoked {
			continue
		}
		if latestEditTimestamp > 0 {
			body = latestEditBody
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing) VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET sender_id=excluded.sender_id, body=CASE WHEN excluded.body='' THEN messages.body ELSE excluded.body END, timestamp=excluded.timestamp, outgoing=excluded.outgoing`, messageID, threadID, senderID, body, timestamp, outgoing); err != nil {
			return err
		}
		if hasParticipantsTable && senderID != "" && senderID != selfID {
			if _, err := tx.ExecContext(ctx, `INSERT OR IGNORE INTO thread_participants (thread_id, contact_id, nickname) VALUES (?, ?, '')`, threadID, senderID); err != nil {
				return err
			}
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
		protoByObjectID := make(map[string]e2eeAttachmentRecord, len(protoAttachments))
		for _, rec := range protoAttachments {
			if rec.ObjectID != "" {
				protoByObjectID[rec.ObjectID] = rec
			}
		}
		persistedIDs := make(map[string]struct{}, len(decrypted.Attachments)+len(protoAttachments))
		for index, attachment := range decrypted.Attachments {
			attachmentID := attachment.ObjectID
			if attachmentID == "" {
				attachmentID = messageID + ":" + strconv.Itoa(index)
			}
			rec, matched := protoByObjectID[attachment.ObjectID]
			if !matched && index < len(protoAttachments) {
				rec = protoAttachments[index]
			}
			if rec.ObjectID == "" && attachment.ObjectID != "" {
				rec.ObjectID = attachment.ObjectID
			}
			if rec.MimeType == "" {
				rec.MimeType = mimeFromURL(attachment.URL)
			}
			if rec.Kind == "" {
				rec.Kind = inferAttachmentKind(rec.MimeType, "file")
			}
			if rec.ServerMediaType == "" {
				rec.ServerMediaType = rec.Kind
			}
			playableURL := ""
			if strings.HasPrefix(attachment.URL, "/") {
				rec.DirectPath = attachment.URL
			} else if strings.HasPrefix(attachment.URL, "https://") {
				playableURL = attachment.URL
			}
			if rec.ReceiverFetchID != "" && playableURL == "" {
				playableURL = "receiver-fetch://" + rec.ReceiverFetchID
			}
			if err := persistE2EEAttachment(ctx, tx, attachmentID, messageID, playableURL, rec); err != nil {
				return err
			}
			persistedIDs[attachmentID] = struct{}{}
		}
		for index, rec := range protoAttachments {
			attachmentID := rec.ObjectID
			if attachmentID == "" {
				attachmentID = messageID + ":proto:" + strconv.Itoa(index)
			}
			if _, exists := persistedIDs[attachmentID]; exists {
				continue
			}
			playableURL := ""
			if rec.ReceiverFetchID != "" {
				playableURL = "receiver-fetch://" + rec.ReceiverFetchID
			}
			if rec.DirectPath == "" && playableURL == "" {
				continue
			}
			if err := persistE2EEAttachment(ctx, tx, attachmentID, messageID, playableURL, rec); err != nil {
				return err
			}
		}
		inserted = true
		preview := strings.TrimSpace(body)
		if preview == "" && (len(decrypted.Attachments) > 0 || len(protoAttachments) > 0) {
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
	if txTableExists(ctx, tx, "thread_message_ranges") {
		hasMore := !cursor.Complete
		if cursor.Complete && txTableExists(ctx, tx, "thread_cutovers") {
			var openCount int
			if qErr := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM thread_cutovers WHERE e2ee_thread_id=? AND open_thread_id!=''`, threadID).Scan(&openCount); qErr == nil && openCount > 0 {
				hasMore = true
			}
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO thread_message_ranges (thread_id, has_more_before, updated_at) VALUES (?, ?, ?) ON CONFLICT(thread_id) DO UPDATE SET has_more_before=excluded.has_more_before, updated_at=excluded.updated_at`, threadID, hasMore, time.Now().UnixMilli()); err != nil {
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
	switch applicationPayload := backup.GetPayload().(type) {
	case *waArmadilloBackupMessage.BackupMessage_EncryptedTransportMessage:
		if len(applicationPayload.EncryptedTransportMessage) == 0 {
			return nil, errors.New("empty encrypted Messenger application payload")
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
	case *waArmadilloBackupMessage.BackupMessage_EncryptedTransportEvent,
		*waArmadilloBackupMessage.BackupMessage_EncryptedTransportLocallyTransformedMessage,
		*waArmadilloBackupMessage.BackupMessage_MiTransportAdminMessage:
		// Non-message transport/admin entries are expected in archive pages and skipped cleanly (mautrix-meta backfill_e2ee.go).
		return nil, nil
	default:
		return nil, errors.New("missing encrypted Messenger archive payload")
	}
}

func encryptedBackfillStateKey(userID int64, threadID string) string {
	return "secure_history_backfill:" + strconv.FormatInt(userID, 10) + ":" + threadID
}
