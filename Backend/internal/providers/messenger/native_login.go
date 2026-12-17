package messenger

import (
	"context"
	"net/http"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/cookies"
	"go.mau.fi/mautrix-meta/pkg/messagix/types"
	"maunium.net/go/mautrix/bridgev2"
)

func cancelInFlightNativeLogin(state *messengerRuntime) {
	state.mu.Lock()
	cancel := state.pendingLoginCancel
	state.mu.Unlock()
	if cancel != nil {
		cancel(bridgev2.ErrLoginStepCancelled)
	}
}

func resolveNativeLoginPlatform(c *cookies.Cookies, nativeSession *types.NativeSession) string {
	if nativeSession != nil {
		return types.MessengerLiteAndroid.String()
	}
	if c != nil && c.Platform.IsMessenger() && !c.Platform.IsMessengerLite() {
		return c.Platform.String()
	}
	return types.Messenger.String()
}

func registerNativeLoginCancelRoute(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("POST /v1/login/native/cancel", func(w http.ResponseWriter, _ *http.Request) {
		cancelInFlightNativeLogin(state)
		state.loginMu.Lock()
		state.mu.Lock()
		pending := state.pendingLogin
		state.pendingLogin = nil
		state.pendingLoginStarted = false
		state.pendingLoginStep = nil
		state.pendingLoginCancel = nil
		state.mu.Unlock()
		if pending != nil {
			pending.Disconnect()
		}
		state.loginMu.Unlock()
		writeJSON(w, map[string]string{"state": "cancelled"})
	})

	mux.HandleFunc("POST /v1/login/native/back", func(w http.ResponseWriter, r *http.Request) {
		cancelInFlightNativeLogin(state)
		state.loginMu.Lock()
		defer state.loginMu.Unlock()

		state.mu.RLock()
		pending := state.pendingLogin
		state.mu.RUnlock()
		if pending == nil || pending.MessengerLite == nil {
			writeAPIErrorEnvelope(w, http.StatusConflict, "no_pending_login", "No active sign-in flow to go back from.")
			return
		}

		ctx, cancel := context.WithTimeout(r.Context(), 45*time.Second)
		defer cancel()

		if err := pending.MessengerLite.CancelLoginStep(ctx); err != nil {
			writeNativeLoginFailure(w, err, http.StatusBadRequest, "Unable to go back from the current verification step.")
			return
		}
		step, _, err := pending.MessengerLite.DoLoginSteps(ctx, nil)
		if err != nil {
			writeNativeLoginFailure(w, err, http.StatusUnauthorized, "Unable to load the previous sign-in step.")
			return
		}
		state.mu.Lock()
		state.pendingLoginStep = step
		state.mu.Unlock()
		writeJSON(w, map[string]any{"state": "input_required", "step": step})
	})
}
