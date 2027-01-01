package messenger

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log"
	"strconv"
	"sync/atomic"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/whatsmeow"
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
	currentClient, currentUserID, currentOwner := state.waClient, state.waClientUserID, state.waClientOwnerClient
	state.mu.RUnlock()
	if currentClient != nil && currentUserID == userID && currentOwner == client && currentClient.IsConnected() && currentClient.IsLoggedIn() {
		return nil
	}
	if currentClient != nil {
		currentClient.Disconnect()
		state.mu.Lock()
		if state.waClient == currentClient {
			state.waClient = nil
			state.waClientUserID = 0
			state.waClientOwnerClient = nil
		}
		state.mu.Unlock()
	}
	e2eeClient, err := client.PrepareE2EEClient()
	if err != nil {
		return err
	}
	connected := make(chan struct{}, 1)
	connectFailed := make(chan error, 1)
	var established atomic.Bool
	notifyFailure := func(err error) {
		select {
		case connectFailed <- err:
		default:
		}
	}
	e2eeClient.AddEventHandler(func(event any) {
		switch evt := event.(type) {
		case *events.Connected:
			select {
			case connected <- struct{}{}:
			default:
			}
			if state.events != nil {
				state.events.Notify()
			}
		case *events.Disconnected:
			log.Printf("E2EE websocket disconnected user_id=%d; waiting for auto-reconnect", userID)
		case *events.FBMessage:
			handleRealtimeE2EEMessage(state, userID, evt)
		case *events.GroupInfo:
			handleRealtimeE2EEGroupInfo(state, userID, evt)
		case *events.ChatPresence:
			handleRealtimeE2EEChatPresence(state, userID, evt)
		case *events.Receipt:
			handleRealtimeE2EEReceipt(state, userID, evt)
		case *events.CATRefreshError:
			state.recordDiagnosticError("e2ee_cat_refresh", evt.Error)
			clearAndDisconnectE2EEClient(state, e2eeClient)
			if established.Load() {
				go scheduleE2EEReconnect(state, client, userID, true)
			} else {
				notifyFailure(fmt.Errorf("E2EE CAT refresh failed: %w", evt.Error))
			}
		case *events.StreamReplaced:
			err := errors.New("E2EE stream replaced")
			state.recordDiagnosticError("e2ee_stream_replaced", err)
			clearAndDisconnectE2EEClient(state, e2eeClient)
			if established.Load() {
				go scheduleE2EEReconnect(state, client, userID, false)
			} else {
				notifyFailure(err)
			}
		case *events.ConnectFailure:
			err := fmt.Errorf("reason=%s message=%s", evt.Reason.String(), evt.Message)
			state.recordDiagnosticError("e2ee_connect_failure", err)
			clearAndDisconnectE2EEClient(state, e2eeClient)
			if established.Load() {
				go scheduleE2EEReconnect(state, client, userID, false)
			} else {
				notifyFailure(fmt.Errorf("E2EE connect failure: %w", err))
			}
		case *events.LoggedOut:
			err := fmt.Errorf("reason=%s on_connect=%v", evt.Reason.String(), evt.OnConnect)
			state.recordDiagnosticError("e2ee_logged_out", err)
			clearAndDisconnectE2EEClient(state, e2eeClient)
			if !established.Load() {
				notifyFailure(fmt.Errorf("E2EE logged out: %w", err))
			}
		}
	})
	if err := e2eeClient.Connect(); err != nil {
		return err
	}
	timer := time.NewTimer(30 * time.Second)
	defer timer.Stop()
	select {
	case <-connected:
	case err := <-connectFailed:
		e2eeClient.Disconnect()
		return err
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
	state.waClientOwnerClient = client
	established.Store(true)
	state.mu.Unlock()
	if state.events != nil {
		state.events.Notify()
	}
	return nil
}

func clearAndDisconnectE2EEClient(state *messengerRuntime, e2eeClient *whatsmeow.Client) {
	state.mu.Lock()
	if state.waClient == e2eeClient {
		state.waClient = nil
		state.waClientUserID = 0
		state.waClientOwnerClient = nil
	}
	state.mu.Unlock()
	if e2eeClient != nil {
		go e2eeClient.Disconnect()
	}
}

func scheduleE2EEReconnect(state *messengerRuntime, expectedClient *messagix.Client, userID int64, refreshSession bool) {
	state.e2eeReconnectMu.Lock()
	if state.e2eeReconnectRunning {
		state.e2eeReconnectPending = true
		if refreshSession {
			state.e2eeReconnectRefreshPending = true
		}
		state.e2eeReconnectMu.Unlock()
		return
	}
	state.e2eeReconnectRunning = true
	state.e2eeReconnectPending = false
	state.e2eeReconnectRefreshPending = false
	state.e2eeReconnectMu.Unlock()

	delays := []time.Duration{2 * time.Second, 5 * time.Second, 15 * time.Second, 30 * time.Second}
	needRefresh := refreshSession
	for {
		succeeded := false
		for attempt, delay := range delays {
			timer := time.NewTimer(delay)
			<-timer.C
			timer.Stop()

			state.mu.RLock()
			stillCurrent := state.client == expectedClient && state.userID == userID
			alreadyConnected := state.waClient != nil && state.waClientUserID == userID && state.waClientOwnerClient == expectedClient && state.waClient.IsConnected() && state.waClient.IsLoggedIn()
			state.mu.RUnlock()
			if !stillCurrent || alreadyConnected {
				succeeded = true
				break
			}

			if needRefresh && attempt == 0 {
				syncCtx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
				err := state.syncCoordinator.run(syncCtx, userID, func(ctx context.Context) error {
					return recoverMessengerSync(ctx, state, expectedClient, userID)
				})
				cancel()
				if err == nil {
					succeeded = true
					break
				}
				state.recordDiagnosticError("e2ee_cat_sync_recover", err)
			}

			attemptCtx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
			state.historyMu.Lock()
			_, err := getOrRegisterE2EEDevice(attemptCtx, state, expectedClient, userID)
			state.historyMu.Unlock()
			cancel()
			if err == nil {
				succeeded = true
				break
			}
			state.recordDiagnosticError("e2ee_reconnect", err)
		}

		state.e2eeReconnectMu.Lock()
		pending := state.e2eeReconnectPending
		nextRefresh := state.e2eeReconnectRefreshPending
		state.e2eeReconnectPending = false
		state.e2eeReconnectRefreshPending = false
		if !pending {
			state.e2eeReconnectRunning = false
			state.e2eeReconnectMu.Unlock()
			return
		}
		if !succeeded && !nextRefresh {
			state.e2eeReconnectRunning = false
			state.e2eeReconnectMu.Unlock()
			// Avoid tight spinning when all retries just failed without a new refresh trigger.
			return
		}
		state.e2eeReconnectMu.Unlock()
		needRefresh = nextRefresh
	}
}

func waitForLightspeedReady(ctx context.Context, state *messengerRuntime, timeout time.Duration) (*messagix.Client, int64, bool) {
	if state == nil {
		return nil, 0, false
	}
	var deadline <-chan time.Time
	var timer *time.Timer
	for {
		var changed <-chan struct{}
		if state.events != nil {
			changed = state.events.Snapshot()
		}
		state.mu.RLock()
		client, status, userID := state.client, state.status, state.userID
		state.mu.RUnlock()
		if client == nil || userID <= 0 {
			if timer != nil {
				timer.Stop()
			}
			return nil, 0, false
		}
		if status == "connected" {
			if timer != nil {
				timer.Stop()
			}
			return client, userID, true
		}
		if (status != "connecting" && status != "reconnecting") || timeout <= 0 || changed == nil {
			if timer != nil {
				timer.Stop()
			}
			return nil, 0, false
		}
		if timer == nil {
			timer = time.NewTimer(timeout)
			deadline = timer.C
		}
		select {
		case <-changed:
		case <-deadline:
			timer.Stop()
			return nil, 0, false
		case <-ctx.Done():
			timer.Stop()
			return nil, 0, false
		}
	}
}

func waitForE2EEReady(ctx context.Context, state *messengerRuntime, timeout time.Duration) (*whatsmeow.Client, int64, bool) {
	if state == nil {
		return nil, 0, false
	}
	state.mu.RLock()
	client, status := state.client, state.status
	waClient, selfUserID, owner, ownerClient := state.waClient, state.userID, state.waClientUserID, state.waClientOwnerClient
	state.mu.RUnlock()
	if selfUserID <= 0 {
		return nil, 0, false
	}
	if waClient != nil && owner == selfUserID && (client == nil || ownerClient == nil || ownerClient == client) && waClient.IsConnected() && waClient.IsLoggedIn() {
		return waClient, selfUserID, true
	}
	if client == nil || timeout <= 0 {
		return nil, 0, false
	}

	waitCtx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()

	if status == "connecting" || status == "reconnecting" {
		liveClient, liveUserID, ok := waitForLightspeedReady(waitCtx, state, timeout)
		if !ok {
			return nil, 0, false
		}
		client, selfUserID = liveClient, liveUserID
	} else if status != "connected" {
		return nil, 0, false
	}

	// If whatsmeow is already attached to the current client and simply auto-reconnecting,
	// give it a short grace period before tearing it down and recreating it.
	state.mu.RLock()
	waClient, owner, ownerClient = state.waClient, state.waClientUserID, state.waClientOwnerClient
	state.mu.RUnlock()
	if waClient != nil && owner == selfUserID && ownerClient == client {
		if waClient.IsConnected() && waClient.IsLoggedIn() {
			return waClient, selfUserID, true
		}
		grace := min(4*time.Second, timeout/2)
		if grace > 0 {
			graceTimer := time.NewTimer(grace)
			ticker := time.NewTicker(250 * time.Millisecond)
			waiting := true
			for waiting {
				var changed <-chan struct{}
				if state.events != nil {
					changed = state.events.Snapshot()
				}
				state.mu.RLock()
				curWA, curOwner, curOwnerClient, curUser := state.waClient, state.waClientUserID, state.waClientOwnerClient, state.userID
				state.mu.RUnlock()
				if curUser != selfUserID {
					graceTimer.Stop()
					ticker.Stop()
					return nil, 0, false
				}
				if curWA != nil && curOwner == selfUserID && curOwnerClient == client && curWA.IsConnected() && curWA.IsLoggedIn() {
					graceTimer.Stop()
					ticker.Stop()
					return curWA, selfUserID, true
				}
				if curWA == nil {
					break
				}
				select {
				case <-changed:
				case <-ticker.C:
				case <-graceTimer.C:
					waiting = false
				case <-waitCtx.Done():
					graceTimer.Stop()
					ticker.Stop()
					return nil, 0, false
				}
			}
			graceTimer.Stop()
			ticker.Stop()
		}
	}

	if state.db == nil || state.waStore == nil {
		return nil, 0, false
	}

	state.historyMu.Lock()
	_, err := getOrRegisterE2EEDevice(waitCtx, state, client, selfUserID)
	state.historyMu.Unlock()
	if err != nil {
		state.recordDiagnosticError("e2ee_on_demand_connect", err)
		return nil, 0, false
	}

	state.mu.RLock()
	waClient, owner, ownerClient = state.waClient, state.waClientUserID, state.waClientOwnerClient
	state.mu.RUnlock()
	if waClient != nil && owner == selfUserID && ownerClient == client && waClient.IsConnected() && waClient.IsLoggedIn() {
		return waClient, selfUserID, true
	}
	return nil, 0, false
}

func waitForConversationConnection(ctx context.Context, state *messengerRuntime, isE2EE bool) (*messagix.Client, *whatsmeow.Client, int64, bool) {
	if isE2EE {
		waClient, selfUserID, ok := waitForE2EEReady(ctx, state, 10*time.Second)
		return nil, waClient, selfUserID, ok
	}
	client, selfUserID, ok := waitForLightspeedReady(ctx, state, 8*time.Second)
	return client, nil, selfUserID, ok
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
