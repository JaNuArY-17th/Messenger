package messenger

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"strconv"
	"sync"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/cookies"
	"go.mau.fi/mautrix-meta/pkg/messagix/httpclient"
)

var errSyncSessionChanged = errors.New("Messenger session changed")
var errSyncStorage = errors.New("sync storage failed")

type syncFlight struct {
	account int64
	done    chan struct{}
	cancel  context.CancelFunc
	err     error
}

type syncCoordinator struct {
	mu     sync.Mutex
	flight *syncFlight
}

// A request may stop waiting without cancelling work shared by other callers.
func (s *syncCoordinator) run(ctx context.Context, account int64, operation func(context.Context) error) error {
	s.mu.Lock()
	f := s.flight
	if f != nil && f.account != account {
		s.mu.Unlock()
		return errSyncSessionChanged
	}
	if f == nil {
		workCtx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
		workCtx = context.WithValue(workCtx, accountIDContextKey{}, strconv.FormatInt(account, 10))
		f = &syncFlight{account: account, done: make(chan struct{}), cancel: cancel}
		s.flight = f
		go func(f *syncFlight) {
			defer cancel()
			err := operation(workCtx)
			s.mu.Lock()
			f.err = err
			if s.flight == f {
				s.flight = nil
			}
			close(f.done)
			s.mu.Unlock()
		}(f)
	}
	s.mu.Unlock()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-f.done:
		return f.err
	}
}

func (s *syncCoordinator) cancel() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.flight != nil {
		s.flight.cancel()
	}
}

// Load into an independent client because LoadMessagesPage replaces the
// client's sync manager. Serialize the swap with login/logout and callbacks.
func recoverMessengerSync(ctx context.Context, state *messengerRuntime, source *messagix.Client, userID int64) error {
	state.loginMu.Lock()
	defer state.loginMu.Unlock()
	state.clientEventMu.Lock()
	locked := true
	defer func() {
		if locked {
			state.clientEventMu.Unlock()
		}
	}()
	state.mu.RLock()
	current := state.client == source && state.userID == userID
	state.mu.RUnlock()
	if !current || ctx.Err() != nil {
		return errSyncSessionChanged
	}

	jar := &cookies.Cookies{Platform: source.GetPlatform()}
	jar.UpdateValues(source.GetCookies().GetAll())
	candidate := newMessagixClient(jar, newMessagixLogger())
	if source.MessengerLite != nil && candidate.MessengerLite != nil {
		candidate.MessengerLite.SetNativeSession(source.MessengerLite.GetNativeSession())
	}
	account, batch, err := candidate.LoadMessagesPage(ctx)
	if err != nil {
		return err
	}
	if account == nil || account.GetFBID() != userID || ctx.Err() != nil {
		return errSyncSessionChanged
	}
	if err := persistTable(ctx, state.db, batch, state.events); err != nil {
		return fmt.Errorf("%w: %v", errSyncStorage, err)
	}
	candidate.SetEventHandler(func(eventCtx context.Context, event any) {
		handleClientEvent(eventCtx, state, candidate, userID, event)
	})
	state.mu.Lock()
	oldStatus := state.status
	previousE2EEClient := state.waClient
	previousE2EEUserID := state.waClientUserID
	previousE2EEOwner := state.waClientOwnerClient
	state.waClient = nil
	state.waClientUserID = 0
	state.waClientOwnerClient = nil
	state.client, state.status = candidate, "connecting"
	state.mu.Unlock()
	if err := candidate.Connect(context.Background()); err != nil {
		state.mu.Lock()
		state.client, state.status = source, oldStatus
		state.waClient = previousE2EEClient
		state.waClientUserID = previousE2EEUserID
		state.waClientOwnerClient = previousE2EEOwner
		state.mu.Unlock()
		return err
	}
	cancelThreadBackfill(state)
	resetHydrationCooldowns(state)
	resetHeadGapState(state)
	resetThreadBackfillState(ctx, state.db, userID)
	state.clientEventMu.Unlock()
	locked = false
	source.Disconnect()
	if previousE2EEClient != nil {
		previousE2EEClient.Disconnect()
	}
	// Wait briefly for the new connection to emit ConnectedEvent so immediate
	// follow-up actions after POST /v1/sync do not hit a transient "connecting" state.
	_, _, _ = waitForLightspeedReady(ctx, state, 10*time.Second)
	return nil
}

func syncFailureKind(err error) string {
	var networkError net.Error
	switch {
	case errors.Is(err, httpclient.ErrUserIDIsZero):
		return "upstream"
	case errors.Is(err, httpclient.ErrTokenInvalidated):
		return "session_expired"
	case errors.Is(err, errSyncSessionChanged):
		return "session_changed"
	case errors.Is(err, errSyncStorage):
		return "storage"
	case errors.Is(err, context.Canceled), errors.Is(err, context.DeadlineExceeded):
		return "cancelled_or_timeout"
	case errors.As(err, &networkError) && networkError.Timeout():
		return "network_timeout"
	case errors.As(err, &networkError):
		return "network_unavailable"
	default:
		return "upstream"
	}
}

func tokenInvalidatedDetail(err error) string {
	switch {
	case errors.Is(err, httpclient.ErrUserIDIsZero):
		return "user_id_zero"
	case errors.Is(err, httpclient.ErrTokenInvalidatedRedirect):
		return "redirect"
	default:
		return "token_invalidated"
	}
}

func logSyncFailure(requestID string, err error) {
	// SDK errors may contain URLs with credentials. Log only the category and type.
	log.Printf("messenger sync request_id=%s reason=%s detail=%s error_type=%T", requestID, syncFailureKind(err), tokenInvalidatedDetail(err), err)
}

func writeSyncFailure(w http.ResponseWriter, err error) {
	switch syncFailureKind(err) {
	case "session_expired":
		http.Error(w, "Messenger session expired", http.StatusUnauthorized)
	case "session_changed":
		http.Error(w, "Messenger account changed", http.StatusConflict)
	case "storage":
		http.Error(w, "sync succeeded but local state could not be updated", http.StatusInternalServerError)
	default:
		http.Error(w, "Messenger sync failed", http.StatusBadGateway)
	}
}
