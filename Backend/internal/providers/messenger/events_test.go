package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"messenger-native/backend/internal/domain"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	_ "modernc.org/sqlite"
)

func newEventRouteTestState(t *testing.T) *messengerRuntime {
	t.Helper()
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL)`); err != nil {
		t.Fatal(err)
	}
	return &messengerRuntime{db: db, events: eventstore.New()}
}

func TestEventRouteWakesOnCommittedDelta(t *testing.T) {
	state := newEventRouteTestState(t)
	mux := http.NewServeMux()
	registerEventRoute(mux, state)
	result := make(chan *httptest.ResponseRecorder, 1)
	request := httptest.NewRequest("GET", "/v1/events?after=0&limit=10&wait=10", nil)
	started := time.Now()
	go func() {
		recorder := httptest.NewRecorder()
		mux.ServeHTTP(recorder, request)
		result <- recorder
	}()
	time.Sleep(25 * time.Millisecond)
	if _, err := state.db.ExecContext(context.Background(), `INSERT INTO sync_events (thread_id) VALUES ('thread-42')`); err != nil {
		t.Fatal(err)
	}
	state.events.Notify()
	select {
	case recorder := <-result:
		if recorder.Code != 200 {
			t.Fatalf("event route status = %d, want 200: %s", recorder.Code, recorder.Body.String())
		}
		var response domain.SyncEventResponse
		if err := json.Unmarshal(recorder.Body.Bytes(), &response); err != nil {
			t.Fatal(err)
		}
		if len(response.Events) != 1 || response.Events[0].ThreadID != "thread-42" || response.Cursor != 1 {
			t.Fatalf("event response = %#v, want sequence 1 for thread-42", response)
		}
		if elapsed := time.Since(started); elapsed > time.Second {
			t.Fatalf("subscriber wake took %s, want under 1s", elapsed)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("long-poll did not wake after event commit")
	}
}

func TestEventRouteRequiresSnapshotWhenCursorExpired(t *testing.T) {
	state := newEventRouteTestState(t)
	if _, err := state.db.Exec(`INSERT INTO sync_events (sequence, thread_id) VALUES (10, 'thread-10')`); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	registerEventRoute(mux, state)
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest("GET", "/v1/events?after=1", nil))
	if recorder.Code != 200 {
		t.Fatalf("event route status = %d, want 200: %s", recorder.Code, recorder.Body.String())
	}
	var response domain.SyncEventResponse
	if err := json.Unmarshal(recorder.Body.Bytes(), &response); err != nil {
		t.Fatal(err)
	}
	if !response.ResetRequired || response.Cursor != 10 {
		t.Fatalf("expired cursor response = %#v, want reset at cursor 10", response)
	}
}

func TestEventRouteWakesWhenConnectionStatusChanges(t *testing.T) {
	state := newEventRouteTestState(t)
	state.status = "reconnecting"
	waiter := state.events.Snapshot()
	setMessengerConnectionStatus(state, "connected")
	select {
	case <-waiter:
	default:
		t.Fatal("connection status change did not wake event subscribers")
	}
	mux := http.NewServeMux()
	registerEventRoute(mux, state)
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest("GET", "/v1/events?after=0", nil))
	if recorder.Code != http.StatusOK {
		t.Fatalf("event route status = %d, want 200: %s", recorder.Code, recorder.Body.String())
	}
	var response domain.SyncEventResponse
	if err := json.Unmarshal(recorder.Body.Bytes(), &response); err != nil {
		t.Fatal(err)
	}
	if response.ConnectionStatus != "connected" || len(response.Events) != 0 {
		t.Fatalf("status-only event response = %#v, want connected status and no thread events", response)
	}
}

func TestStaleMessengerClientCannotChangeActiveConnectionStatus(t *testing.T) {
	activeClient := &messagix.Client{}
	staleClient := &messagix.Client{}
	state := &messengerRuntime{client: activeClient, userID: 42, status: "connected", events: eventstore.New()}
	waiter := state.events.Snapshot()

	if setMessengerConnectionStatusForClient(state, staleClient, 7, "error") {
		t.Fatal("stale client changed the active connection status")
	}
	if state.status != "connected" {
		t.Fatalf("status = %q, want connected", state.status)
	}
	select {
	case <-waiter:
		t.Fatal("stale client unexpectedly notified event subscribers")
	default:
	}
}

func TestEventCursorRouteReturnsCurrentCommittedSequence(t *testing.T) {
	state := newEventRouteTestState(t)
	if _, err := state.db.Exec(`INSERT INTO sync_events (sequence, thread_id) VALUES (7, 'thread-7')`); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	registerEventRoute(mux, state)
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest("GET", "/v1/events/cursor", nil))
	if recorder.Code != http.StatusOK {
		t.Fatalf("event cursor status = %d, want 200: %s", recorder.Code, recorder.Body.String())
	}
	var response struct {
		Cursor int64 `json:"cursor"`
	}
	if err := json.Unmarshal(recorder.Body.Bytes(), &response); err != nil {
		t.Fatal(err)
	}
	if response.Cursor != 7 {
		t.Fatalf("event cursor = %d, want 7", response.Cursor)
	}
}
