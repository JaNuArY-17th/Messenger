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

type captureEditExecutor struct {
	tasks []socket.Task
	err   error
}

func (f *captureEditExecutor) ExecuteTasks(_ context.Context, tasks ...socket.Task) (*table.LSTable, error) {
	f.tasks = append(f.tasks, tasks...)
	return nil, f.err
}

func newEditTestState(t *testing.T) (*messengerRuntime, *sql.DB) {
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

func postEdit(t *testing.T, mux *http.ServeMux, messageID, body string) *httptest.ResponseRecorder {
	t.Helper()
	request := httptest.NewRequest(http.MethodPost, "/v1/messages/"+messageID+"/edit", strings.NewReader(body))
	request.Header.Set("Content-Type", "application/json")
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, request)
	return recorder
}

func TestEditMessageSuccess(t *testing.T) {
	state, db := newEditTestState(t)
	_, err := db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello world',1000,1,2)`)
	if err != nil {
		t.Fatal(err)
	}
	executor := &captureEditExecutor{}
	state.editTaskExecutor = executor
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postEdit(t, mux, "msg1", `{"threadID":"42","text":"hello world edited"}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	var payload map[string]string
	_ = json.Unmarshal(recorder.Body.Bytes(), &payload)
	if payload["state"] != "edited" {
		t.Fatalf("state = %q", payload["state"])
	}
	// Verify task was sent correctly.
	if len(executor.tasks) != 1 {
		t.Fatalf("expected 1 task, got %d", len(executor.tasks))
	}
	editTask, ok := executor.tasks[0].(*socket.EditMessageTask)
	if !ok {
		t.Fatalf("task type = %T, want *socket.EditMessageTask", executor.tasks[0])
	}
	if editTask.MessageID != "msg1" || editTask.Text != "hello world edited" {
		t.Fatalf("task = %+v", editTask)
	}
	// Verify local DB updated.
	var body string
	var isEdited int
	if err := db.QueryRow(`SELECT body, is_edited FROM messages WHERE id='msg1'`).Scan(&body, &isEdited); err != nil {
		t.Fatal(err)
	}
	if body != "hello world edited" || isEdited != 1 {
		t.Fatalf("local state: body=%q is_edited=%d", body, isEdited)
	}
}

func TestEditMessageNoop(t *testing.T) {
	state, db := newEditTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','same text',1000,1,2)`)
	executor := &captureEditExecutor{}
	state.editTaskExecutor = executor
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postEdit(t, mux, "msg1", `{"threadID":"42","text":"same text"}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	var payload map[string]string
	_ = json.Unmarshal(recorder.Body.Bytes(), &payload)
	if payload["state"] != "noop" {
		t.Fatalf("state = %q, want noop", payload["state"])
	}
	if len(executor.tasks) != 0 {
		t.Fatalf("expected 0 tasks, got %d", len(executor.tasks))
	}
}

func TestEditMessageNotOwnMessage(t *testing.T) {
	state, db := newEditTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','200','other message',1000,0,2)`)
	executor := &captureEditExecutor{}
	state.editTaskExecutor = executor
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postEdit(t, mux, "msg1", `{"threadID":"42","text":"trying to edit"}`)
	if recorder.Code != http.StatusForbidden {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
}

func TestEditMessageNotFound(t *testing.T) {
	state, _ := newEditTestState(t)
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postEdit(t, mux, "nonexistent", `{"threadID":"42","text":"new"}`)
	if recorder.Code != http.StatusNotFound {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
}

func TestEditMessageEmptyText(t *testing.T) {
	state, db := newEditTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postEdit(t, mux, "msg1", `{"threadID":"42","text":"   "}`)
	if recorder.Code != http.StatusBadRequest {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
}

// TestEditMessageE2EERequiresE2EESender replaces the old 501 behavior: E2EE
// edits now go through the whatsmeow stanza path (message_e2ee.go), so without
// a connected E2EE client the route reports 503 and never touches the
// Lightspeed task executor. The success path is covered in
// message_e2ee_test.go.
func TestEditMessageE2EERequiresE2EESender(t *testing.T) {
	state, db := newEditTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, is_e2ee) VALUES ('42', 1)`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	executor := &captureEditExecutor{}
	state.editTaskExecutor = executor
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postEdit(t, mux, "msg1", `{"threadID":"42","text":"edited"}`)
	if recorder.Code != http.StatusServiceUnavailable {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if len(executor.tasks) != 0 {
		t.Fatalf("expected 0 Lightspeed tasks, got %d", len(executor.tasks))
	}
}

func TestEditMessageWrongThread(t *testing.T) {
	state, db := newEditTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postEdit(t, mux, "msg1", `{"threadID":"99","text":"new"}`)
	if recorder.Code != http.StatusBadRequest {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
}

func TestEditMessageUpstreamFailure(t *testing.T) {
	state, db := newEditTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	executor := &captureEditExecutor{err: context.DeadlineExceeded}
	state.editTaskExecutor = executor
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postEdit(t, mux, "msg1", `{"threadID":"42","text":"edited"}`)
	if recorder.Code != http.StatusBadGateway {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
}

func TestEditMessageDisconnected(t *testing.T) {
	state, db := newEditTestState(t)
	state.status = "disconnected"
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postEdit(t, mux, "msg1", `{"threadID":"42","text":"edited"}`)
	if recorder.Code != http.StatusServiceUnavailable {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
}
