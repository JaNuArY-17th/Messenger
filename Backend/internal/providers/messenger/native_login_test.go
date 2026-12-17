package messenger

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/cookies"
	"go.mau.fi/mautrix-meta/pkg/messagix/types"
	"maunium.net/go/mautrix/bridgev2"
)

func TestCancelNativeLoginResetsPendingStep(t *testing.T) {
	state := &messengerRuntime{pendingLoginStarted: true}
	mux := http.NewServeMux()
	registerNativeLoginCancelRoute(mux, state)
	response := httptest.NewRecorder()
	mux.ServeHTTP(response, httptest.NewRequest(http.MethodPost, "/v1/login/native/cancel", nil))
	if response.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200: %s", response.Code, response.Body.String())
	}
	var body map[string]string
	if err := json.Unmarshal(response.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if body["state"] != "cancelled" {
		t.Fatalf("state = %q, want cancelled", body["state"])
	}
	if state.pendingLogin != nil || state.pendingLoginStarted || state.pendingLoginStep != nil {
		t.Fatalf("pending login not reset: client=%v started=%v step=%v", state.pendingLogin, state.pendingLoginStarted, state.pendingLoginStep)
	}
}

func TestCancelNativeLoginUnblocksInFlightWait(t *testing.T) {
	state := &messengerRuntime{pendingLoginStarted: true}
	waitCtx, cancelWait := context.WithCancelCause(context.Background())
	state.pendingLoginCancel = cancelWait

	state.loginMu.Lock()
	waitExited := make(chan error, 1)
	go func() {
		<-waitCtx.Done()
		cause := context.Cause(waitCtx)
		state.loginMu.Unlock()
		waitExited <- cause
	}()

	mux := http.NewServeMux()
	registerNativeLoginCancelRoute(mux, state)
	done := make(chan *httptest.ResponseRecorder, 1)
	go func() {
		response := httptest.NewRecorder()
		mux.ServeHTTP(response, httptest.NewRequest(http.MethodPost, "/v1/login/native/cancel", nil))
		done <- response
	}()

	select {
	case cause := <-waitExited:
		if !errors.Is(cause, bridgev2.ErrLoginStepCancelled) {
			t.Fatalf("cancel cause = %v, want ErrLoginStepCancelled", cause)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("cancel did not unblock in-flight wait")
	}

	select {
	case response := <-done:
		if response.Code != http.StatusOK {
			t.Fatalf("status = %d, want 200: %s", response.Code, response.Body.String())
		}
	case <-time.After(2 * time.Second):
		t.Fatal("cancel route did not complete")
	}
}

func TestBackNativeLoginWithoutPendingSessionReturnsConflict(t *testing.T) {
	state := &messengerRuntime{}
	mux := http.NewServeMux()
	registerNativeLoginCancelRoute(mux, state)
	response := httptest.NewRecorder()
	mux.ServeHTTP(response, httptest.NewRequest(http.MethodPost, "/v1/login/native/back", nil))
	if response.Code != http.StatusConflict {
		t.Fatalf("status = %d, want 409: %s", response.Code, response.Body.String())
	}
}

func TestResolveNativeLoginPlatform(t *testing.T) {
	if got := resolveNativeLoginPlatform(&cookies.Cookies{Platform: types.MessengerLiteAndroid}, &types.NativeSession{AccessToken: "tok"}); got != types.MessengerLiteAndroid.String() {
		t.Fatalf("with native session: got %q, want %q", got, types.MessengerLiteAndroid.String())
	}
	if got := resolveNativeLoginPlatform(&cookies.Cookies{Platform: types.MessengerLiteAndroid}, nil); got != types.Messenger.String() {
		t.Fatalf("without native session on messenger-lite: got %q, want %q", got, types.Messenger.String())
	}
	if got := resolveNativeLoginPlatform(&cookies.Cookies{Platform: types.Facebook}, nil); got != types.Facebook.String() {
		t.Fatalf("facebook cookies without native session: got %q, want %q", got, types.Facebook.String())
	}
}
