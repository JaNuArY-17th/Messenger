package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

type captureGroupExecutor struct {
	tasks    []socket.Task
	response *table.LSTable
	err      error
}

func (f *captureGroupExecutor) ExecuteTasks(_ context.Context, tasks ...socket.Task) (*table.LSTable, error) {
	f.tasks = append(f.tasks, tasks...)
	return f.response, f.err
}

func newGroupTestState(t *testing.T) (*messengerRuntime, *sql.DB) {
	t.Helper()
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	schema := `
CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', snippet TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, unread INTEGER NOT NULL DEFAULT 0, folder TEXT NOT NULL DEFAULT 'inbox', last_read_at INTEGER NOT NULL DEFAULT 0, is_group INTEGER NOT NULL DEFAULT 0, is_e2ee INTEGER NOT NULL DEFAULT 0);
CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0);
CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL);`
	if _, err := db.Exec(schema); err != nil {
		t.Fatal(err)
	}
	state := &messengerRuntime{db: db, status: "connected", client: &messagix.Client{}, events: eventstore.New()}
	return state, db
}

func TestCreateGroupSendsTaskAndReturnsRealThreadID(t *testing.T) {
	state, _ := newGroupTestState(t)
	executor := &captureGroupExecutor{response: &table.LSTable{
		LSReplaceOptimisticThread: []*table.LSReplaceOptimisticThread{{ThreadKey1: 0, ThreadKey2: 0}},
	}}
	state.groupTaskExecutor = executor
	mux := http.NewServeMux()
	registerGroupManagementRoutes(mux, state)

	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/groups", strings.NewReader(`{"participantIDs":[111,222,111]}`)))
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if len(executor.tasks) != 1 {
		t.Fatalf("expected 1 task, got %d", len(executor.tasks))
	}
	task, ok := executor.tasks[0].(*socket.CreateGroupTask)
	if !ok {
		t.Fatalf("task type = %T", executor.tasks[0])
	}
	if len(task.Participants) != 2 || task.Participants[0] != 111 || task.Participants[1] != 222 {
		t.Fatalf("participants = %v, want deduped [111 222]", task.Participants)
	}
	if task.SendPayload.Source != 0 || task.SendPayload.SendType != 8 || task.SendPayload.OTID == "" || task.SendPayload.ThreadID <= 0 {
		t.Fatalf("payload = %+v", task.SendPayload)
	}
	var payload map[string]any
	_ = json.Unmarshal(recorder.Body.Bytes(), &payload)
	if payload["threadID"] == nil || payload["threadID"] == "" {
		t.Fatalf("response missing threadID: %v", payload)
	}
}

func TestCreateGroupServerRejection(t *testing.T) {
	state, _ := newGroupTestState(t)
	executor := &captureGroupExecutor{response: &table.LSTable{
		LSIssueNewError: []*table.LSIssueNewError{{ErrorMessage: "nope"}},
	}}
	state.groupTaskExecutor = executor
	mux := http.NewServeMux()
	registerGroupManagementRoutes(mux, state)

	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/groups", strings.NewReader(`{"participantIDs":[111]}`)))
	if recorder.Code != http.StatusForbidden {
		t.Fatalf("status = %d, want 403", recorder.Code)
	}
}

func TestCreateGroupValidation(t *testing.T) {
	state, _ := newGroupTestState(t)
	executor := &captureGroupExecutor{}
	state.groupTaskExecutor = executor
	mux := http.NewServeMux()
	registerGroupManagementRoutes(mux, state)

	for _, body := range []string{`{"participantIDs":[]}`, `{"participantIDs":[0]}`, `{"participantIDs":[-5]}`, `{}`} {
		recorder := httptest.NewRecorder()
		mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/groups", strings.NewReader(body)))
		if recorder.Code != http.StatusBadRequest {
			t.Fatalf("body %q: status = %d, want 400", body, recorder.Code)
		}
	}
	if len(executor.tasks) != 0 {
		t.Fatalf("no tasks expected, got %d", len(executor.tasks))
	}
}

func TestAddParticipantsTask(t *testing.T) {
	state, _ := newGroupTestState(t)
	executor := &captureGroupExecutor{}
	state.groupTaskExecutor = executor
	mux := http.NewServeMux()
	registerGroupManagementRoutes(mux, state)

	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/threads/42/participants", strings.NewReader(`{"contactIDs":[111,222,111]}`)))
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	task, ok := executor.tasks[0].(*socket.AddParticipantsTask)
	if !ok {
		t.Fatalf("task type = %T", executor.tasks[0])
	}
	if task.ThreadKey != 42 || task.SyncGroup != 1 || len(task.ContactIDs) != 2 {
		t.Fatalf("task = %+v", task)
	}
}

func TestRemoveParticipantTask(t *testing.T) {
	state, _ := newGroupTestState(t)
	executor := &captureGroupExecutor{}
	state.groupTaskExecutor = executor
	mux := http.NewServeMux()
	registerGroupManagementRoutes(mux, state)

	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodDelete, "/v1/threads/42/participants/111", nil))
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	task, ok := executor.tasks[0].(*socket.RemoveParticipantTask)
	if !ok {
		t.Fatalf("task type = %T", executor.tasks[0])
	}
	if task.ThreadID != 42 || task.ContactID != 111 {
		t.Fatalf("task = %+v", task)
	}
}

func TestUpdateAdminTask(t *testing.T) {
	state, _ := newGroupTestState(t)
	executor := &captureGroupExecutor{}
	state.groupTaskExecutor = executor
	mux := http.NewServeMux()
	registerGroupManagementRoutes(mux, state)

	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPut, "/v1/threads/42/participants/111/admin", strings.NewReader(`{"isAdmin":true}`)))
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	task, ok := executor.tasks[0].(*socket.UpdateAdminTask)
	if !ok {
		t.Fatalf("task type = %T", executor.tasks[0])
	}
	if task.ThreadKey != 42 || task.ContactID != 111 || task.IsAdmin != 1 {
		t.Fatalf("task = %+v", task)
	}
}

func TestBlockUserTask(t *testing.T) {
	state, _ := newGroupTestState(t)
	executor := &captureGroupExecutor{response: &table.LSTable{
		LSResetUserBlockStatus: []*table.LSResetUserBlockStatus{{ContactID: 111, Success: true}},
	}}
	state.groupTaskExecutor = executor
	mux := http.NewServeMux()
	registerGroupManagementRoutes(mux, state)

	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/users/111/block", strings.NewReader(`{"block":true}`)))
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	task, ok := executor.tasks[0].(*socket.SetUserBlockStatusTask)
	if !ok {
		t.Fatalf("task type = %T", executor.tasks[0])
	}
	if task.BlockeeID != 111 || task.UserBlockAction != 1 || task.RequestID == "" {
		t.Fatalf("task = %+v", task)
	}
}

func TestBlockUserServerRejection(t *testing.T) {
	state, _ := newGroupTestState(t)
	executor := &captureGroupExecutor{response: &table.LSTable{
		LSResetUserBlockStatus: []*table.LSResetUserBlockStatus{{ContactID: 111, Success: false}},
	}}
	state.groupTaskExecutor = executor
	mux := http.NewServeMux()
	registerGroupManagementRoutes(mux, state)

	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/users/111/block", strings.NewReader(`{"block":true}`)))
	if recorder.Code != http.StatusForbidden {
		t.Fatalf("status = %d, want 403", recorder.Code)
	}
}

func TestGroupRoutesDisconnected(t *testing.T) {
	state, _ := newGroupTestState(t)
	state.status = "disconnected"
	state.groupTaskExecutor = &captureGroupExecutor{}
	mux := http.NewServeMux()
	registerGroupManagementRoutes(mux, state)

	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/groups", strings.NewReader(`{"participantIDs":[111]}`)))
	if recorder.Code != http.StatusServiceUnavailable {
		t.Fatalf("status = %d, want 503", recorder.Code)
	}
}
