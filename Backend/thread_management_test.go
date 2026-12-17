package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

type captureThreadMgmtExecutor struct {
	tasks []socket.Task
	err   error
}

func (f *captureThreadMgmtExecutor) ExecuteTasks(_ context.Context, tasks ...socket.Task) (*table.LSTable, error) {
	f.tasks = append(f.tasks, tasks...)
	return nil, f.err
}

func newThreadMgmtTestState(t *testing.T) (*backendState, *sql.DB) {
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
	state := &backendState{db: db, status: "connected", client: &messagix.Client{}, events: newEventNotifier()}
	return state, db
}

func TestDeleteThreadArchive(t *testing.T) {
	state, db := newThreadMgmtTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, title) VALUES ('42', 'Test Thread')`)
	executor := &captureThreadMgmtExecutor{}
	state.threadMgmtTaskExecutor = executor
	mux := http.NewServeMux()
	registerThreadManagementRoutes(mux, state)

	request := httptest.NewRequest(http.MethodDelete, "/v1/threads/42", strings.NewReader(`{"removeType":1}`))
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, request)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	var payload map[string]any
	_ = json.Unmarshal(recorder.Body.Bytes(), &payload)
	if payload["state"] != "removed" {
		t.Fatalf("state = %v", payload["state"])
	}
	if len(executor.tasks) != 1 {
		t.Fatalf("expected 1 task, got %d", len(executor.tasks))
	}
	task, ok := executor.tasks[0].(*socket.DeleteThreadTask)
	if !ok {
		t.Fatalf("task type = %T", executor.tasks[0])
	}
	if task.ThreadKey != 42 || task.RemoveType != 1 {
		t.Fatalf("task = %+v", task)
	}
	// Verify local thread removed.
	var count int
	_ = db.QueryRow(`SELECT COUNT(*) FROM threads WHERE id='42'`).Scan(&count)
	if count != 0 {
		t.Fatalf("thread still in DB, count=%d", count)
	}
}

func TestDeleteThreadDisconnected(t *testing.T) {
	state, _ := newThreadMgmtTestState(t)
	state.status = "disconnected"
	mux := http.NewServeMux()
	registerThreadManagementRoutes(mux, state)

	request := httptest.NewRequest(http.MethodDelete, "/v1/threads/42", strings.NewReader(`{}`))
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, request)
	if recorder.Code != http.StatusServiceUnavailable {
		t.Fatalf("status = %d", recorder.Code)
	}
}

func TestRenameThreadSuccess(t *testing.T) {
	state, db := newThreadMgmtTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, title) VALUES ('42', 'Old Name')`)
	executor := &captureThreadMgmtExecutor{}
	state.threadMgmtTaskExecutor = executor
	mux := http.NewServeMux()
	registerThreadManagementRoutes(mux, state)

	request := httptest.NewRequest(http.MethodPut, "/v1/threads/42/name", strings.NewReader(`{"name":"New Group Name"}`))
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, request)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	var payload map[string]string
	_ = json.Unmarshal(recorder.Body.Bytes(), &payload)
	if payload["state"] != "renamed" {
		t.Fatalf("state = %q", payload["state"])
	}
	if len(executor.tasks) != 1 {
		t.Fatalf("expected 1 task, got %d", len(executor.tasks))
	}
	task, ok := executor.tasks[0].(*socket.RenameThreadTask)
	if !ok {
		t.Fatalf("task type = %T", executor.tasks[0])
	}
	if task.ThreadKey != 42 || task.ThreadName != "New Group Name" {
		t.Fatalf("task = %+v", task)
	}
	// Verify local title updated.
	var title string
	_ = db.QueryRow(`SELECT title FROM threads WHERE id='42'`).Scan(&title)
	if title != "New Group Name" {
		t.Fatalf("title = %q", title)
	}
}

func TestRenameThreadEmptyName(t *testing.T) {
	state, _ := newThreadMgmtTestState(t)
	mux := http.NewServeMux()
	registerThreadManagementRoutes(mux, state)

	request := httptest.NewRequest(http.MethodPut, "/v1/threads/42/name", strings.NewReader(`{"name":"   "}`))
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, request)
	if recorder.Code != http.StatusBadRequest {
		t.Fatalf("status = %d", recorder.Code)
	}
}

func TestAcceptMessageRequestSuccess(t *testing.T) {
	state, _ := newThreadMgmtTestState(t)
	executor := &captureThreadMgmtExecutor{}
	state.threadMgmtTaskExecutor = executor
	mux := http.NewServeMux()
	registerThreadManagementRoutes(mux, state)

	request := httptest.NewRequest(http.MethodPost, "/v1/threads/42/accept-request", strings.NewReader("{}"))
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, request)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	var payload map[string]string
	_ = json.Unmarshal(recorder.Body.Bytes(), &payload)
	if payload["state"] != "accepted" {
		t.Fatalf("state = %q", payload["state"])
	}
	if len(executor.tasks) != 1 {
		t.Fatalf("expected 1 task, got %d", len(executor.tasks))
	}
	task, ok := executor.tasks[0].(*socket.AcceptMessageRequestTask)
	if !ok {
		t.Fatalf("task type = %T", executor.tasks[0])
	}
	if task.ThreadKey != 42 {
		t.Fatalf("task = %+v", task)
	}
}

func TestRenameThreadUpstreamFailure(t *testing.T) {
	state, _ := newThreadMgmtTestState(t)
	executor := &captureThreadMgmtExecutor{err: context.DeadlineExceeded}
	state.threadMgmtTaskExecutor = executor
	mux := http.NewServeMux()
	registerThreadManagementRoutes(mux, state)

	request := httptest.NewRequest(http.MethodPut, "/v1/threads/42/name", strings.NewReader(`{"name":"New"}`))
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, request)
	if recorder.Code != http.StatusBadGateway {
		t.Fatalf("status = %d", recorder.Code)
	}
}
