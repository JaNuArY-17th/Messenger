package messenger

import (
	"context"
	"encoding/json"
	"messenger-native/backend/internal/domain"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix"
)

func TestWaitForLightspeedReadyRecoversDuringTransientReconnect(t *testing.T) {
	client := &messagix.Client{}
	state := &messengerRuntime{
		client: client,
		userID: 42,
		status: "reconnecting",
		events: eventstore.New(),
	}
	go func() {
		time.Sleep(40 * time.Millisecond)
		setMessengerConnectionStatusForClient(state, client, 42, "connected")
	}()
	start := time.Now()
	gotClient, gotUserID, ok := waitForLightspeedReady(context.Background(), state, 2*time.Second)
	if !ok || gotClient != client || gotUserID != 42 {
		t.Fatalf("waitForLightspeedReady = (%v, %d, %v), want connected client", gotClient, gotUserID, ok)
	}
	if time.Since(start) > time.Second {
		t.Fatalf("waitForLightspeedReady took too long: %v", time.Since(start))
	}
}

func TestWaitForLightspeedReadyFailsFastWhenErrorOrDisconnected(t *testing.T) {
	client := &messagix.Client{}
	for _, tc := range []struct {
		name   string
		client *messagix.Client
		status string
	}{
		{"nil_client", nil, "reconnecting"},
		{"error", client, "error"},
		{"disconnected", client, "disconnected"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			state := &messengerRuntime{
				client: tc.client,
				userID: 42,
				status: tc.status,
				events: eventstore.New(),
			}
			start := time.Now()
			_, _, ok := waitForLightspeedReady(context.Background(), state, 2*time.Second)
			if ok {
				t.Fatalf("expected false for %s", tc.name)
			}
			if time.Since(start) > 200*time.Millisecond {
				t.Fatalf("expected fail-fast for %s, took %v", tc.name, time.Since(start))
			}
		})
	}
}

func TestEventRouteLongPollReturnsImmediatelyOnStatusChange(t *testing.T) {
	state := newEventRouteTestState(t)
	state.status = "connected"
	mux := http.NewServeMux()
	registerEventRoute(mux, state)

	go func() {
		time.Sleep(50 * time.Millisecond)
		setMessengerConnectionStatus(state, "error")
	}()

	start := time.Now()
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest("GET", "/v1/events?after=0&wait=5", nil))
	elapsed := time.Since(start)

	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200: %s", recorder.Code, recorder.Body.String())
	}
	if elapsed > time.Second {
		t.Fatalf("long-poll did not wake immediately on status change: elapsed=%v", elapsed)
	}
	var response domain.SyncEventResponse
	if err := json.Unmarshal(recorder.Body.Bytes(), &response); err != nil {
		t.Fatal(err)
	}
	if response.ConnectionStatus != "error" {
		t.Fatalf("connectionStatus = %q, want error", response.ConnectionStatus)
	}
}

func TestWaitForE2EEReadyFailsFastWithoutLiveClient(t *testing.T) {
	state := &messengerRuntime{
		userID: 42,
		status: "connected",
		events: eventstore.New(),
	}
	start := time.Now()
	_, _, ok := waitForE2EEReady(context.Background(), state, 2*time.Second)
	if ok {
		t.Fatal("expected false when client and waClient are nil")
	}
	if time.Since(start) > 200*time.Millisecond {
		t.Fatalf("expected fail-fast, took %v", time.Since(start))
	}
}

func TestE2EESenderForActionsReadsUserIDWithoutRace(t *testing.T) {
	override := &captureE2EESender{}
	state := &messengerRuntime{
		userID:                   42,
		status:                   "connected",
		events:                   eventstore.New(),
		e2eeActionSenderOverride: override,
	}
	done := make(chan struct{})
	go func() {
		defer close(done)
		for i := range 200 {
			state.mu.Lock()
			state.userID = int64(42 + i%2)
			state.mu.Unlock()
		}
	}()
	for range 200 {
		sender, userID, ok := state.e2eeSenderForActions(context.Background())
		if !ok || sender != override || (userID != 42 && userID != 43) {
			t.Fatalf("unexpected e2eeSenderForActions result: (%v, %d, %v)", sender, userID, ok)
		}
	}
	<-done
}
