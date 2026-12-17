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

type captureUnsendExecutor struct {
	tasks []socket.Task
	err   error
}

func (f *captureUnsendExecutor) ExecuteTasks(_ context.Context, tasks ...socket.Task) (*table.LSTable, error) {
	f.tasks = append(f.tasks, tasks...)
	return nil, f.err
}

func newUnsendTestState(t *testing.T) (*messengerRuntime, *sql.DB) {
	t.Helper()
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	schema := `
CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', snippet TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, unread INTEGER NOT NULL DEFAULT 0, folder TEXT NOT NULL DEFAULT 'inbox', last_read_at INTEGER NOT NULL DEFAULT 0, is_group INTEGER NOT NULL DEFAULT 0, is_e2ee INTEGER NOT NULL DEFAULT 0);
CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0, send_status INTEGER NOT NULL DEFAULT 0, unsent INTEGER NOT NULL DEFAULT 0, is_edited INTEGER NOT NULL DEFAULT 0);
CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL);`
	if _, err := db.Exec(schema); err != nil {
		t.Fatal(err)
	}
	state := &messengerRuntime{db: db, status: "connected", client: &messagix.Client{}, events: eventstore.New()}
	return state, db
}

func postUnsend(t *testing.T, mux *http.ServeMux, messageID, body string) *httptest.ResponseRecorder {
	t.Helper()
	request := httptest.NewRequest(http.MethodPost, "/v1/messages/"+messageID+"/unsend", strings.NewReader(body))
	request.Header.Set("Content-Type", "application/json")
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, request)
	return recorder
}

func TestUnsendEveryoneSuccess(t *testing.T) {
	state, db := newUnsendTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','oops',1000,1,2)`)
	executor := &captureUnsendExecutor{}
	state.unsendTaskExecutor = executor
	mux := http.NewServeMux()
	registerMessageUnsendRoute(mux, state)

	recorder := postUnsend(t, mux, "msg1", `{"threadID":"42","scope":"everyone"}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	var payload map[string]string
	_ = json.Unmarshal(recorder.Body.Bytes(), &payload)
	if payload["state"] != "unsent" {
		t.Fatalf("state = %q", payload["state"])
	}
	if len(executor.tasks) != 1 {
		t.Fatalf("expected 1 task, got %d", len(executor.tasks))
	}
	task, ok := executor.tasks[0].(*socket.DeleteMessageTask)
	if !ok {
		t.Fatalf("task type = %T, want *socket.DeleteMessageTask", executor.tasks[0])
	}
	if task.MessageId != "msg1" {
		t.Fatalf("task.MessageId = %q", task.MessageId)
	}
	// Verify local state.
	var unsent int
	var body string
	if err := db.QueryRow(`SELECT unsent, body FROM messages WHERE id='msg1'`).Scan(&unsent, &body); err != nil {
		t.Fatal(err)
	}
	if unsent != 1 || body != "" {
		t.Fatalf("local: unsent=%d body=%q", unsent, body)
	}
}

func TestUnsendMeSuccess(t *testing.T) {
	state, db := newUnsendTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','200','their message',1000,0,2)`)
	executor := &captureUnsendExecutor{}
	state.unsendTaskExecutor = executor
	mux := http.NewServeMux()
	registerMessageUnsendRoute(mux, state)

	recorder := postUnsend(t, mux, "msg1", `{"threadID":"42","scope":"me"}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	var payload map[string]string
	_ = json.Unmarshal(recorder.Body.Bytes(), &payload)
	if payload["state"] != "removed" {
		t.Fatalf("state = %q", payload["state"])
	}
	if len(executor.tasks) != 1 {
		t.Fatalf("expected 1 task, got %d", len(executor.tasks))
	}
	task, ok := executor.tasks[0].(*socket.DeleteMessageMeOnlyTask)
	if !ok {
		t.Fatalf("task type = %T, want *socket.DeleteMessageMeOnlyTask", executor.tasks[0])
	}
	if task.MessageId != "msg1" {
		t.Fatalf("task.MessageId = %q", task.MessageId)
	}
	if task.ThreadKey != 42 {
		t.Fatalf("task.ThreadKey = %d, want 42", task.ThreadKey)
	}
}

func TestUnsendEveryoneRejectIncoming(t *testing.T) {
	state, db := newUnsendTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','200','their message',1000,0,2)`)
	executor := &captureUnsendExecutor{}
	state.unsendTaskExecutor = executor
	mux := http.NewServeMux()
	registerMessageUnsendRoute(mux, state)

	recorder := postUnsend(t, mux, "msg1", `{"threadID":"42","scope":"everyone"}`)
	if recorder.Code != http.StatusForbidden {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
}

func TestUnsendNotFound(t *testing.T) {
	state, _ := newUnsendTestState(t)
	mux := http.NewServeMux()
	registerMessageUnsendRoute(mux, state)

	recorder := postUnsend(t, mux, "nonexistent", `{"threadID":"42"}`)
	if recorder.Code != http.StatusNotFound {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
}

func TestUnsendInvalidScope(t *testing.T) {
	state, db := newUnsendTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	mux := http.NewServeMux()
	registerMessageUnsendRoute(mux, state)

	recorder := postUnsend(t, mux, "msg1", `{"threadID":"42","scope":"invalid"}`)
	if recorder.Code != http.StatusBadRequest {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
}

func TestUnsendDisconnected(t *testing.T) {
	state, db := newUnsendTestState(t)
	state.status = "disconnected"
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	mux := http.NewServeMux()
	registerMessageUnsendRoute(mux, state)

	recorder := postUnsend(t, mux, "msg1", `{"threadID":"42"}`)
	if recorder.Code != http.StatusServiceUnavailable {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
}

func TestUnsendMeUpstreamFailureStillRemovesLocally(t *testing.T) {
	state, db := newUnsendTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','200','their msg',1000,0,2)`)
	executor := &captureUnsendExecutor{err: context.DeadlineExceeded}
	state.unsendTaskExecutor = executor
	mux := http.NewServeMux()
	registerMessageUnsendRoute(mux, state)

	recorder := postUnsend(t, mux, "msg1", `{"threadID":"42","scope":"me"}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	var payload map[string]string
	_ = json.Unmarshal(recorder.Body.Bytes(), &payload)
	if payload["state"] != "removed_locally" {
		t.Fatalf("state = %q, want removed_locally", payload["state"])
	}
	var unsent int
	_ = db.QueryRow(`SELECT unsent FROM messages WHERE id='msg1'`).Scan(&unsent)
	if unsent != 1 {
		t.Fatalf("unsent = %d, want 1", unsent)
	}
}

func TestUnsendWrongThread(t *testing.T) {
	state, db := newUnsendTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	mux := http.NewServeMux()
	registerMessageUnsendRoute(mux, state)

	recorder := postUnsend(t, mux, "msg1", `{"threadID":"99","scope":"everyone"}`)
	if recorder.Code != http.StatusBadRequest {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
}

func TestUnsendDefaultScopeIsEveryone(t *testing.T) {
	state, db := newUnsendTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','oops',1000,1,2)`)
	executor := &captureUnsendExecutor{}
	state.unsendTaskExecutor = executor
	mux := http.NewServeMux()
	registerMessageUnsendRoute(mux, state)

	// No scope specified — defaults to "everyone".
	recorder := postUnsend(t, mux, "msg1", `{"threadID":"42"}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	var payload map[string]string
	_ = json.Unmarshal(recorder.Body.Bytes(), &payload)
	if payload["scope"] != "everyone" {
		t.Fatalf("scope = %q, want everyone", payload["scope"])
	}
	if _, ok := executor.tasks[0].(*socket.DeleteMessageTask); !ok {
		t.Fatalf("task type = %T, want *socket.DeleteMessageTask", executor.tasks[0])
	}
}
