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

type captureThreadMgmtExecutor struct {
	tasks []socket.Task
	err   error
}

func (f *captureThreadMgmtExecutor) ExecuteTasks(_ context.Context, tasks ...socket.Task) (*table.LSTable, error) {
	f.tasks = append(f.tasks, tasks...)
	return nil, f.err
}

func newThreadMgmtTestState(t *testing.T) (*messengerRuntime, *sql.DB) {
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
	// Archive retains the thread and its history outside the inbox.
	var folder string
	if err := db.QueryRow(`SELECT folder FROM threads WHERE id='42'`).Scan(&folder); err != nil || folder != "archived" {
		t.Fatalf("folder=%q err=%v", folder, err)
	}
}

func TestDeleteThreadRemovesLocalThread(t *testing.T) {
	state, db := newThreadMgmtTestState(t)
	if _, err := db.Exec(`INSERT INTO threads (id) VALUES ('42')`); err != nil {
		t.Fatal(err)
	}
	executor := &captureThreadMgmtExecutor{}
	state.threadMgmtTaskExecutor = executor
	mux := http.NewServeMux()
	registerThreadManagementRoutes(mux, state)
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodDelete, "/v1/threads/42", strings.NewReader(`{"removeType":2}`)))
	var count int
	_ = db.QueryRow(`SELECT COUNT(*) FROM threads WHERE id='42'`).Scan(&count)
	if recorder.Code != http.StatusOK || count != 0 || len(executor.tasks) != 1 || executor.tasks[0].(*socket.DeleteThreadTask).RemoveType != 2 {
		t.Fatalf("status=%d count=%d tasks=%v", recorder.Code, count, executor.tasks)
	}
}

func TestThreadPeerBlockRequiresVerifiedDirectRecipient(t *testing.T) {
	state, db := newThreadMgmtTestState(t)
	state.userID = 10
	if _, err := db.Exec(`
		CREATE TABLE thread_participants (thread_id TEXT, contact_id TEXT);
		CREATE TABLE contacts (id TEXT PRIMARY KEY);
		INSERT INTO threads (id, is_group) VALUES ('42', 0), ('43', 1), ('44', 0);
		INSERT INTO thread_participants VALUES ('42', '10'), ('42', '99'), ('43', '99'), ('44', '99'), ('44', '100');
	`); err != nil {
		t.Fatal(err)
	}
	executor := &captureThreadMgmtExecutor{}
	state.threadMgmtTaskExecutor = executor
	mux := http.NewServeMux()
	registerThreadPeerRoutes(mux, state)
	for _, id := range []string{"43", "44", "45"} {
		recorder := httptest.NewRecorder()
		mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/threads/"+id+"/block", strings.NewReader(`{"blocked":true}`)))
		if recorder.Code != http.StatusUnprocessableEntity {
			t.Fatalf("%s: %d", id, recorder.Code)
		}
	}
	for _, blocked := range []string{"true", "false"} {
		recorder := httptest.NewRecorder()
		mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/threads/42/block", strings.NewReader(`{"blocked":`+blocked+`}`)))
		if recorder.Code != http.StatusOK {
			t.Fatalf("block: %d %s", recorder.Code, recorder.Body.String())
		}
	}
	if len(executor.tasks) != 2 {
		t.Fatalf("tasks: %v", executor.tasks)
	}
	for i, task := range executor.tasks {
		block, ok := task.(*socket.SetUserBlockStatusTask)
		if !ok || block.BlockeeID != 99 || block.UserBlockAction != 1-i || block.RequestID == "" {
			t.Fatalf("task %d: %+v", i, task)
		}
	}
	executor.err = context.DeadlineExceeded
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/threads/42/block", strings.NewReader(`{"blocked":true}`)))
	if recorder.Code != http.StatusBadGateway {
		t.Fatalf("failure status=%d", recorder.Code)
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
