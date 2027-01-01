package messenger

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/httpclient"
)

func TestSyncCoordinatorSharesWorkAndCancelsOnLogout(t *testing.T) {
	var coordinator syncCoordinator
	var calls atomic.Int32
	started := make(chan struct{})
	operation := func(ctx context.Context) error {
		calls.Add(1)
		close(started)
		<-ctx.Done()
		return ctx.Err()
	}
	done := make(chan error, 1)
	go func() { done <- coordinator.run(context.Background(), 42, operation) }()
	<-started

	// A caller can stop waiting without cancelling the shared operation.
	waitCtx, cancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer cancel()
	if err := coordinator.run(waitCtx, 42, operation); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("waiting caller: %v", err)
	}
	if err := coordinator.run(context.Background(), 99, operation); !errors.Is(err, errSyncSessionChanged) {
		t.Fatalf("different account: %v", err)
	}
	coordinator.cancel()
	if err := <-done; !errors.Is(err, context.Canceled) {
		t.Fatalf("cancelled work: %v", err)
	}
	if calls.Load() != 1 {
		t.Fatalf("work executed %d times", calls.Load())
	}
}

func TestSyncFailureResponses(t *testing.T) {
	for _, tc := range []struct {
		err    error
		status int
	}{
		{fmt.Errorf("wrapped: %w", httpclient.ErrTokenInvalidated), http.StatusUnauthorized},
		{fmt.Errorf("wrapped: %w", httpclient.ErrUserIDIsZero), http.StatusBadGateway},
		{errSyncSessionChanged, http.StatusConflict},
		{fmt.Errorf("%w: disk full", errSyncStorage), http.StatusInternalServerError},
		{context.DeadlineExceeded, http.StatusBadGateway},
		{errors.New("offline"), http.StatusBadGateway},
	} {
		w := httptest.NewRecorder()
		writeSyncFailure(w, tc.err)
		if w.Code != tc.status {
			t.Errorf("%v: got %d want %d", tc.err, w.Code, tc.status)
		}
	}
}

func TestEventCursorAheadOfDatabaseRequiresReset(t *testing.T) {
	state := newEventRouteTestState(t)
	mux := http.NewServeMux()
	registerEventRoute(mux, state)
	w := httptest.NewRecorder()
	mux.ServeHTTP(w, httptest.NewRequest("GET", "/v1/events?after=100", nil))
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), `"resetRequired":true`) || !strings.Contains(w.Body.String(), `"cursor":0`) {
		t.Fatalf("reset response: %d %s", w.Code, w.Body.String())
	}
}

func TestClassifyCookieLoginErrorTreatsUserIDZeroAsTransient(t *testing.T) {
	status, category, _ := classifyCookieLoginError(fmt.Errorf("inbox load: %w", httpclient.ErrUserIDIsZero))
	if status != http.StatusServiceUnavailable || category != "upstream_unavailable" {
		t.Fatalf("ErrUserIDIsZero: got (%d, %q), want (503, upstream_unavailable)", status, category)
	}
	status, category, _ = classifyCookieLoginError(fmt.Errorf("inbox load: %w", httpclient.ErrTokenInvalidated))
	if status != http.StatusUnauthorized || category != "session_expired" {
		t.Fatalf("ErrTokenInvalidated: got (%d, %q), want (401, session_expired)", status, category)
	}
}
