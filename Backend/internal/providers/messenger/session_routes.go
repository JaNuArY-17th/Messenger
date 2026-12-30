package messenger

import (
	"context"
	"database/sql"
	"net/http"
	"strconv"

	"go.mau.fi/mautrix-meta/pkg/messagix/types"
	"messenger-native/backend/internal/providers/messenger/storage/accounts"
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
		state.syncCoordinator.cancel()
		state.loginMu.Lock()
		state.syncCoordinator.cancel()
		state.clientEventMu.Lock()
		state.mu.Lock()
		client, pending, e2eeClient := state.client, state.pendingLogin, state.waClient
		state.client, state.pendingLogin = nil, nil
		state.waClient = nil
		state.waClientUserID = 0
		state.waClientOwnerClient = nil
		state.pendingLoginStarted = false
		state.pendingLoginStep = nil
		state.pendingLoginCancel = nil
		state.status, state.userID, state.name, state.avatarURL = "disconnected", 0, "", ""
		state.mu.Unlock()
		state.clientEventMu.Unlock()
		cancelThreadBackfill(state)
		resetHydrationCooldowns(state)
		resetHeadGapState(state)
		if state.db != nil {
			_ = clearHistoryAndBackfillState(context.Background(), state.db)
			_ = accounts.ClearAccountData(context.Background(), state.db)
		}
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
		writeJSON(w, map[string]string{"state": "signed_out"})
	})
}

func registerSyncRoute(mux *http.ServeMux, state *messengerRuntime, db *sql.DB) {
	mux.HandleFunc("POST /v1/sync", func(w http.ResponseWriter, r *http.Request) {
		state.mu.RLock()
		client, userID := state.client, state.userID
		state.mu.RUnlock()
		if client == nil || userID <= 0 {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		err := state.syncCoordinator.run(r.Context(), userID, func(ctx context.Context) error {
			return recoverMessengerSync(ctx, state, client, userID)
		})
		if err != nil {
			logSyncFailure(r.Header.Get("X-Request-ID"), err)
			writeSyncFailure(w, err)
			return
		}
		writeJSON(w, map[string]string{"state": "synced"})
	})
}
