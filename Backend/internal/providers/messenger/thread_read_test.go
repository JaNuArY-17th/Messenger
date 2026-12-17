package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

type captureReadExecutor struct {
	tasks []socket.Task
	err   error
}

func (f *captureReadExecutor) ExecuteTasks(_ context.Context, tasks ...socket.Task) (*table.LSTable, error) {
	f.tasks = append(f.tasks, tasks...)
	return nil, f.err
}

func newThreadReadTestState(t *testing.T) (*messengerRuntime, *sql.DB) {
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

func postThreadRead(t *testing.T, mux *http.ServeMux, threadID string) *httptest.ResponseRecorder {
	t.Helper()
	request := httptest.NewRequest(http.MethodPost, "/v1/threads/"+threadID+"/read", strings.NewReader("{}"))
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, request)
	return recorder
}

func decodeReadState(t *testing.T, recorder *httptest.ResponseRecorder) string {
	t.Helper()
	var payload map[string]string
	if err := json.Unmarshal(recorder.Body.Bytes(), &payload); err != nil {
		t.Fatalf("decode response: %v (body=%q)", err, recorder.Body.String())
	}
	return payload["state"]
}

func TestThreadReadSendsLocalWatermarkAndMirrorsState(t *testing.T) {
	state, db := newThreadReadTestState(t)
	if _, err := db.Exec(`INSERT INTO threads (id, unread) VALUES ('77', 1)`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp) VALUES ('m1','77','1','a',1000), ('m2','77','2','b',5000)`); err != nil {
		t.Fatal(err)
	}
	executor := &captureReadExecutor{}
	state.readTaskExecutor = executor
	mux := http.NewServeMux()
	registerThreadReadRoute(mux, state)

	recorder := postThreadRead(t, mux, "77")
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if got := decodeReadState(t, recorder); got != "read" {
		t.Fatalf("state = %q", got)
	}
	if len(executor.tasks) != 1 {
		t.Fatalf("tasks = %d, want 1", len(executor.tasks))
	}
	task, ok := executor.tasks[0].(*socket.ThreadMarkReadTask)
	if !ok {
		t.Fatalf("task type = %T", executor.tasks[0])
	}
	if task.ThreadId != 77 || task.LastReadWatermarkTs != 5000 || task.SyncGroup != 1 {
		t.Fatalf("task = %+v", task)
	}
	var unread, lastRead int64
	if err := db.QueryRow(`SELECT unread, last_read_at FROM threads WHERE id='77'`).Scan(&unread, &lastRead); err != nil {
		t.Fatal(err)
	}
	if unread != 0 || lastRead != 5000 {
		t.Fatalf("local state unread=%d last_read_at=%d", unread, lastRead)
	}
	var events int
	if err := db.QueryRow(`SELECT COUNT(*) FROM sync_events WHERE thread_id='77'`).Scan(&events); err != nil {
		t.Fatal(err)
	}
	if events != 1 {
		t.Fatalf("sync events = %d, want 1", events)
	}
}

func TestThreadReadNoopWhenNoCachedMessages(t *testing.T) {
	state, db := newThreadReadTestState(t)
	if _, err := db.Exec(`INSERT INTO threads (id, unread) VALUES ('77', 1)`); err != nil {
		t.Fatal(err)
	}
	executor := &captureReadExecutor{}
	state.readTaskExecutor = executor
	mux := http.NewServeMux()
	registerThreadReadRoute(mux, state)

	recorder := postThreadRead(t, mux, "77")
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if got := decodeReadState(t, recorder); got != "noop" {
		t.Fatalf("state = %q, want noop (zero watermark must not go upstream)", got)
	}
	if len(executor.tasks) != 0 {
		t.Fatalf("executor called %d times, want 0", len(executor.tasks))
	}
	var unread int
	if err := db.QueryRow(`SELECT unread FROM threads WHERE id='77'`).Scan(&unread); err != nil {
		t.Fatal(err)
	}
	if unread != 1 {
		t.Fatalf("unread = %d, want 1 (local state untouched on noop)", unread)
	}
}

func TestThreadReadToleratesMissingLocalThreadRow(t *testing.T) {
	state, db := newThreadReadTestState(t)
	// Messages exist for a thread whose local row is absent (e.g. mid-remap or
	// partial sync). The remote receipt must still report success.
	if _, err := db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp) VALUES ('m1','88','1','a',900)`); err != nil {
		t.Fatal(err)
	}
	executor := &captureReadExecutor{}
	state.readTaskExecutor = executor
	mux := http.NewServeMux()
	registerThreadReadRoute(mux, state)

	recorder := postThreadRead(t, mux, "88")
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q, want 200 for delivered receipt", recorder.Code, recorder.Body.String())
	}
	if got := decodeReadState(t, recorder); got != "read" {
		t.Fatalf("state = %q", got)
	}
	if len(executor.tasks) != 1 {
		t.Fatalf("tasks = %d, want 1", len(executor.tasks))
	}
}

func TestThreadReadUpstreamFailureIsBadGateway(t *testing.T) {
	state, db := newThreadReadTestState(t)
	if _, err := db.Exec(`INSERT INTO threads (id) VALUES ('77')`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp) VALUES ('m1','77','1','a',100)`); err != nil {
		t.Fatal(err)
	}
	state.readTaskExecutor = &captureReadExecutor{err: errors.New("upstream boom")}
	mux := http.NewServeMux()
	registerThreadReadRoute(mux, state)

	recorder := postThreadRead(t, mux, "77")
	if recorder.Code != http.StatusBadGateway {
		t.Fatalf("status = %d, want 502", recorder.Code)
	}
}

func TestThreadReadRequiresConnectedClient(t *testing.T) {
	state, _ := newThreadReadTestState(t)
	mux := http.NewServeMux()
	registerThreadReadRoute(mux, state)

	state.mu.Lock()
	state.status = "disconnected"
	state.mu.Unlock()
	if recorder := postThreadRead(t, mux, "77"); recorder.Code != http.StatusServiceUnavailable {
		t.Fatalf("disconnected status = %d, want 503", recorder.Code)
	}

	state.mu.Lock()
	state.status = "connected"
	state.client = nil
	state.mu.Unlock()
	if recorder := postThreadRead(t, mux, "77"); recorder.Code != http.StatusServiceUnavailable {
		t.Fatalf("nil client status = %d, want 503", recorder.Code)
	}
}

func TestThreadReadRejectsInvalidThreadID(t *testing.T) {
	state, _ := newThreadReadTestState(t)
	mux := http.NewServeMux()
	registerThreadReadRoute(mux, state)

	for _, threadID := range []string{"abc", "0", "-5"} {
		if recorder := postThreadRead(t, mux, threadID); recorder.Code != http.StatusBadRequest {
			t.Fatalf("threadID %q status = %d, want 400", threadID, recorder.Code)
		}
	}
}
