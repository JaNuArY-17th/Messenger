package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"messenger-native/backend/internal/infrastructure/httpapi"
	"messenger-native/backend/internal/providers/messenger/storage/accounts"
	"net/http"
	"strconv"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/cookies"
	"go.mau.fi/mautrix-meta/pkg/messagix/httpclient"
	"go.mau.fi/mautrix-meta/pkg/messagix/types"
	"maunium.net/go/mautrix/bridgev2"
)

func registerNativeLoginRoute(mux *http.ServeMux, state *messengerRuntime, db *sql.DB) {
	mux.HandleFunc("POST /v1/login/native/steps", func(w http.ResponseWriter, r *http.Request) {
		var input struct {
			UserInput map[string]string `json:"userInput"`
			Reset     bool              `json:"reset"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 64*1024)
		if err := json.NewDecoder(r.Body).Decode(&input); err != nil {
			http.Error(w, "invalid login request", http.StatusBadRequest)
			return
		}
		if input.Reset {
			cancelInFlightNativeLogin(state)
		}
		state.syncCoordinator.cancel()
		state.loginMu.Lock()
		defer state.loginMu.Unlock()
		if input.Reset {
			state.mu.Lock()
			previousPending := state.pendingLogin
			state.pendingLogin = nil
			state.pendingLoginStarted = false
			state.pendingLoginStep = nil
			state.mu.Unlock()
			if previousPending != nil {
				previousPending.Disconnect()
			}
		}
		state.mu.RLock()
		loginClient, loginStarted, lastStep := state.pendingLogin, state.pendingLoginStarted, state.pendingLoginStep
		state.mu.RUnlock()
		if loginClient == nil {
			loginClient = newMessagixClient(&cookies.Cookies{Platform: types.MessengerLiteAndroid}, newMessagixLogger())
			state.mu.Lock()
			state.pendingLogin = loginClient
			state.pendingLoginStarted = false
			state.pendingLoginStep = nil
			state.mu.Unlock()
			loginStarted = false
			lastStep = nil
		}
		waitCtx, cancelWait := context.WithCancelCause(r.Context())
		ctx, cancelTimeout := context.WithTimeout(waitCtx, 70*time.Second)
		state.mu.Lock()
		state.pendingLoginCancel = cancelWait
		state.mu.Unlock()
		defer func() {
			state.mu.Lock()
			state.pendingLoginCancel = nil
			state.mu.Unlock()
			cancelTimeout()
			cancelWait(nil)
		}()
		var step *bridgev2.LoginStep
		var newCookies *cookies.Cookies
		var err error
		if !loginStarted {
			step, newCookies, err = loginClient.MessengerLite.DoLoginSteps(ctx, nil)
			state.mu.Lock()
			state.pendingLoginStarted = true
			state.mu.Unlock()
			if err == nil && step != nil && hasCredentialFields(step) && input.UserInput["username"] != "" && input.UserInput["password"] != "" {
				step, newCookies, err = loginClient.MessengerLite.DoLoginSteps(ctx, input.UserInput)
			}
		} else {
			step, newCookies, err = loginClient.MessengerLite.DoLoginSteps(ctx, input.UserInput)
		}
		if err != nil {
			if errors.Is(context.Cause(ctx), bridgev2.ErrLoginStepCancelled) || errors.Is(err, bridgev2.ErrLoginStepCancelled) {
				writeJSON(w, map[string]string{"state": "cancelled"})
				return
			}
			if errors.Is(err, context.DeadlineExceeded) && lastStep != nil && lastStep.Type == bridgev2.LoginStepTypeDisplayAndWait {
				writeJSON(w, map[string]any{"state": "waiting", "step": lastStep})
				return
			}
			writeNativeLoginFailure(w, err, http.StatusUnauthorized, "Native Messenger sign-in failed.")
			return
		}
		if step != nil {
			state.mu.Lock()
			state.pendingLoginStep = step
			state.mu.Unlock()
			writeJSON(w, map[string]any{"state": "input_required", "step": step})
			return
		}
		if newCookies == nil {
			http.Error(w, "native login returned no session", http.StatusUnauthorized)
			return
		}
		loginClient.GetCookies().UpdateValues(newCookies.GetAll())
		account, initialTable, err := loginClient.LoadMessagesPage(ctx)
		if err != nil {
			writeNativeLoginFailure(w, err, http.StatusBadGateway, "Messenger inbox could not be loaded after sign-in.")
			return
		}
		// Retire the previous session before changing the shared account database.
		retireMessengerAccountForSwitch(state, account.GetFBID())
		if err := accounts.Prepare(ctx, db, strconv.FormatInt(account.GetFBID(), 10)); err != nil {
			http.Error(w, "failed to prepare account storage", http.StatusInternalServerError)
			return
		}
		if err := persistTable(ctx, db, initialTable, state.events); err != nil {
			http.Error(w, "failed to store initial inbox", http.StatusInternalServerError)
			return
		}
		state.clientEventMu.Lock()
		state.mu.Lock()
		previousClient := state.client
		previousE2EEClient := state.waClient
		state.waClient = nil
		state.waClientUserID = 0
		state.waClientOwnerClient = nil
		state.client = loginClient
		state.pendingLogin = nil
		state.pendingLoginStarted = false
		state.pendingLoginStep = nil
		state.status = "connecting"
		state.userID = account.GetFBID()
		state.name = account.GetName()
		state.avatarURL = account.GetAvatarURL()
		state.mu.Unlock()
		state.clientEventMu.Unlock()
		persistSelfContact(ctx, db, account)
		if previousClient != nil {
			previousClient.Disconnect()
		}
		if previousE2EEClient != nil {
			previousE2EEClient.Disconnect()
		}
		loginClient.SetEventHandler(func(eventCtx context.Context, event any) {
			handleClientEvent(eventCtx, state, loginClient, account.GetFBID(), event)
		})
		if err := loginClient.Connect(context.Background()); err != nil {
			loginClient.Disconnect()
			state.mu.Lock()
			state.client = nil
			state.userID = 0
			state.name = ""
			state.avatarURL = ""
			state.status = "error"
			state.mu.Unlock()
			http.Error(w, "Messenger connection failed", http.StatusBadGateway)
			return
		}
		nativeSession := loginClient.MessengerLite.GetNativeSession()
		platform := resolveNativeLoginPlatform(newCookies, nativeSession)
		writeJSON(w, map[string]any{
			"state":              "connected",
			"userID":             account.GetFBID(),
			"name":               account.GetName(),
			"username":           account.GetUsername(),
			"avatarURL":          account.GetAvatarURL(),
			"platform":           platform,
			"cookies":            newCookies.GetAll(),
			"nativeSession":      nativeSession,
			"initialTableLoaded": initialTable != nil,
		})
	})
}

func registerCookieLoginRoute(mux *http.ServeMux, state *messengerRuntime, db *sql.DB) {
	mux.HandleFunc("POST /v1/login/cookies", func(w http.ResponseWriter, r *http.Request) {
		var input struct {
			Platform      string               `json:"platform"`
			Cookies       map[string]string    `json:"cookies"`
			NativeSession *types.NativeSession `json:"nativeSession"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 64*1024)
		if err := json.NewDecoder(r.Body).Decode(&input); err != nil {
			http.Error(w, "invalid login request", http.StatusBadRequest)
			return
		}
		platform := types.PlatformFromString(input.Platform)
		if !platform.IsMessenger() || len(input.Cookies) == 0 {
			http.Error(w, "supported Messenger platform and cookies are required", http.StatusBadRequest)
			return
		}
		if platform.IsMessengerLite() && input.NativeSession == nil {
			http.Error(w, "native Messenger Lite session is required", http.StatusBadRequest)
			return
		}
		cookieJar := &cookies.Cookies{Platform: platform}
		cookieValues := make(map[cookies.MetaCookieName]string, len(input.Cookies))
		for name, value := range input.Cookies {
			if value != "" {
				cookieValues[cookies.MetaCookieName(name)] = value
			}
		}
		cookieJar.UpdateValues(cookieValues)
		if missing := cookieJar.GetMissingCookieNames(); len(missing) > 0 {
			http.Error(w, "missing required session cookies", http.StatusBadRequest)
			return
		}
		client := newMessagixClient(cookieJar, newMessagixLogger())
		if platform.IsMessengerLite() && client.MessengerLite != nil {
			client.MessengerLite.SetNativeSession(input.NativeSession)
		}
		state.syncCoordinator.cancel()
		state.loginMu.Lock()
		defer state.loginMu.Unlock()
		ctx, cancel := context.WithTimeout(r.Context(), 90*time.Second)
		defer cancel()
		account, initialTable, err := client.LoadMessagesPage(ctx)
		if err != nil {
			cookieNames := cookieJar.GetNames()
			client.Disconnect()
			writeCookieLoginVerificationError(w, r.Header.Get("X-Request-ID"), err, cookieNames)
			return
		}
		// Retire the previous session before changing the shared account database.
		retireMessengerAccountForSwitch(state, account.GetFBID())
		if err := accounts.Prepare(ctx, db, strconv.FormatInt(account.GetFBID(), 10)); err != nil {
			client.Disconnect()
			http.Error(w, "failed to prepare account storage", http.StatusInternalServerError)
			return
		}
		if err := persistTable(ctx, db, initialTable, state.events); err != nil {
			client.Disconnect()
			http.Error(w, "failed to store initial inbox", http.StatusInternalServerError)
			return
		}
		state.clientEventMu.Lock()
		state.mu.Lock()
		previousClient := state.client
		previousE2EEClient := state.waClient
		state.waClient = nil
		state.waClientUserID = 0
		state.waClientOwnerClient = nil
		state.client = client
		state.status = "connecting"
		state.userID = account.GetFBID()
		state.name = account.GetName()
		state.avatarURL = account.GetAvatarURL()
		state.mu.Unlock()
		state.clientEventMu.Unlock()
		persistSelfContact(ctx, db, account)
		if previousClient != nil {
			previousClient.Disconnect()
		}
		if previousE2EEClient != nil {
			previousE2EEClient.Disconnect()
		}
		client.SetEventHandler(func(eventCtx context.Context, event any) {
			handleClientEvent(eventCtx, state, client, account.GetFBID(), event)
		})
		if err := client.Connect(context.Background()); err != nil {
			client.Disconnect()
			state.mu.Lock()
			state.client = nil
			state.userID = 0
			state.name = ""
			state.avatarURL = ""
			state.status = "error"
			state.mu.Unlock()
			http.Error(w, "Messenger connection failed", http.StatusBadGateway)
			return
		}
		writeJSON(w, map[string]any{"status": "connected", "userID": account.GetFBID(), "name": account.GetName(), "username": account.GetUsername(), "avatarURL": account.GetAvatarURL(), "initialTableLoaded": initialTable != nil})
	})
}

func classifyCookieLoginError(err error) (status int, category, message string) {
	switch {
	case errors.Is(err, httpclient.ErrUserIDIsZero):
		return http.StatusServiceUnavailable, "upstream_unavailable", "Session verification unavailable"
	case errors.Is(err, httpclient.ErrTokenInvalidated):
		return http.StatusUnauthorized, "session_expired", "Messenger login or inbox load failed"
	case errors.Is(err, httpclient.ErrChallengeRequired):
		return http.StatusForbidden, "challenge_required", "Messenger requires account verification"
	case errors.Is(err, httpclient.ErrCheckpointRequired):
		return http.StatusForbidden, "checkpoint_required", "Messenger requires account checkpoint verification"
	case errors.Is(err, httpclient.ErrConsentRequired):
		return http.StatusForbidden, "consent_required", "Messenger requires account consent confirmation"
	case errors.Is(err, httpclient.ErrAccountSuspended):
		return http.StatusForbidden, "account_suspended", "Messenger account is suspended"
	case errors.Is(err, httpclient.ErrRateLimited):
		return http.StatusTooManyRequests, "rate_limited", "Session verification temporarily rate limited"
	case httpapi.IsTransientSessionVerificationError(err):
		return http.StatusServiceUnavailable, "transient_network", "Session verification unavailable"
	case errors.Is(err, httpclient.ErrPageInternalServerError),
		errors.Is(err, httpclient.ErrResponseReadFailed),
		errors.Is(err, httpclient.ErrRequestFailed),
		errors.Is(err, httpclient.ErrUnexpectedError),
		errors.Is(err, httpclient.ErrVersionIDNotFound),
		errors.Is(err, httpclient.ErrTooManyRedirects):
		return http.StatusServiceUnavailable, "upstream_unavailable", "Session verification unavailable"
	default:
		return http.StatusServiceUnavailable, "unknown_upstream", "Session verification unavailable"
	}
}

func writeCookieLoginVerificationError(w http.ResponseWriter, requestID string, err error, cookieNames []string) {
	status, category, message := classifyCookieLoginError(err)
	httpapi.LogSessionVerificationFailure(requestID, category, err, cookieNames)
	http.Error(w, message, status)
}

// Called with loginMu held. A failed switch must leave the previous session
// unavailable because its database may already have been replaced.
func retireMessengerAccountForSwitch(state *messengerRuntime, next int64) {
	state.clientEventMu.Lock()
	state.mu.Lock()
	if state.userID == 0 || state.userID == next {
		state.mu.Unlock()
		state.clientEventMu.Unlock()
		return
	}
	client, encrypted := state.client, state.waClient
	state.client, state.waClient = nil, nil
	state.waClientUserID, state.userID = 0, 0
	state.waClientOwnerClient = nil
	state.status, state.name, state.avatarURL = "disconnected", "", ""
	state.mu.Unlock()
	state.clientEventMu.Unlock()
	if client != nil {
		client.Disconnect()
	}
	if encrypted != nil {
		encrypted.Disconnect()
	}
}
