package messenger

import (
	"context"
	"database/sql"
	"net/http"
	"strconv"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/types"
)

func registerHealthRoute(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/health", func(w http.ResponseWriter, _ *http.Request) {
		state.mu.RLock()
		status := state.status
		state.mu.RUnlock()
		if status == "" {
			status = "disconnected"
		}
		writeJSON(w, healthResponse{Status: "ready", ConnectionStatus: status, Version: 1})
	})
}

func registerSessionCredentialsRoute(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/session/credentials", func(w http.ResponseWriter, r *http.Request) {
		state.mu.RLock()
		defer state.mu.RUnlock()
		client, userID := state.client, state.userID
		if client == nil || userID <= 0 {
			http.Error(w, "Messenger is not signed in", http.StatusUnauthorized)
			return
		}
		if expectedAccountID := accountIDFromContext(r.Context()); expectedAccountID != "" && expectedAccountID != strconv.FormatInt(userID, 10) {
			http.Error(w, "request account does not match the active Messenger session", http.StatusConflict)
			return
		}
		var nativeSession *types.NativeSession
		if client.MessengerLite != nil {
			nativeSession = client.MessengerLite.GetNativeSession()
		}
		writeJSON(w, map[string]any{"userID": userID, "platform": client.Platform.String(), "cookies": client.GetCookies().GetAll(), "nativeSession": nativeSession})
	})
}

func registerLogoutRoute(mux *http.ServeMux, state *messengerRuntime, db *sql.DB) {
	mux.HandleFunc("POST /v1/logout", func(w http.ResponseWriter, _ *http.Request) {
		cancelInFlightNativeLogin(state)
		state.loginMu.Lock()
		state.mu.Lock()
		client, pending, e2eeClient := state.client, state.pendingLogin, state.waClient
		state.client, state.pendingLogin = nil, nil
		state.waClient = nil
		state.waClientUserID = 0
		state.pendingLoginStarted = false
		state.pendingLoginStep = nil
		state.pendingLoginCancel = nil
		state.status, state.userID, state.name, state.avatarURL = "disconnected", 0, "", ""
		state.mu.Unlock()
		cancelThreadBackfill(state)
		resetHydrationCooldowns(state)
		state.loginMu.Unlock()
		if client != nil {
			client.Disconnect()
		}
		if e2eeClient != nil {
			e2eeClient.Disconnect()
		}
		if pending != nil && pending != client {
			pending.Disconnect()
		}
		if state.db != nil {
			_ = clearHistoryAndBackfillState(context.Background(), state.db)
		}
		writeJSON(w, map[string]string{"state": "signed_out"})
	})
}

func registerSyncRoute(mux *http.ServeMux, state *messengerRuntime, db *sql.DB) {
	mux.HandleFunc("POST /v1/sync", func(w http.ResponseWriter, r *http.Request) {
		state.mu.RLock()
		client, status, userID := state.client, state.status, state.userID
		state.mu.RUnlock()
		if client == nil || status != "connected" || userID <= 0 {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 90*time.Second)
		defer cancel()
		_, batch, err := client.LoadMessagesPage(ctx)
		if err != nil {
			http.Error(w, "Messenger sync failed", http.StatusBadGateway)
			return
		}
		if err := persistTable(ctx, db, batch, state.events); err != nil {
			http.Error(w, "sync succeeded but local state could not be updated", http.StatusInternalServerError)
			return
		}
		resetHydrationCooldowns(state)
		resetThreadBackfillState(ctx, db, userID)
		go startThreadBackfill(state, client, userID)
		go hydrateMissingContactsAsync(state)
		go runEncryptedHistoryPreviewBackfill(state, client, userID)
		go runEncryptedHistoryBackfill(state, client, userID)
		writeJSON(w, map[string]string{"state": "synced"})
	})
}
