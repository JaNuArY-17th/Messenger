package messenger

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log"
	"strconv"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/whatsmeow/store"
	waTypes "go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
)

func getOrRegisterE2EEDevice(ctx context.Context, state *messengerRuntime, client *messagix.Client, userID int64) (*store.Device, error) {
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

func ensureWhatsmeowConnected(ctx context.Context, state *messengerRuntime, client *messagix.Client, userID int64) error {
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

func startEncryptedHistoryAndRealtime(state *messengerRuntime, client *messagix.Client, userID int64) {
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
