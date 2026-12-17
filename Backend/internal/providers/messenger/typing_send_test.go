package messenger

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
	waTypes "go.mau.fi/whatsmeow/types"
)

type captureTaskExecutor struct {
	task  socket.Task
	err   error
	calls int
}

func (f *captureTaskExecutor) ExecuteStatelessTask(_ context.Context, task socket.Task) error {
	f.calls++
	f.task = task
	return f.err
}

type capturePresenceSender struct {
	jid   waTypes.JID
	state waTypes.ChatPresence
	media waTypes.ChatPresenceMedia
	calls int
	err   error
}

func (f *capturePresenceSender) SendChatPresence(_ context.Context, jid waTypes.JID, state waTypes.ChatPresence, media waTypes.ChatPresenceMedia) error {
	f.calls++
	f.jid, f.state, f.media = jid, state, media
	return f.err
}

func newTypingSendTestState(t *testing.T) (*messengerRuntime, *sql.DB) {
	t.Helper()
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE threads (id TEXT PRIMARY KEY, is_group INTEGER NOT NULL DEFAULT 0, is_e2ee INTEGER NOT NULL DEFAULT 0);`); err != nil {
		t.Fatal(err)
	}
	state := &messengerRuntime{db: db, status: "connected", client: &messagix.Client{}}
	return state, db
}

func postTyping(t *testing.T, mux *http.ServeMux, threadID, body string) *httptest.ResponseRecorder {
	t.Helper()
	request := httptest.NewRequest(http.MethodPost, "/v1/threads/"+threadID+"/typing", strings.NewReader(body))
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, request)
	return recorder
}

func TestBuildTypingPresenceTaskMapsThreadShape(t *testing.T) {
	for _, test := range []struct {
		name              string
		isGroup, isTyping bool
		wantGroup         int64
		wantTyping        int64
		wantType          table.ThreadType
	}{
		{name: "dm typing", isTyping: true, wantTyping: 1, wantType: table.ONE_TO_ONE},
		{name: "dm stop", wantType: table.ONE_TO_ONE},
		{name: "group typing", isGroup: true, isTyping: true, wantGroup: 1, wantTyping: 1, wantType: table.GROUP_THREAD},
		{name: "group stop", isGroup: true, wantGroup: 1, wantType: table.GROUP_THREAD},
	} {
		t.Run(test.name, func(t *testing.T) {
			task := buildTypingPresenceTask(42, test.isGroup, test.isTyping)
			if task.ThreadKey != 42 || task.IsGroupThread != test.wantGroup || task.IsTyping != test.wantTyping {
				t.Fatalf("unexpected task fields: %+v", task)
			}
			if task.ThreadType != int64(test.wantType) || task.SyncGroup != 1 || task.Attribution != 0 {
				t.Fatalf("unexpected task metadata: %+v", task)
			}
		})
	}
}

func TestTypingSendRouteRejectsBadInputAndUnknownThread(t *testing.T) {
	state, _ := newTypingSendTestState(t)
	mux := http.NewServeMux()
	registerTypingSendRoute(mux, state)

	if recorder := postTyping(t, mux, "101", `not json`); recorder.Code != http.StatusBadRequest {
		t.Fatalf("invalid body status = %d, want 400", recorder.Code)
	}
	if recorder := postTyping(t, mux, "not-a-number", `{"typing":true}`); recorder.Code != http.StatusBadRequest {
		t.Fatalf("invalid thread id status = %d, want 400", recorder.Code)
	}
	if recorder := postTyping(t, mux, "0", `{"typing":true}`); recorder.Code != http.StatusBadRequest {
		t.Fatalf("zero thread id status = %d, want 400", recorder.Code)
	}
	if recorder := postTyping(t, mux, "999999", `{"typing":true}`); recorder.Code != http.StatusNotFound {
		t.Fatalf("unknown thread status = %d, want 404", recorder.Code)
	}
}

func TestTypingSendRouteRequiresConnectedSession(t *testing.T) {
	state, _ := newTypingSendTestState(t)
	if _, err := state.db.Exec(`INSERT INTO threads (id) VALUES ('101')`); err != nil {
		t.Fatal(err)
	}
	state.client = nil
	mux := http.NewServeMux()
	registerTypingSendRoute(mux, state)
	if recorder := postTyping(t, mux, "101", `{"typing":true}`); recorder.Code != http.StatusServiceUnavailable {
		t.Fatalf("missing client status = %d, want 503", recorder.Code)
	}

	state.client = &messagix.Client{}
	state.status = "reconnecting"
	if recorder := postTyping(t, mux, "101", `{"typing":true}`); recorder.Code != http.StatusServiceUnavailable {
		t.Fatalf("non-connected status = %d, want 503", recorder.Code)
	}
}

func TestTypingSendRouteSendsPresenceTaskForUnencryptedThread(t *testing.T) {
	state, _ := newTypingSendTestState(t)
	if _, err := state.db.Exec(`INSERT INTO threads (id, is_group) VALUES ('202', 1), ('303', 0)`); err != nil {
		t.Fatal(err)
	}
	executor := &captureTaskExecutor{}
	state.typingTaskExecutor = executor
	mux := http.NewServeMux()
	registerTypingSendRoute(mux, state)

	for _, test := range []struct {
		threadID  string
		body      string
		wantGroup int64
		wantType  table.ThreadType
	}{
		{threadID: "303", body: `{"typing":true}`, wantType: table.ONE_TO_ONE},
		{threadID: "303", body: `{"typing":false}`, wantType: table.ONE_TO_ONE},
		{threadID: "202", body: `{"typing":true}`, wantGroup: 1, wantType: table.GROUP_THREAD},
	} {
		recorder := postTyping(t, mux, test.threadID, test.body)
		if recorder.Code != http.StatusOK {
			t.Fatalf("%s %s status = %d, want 200: %s", test.threadID, test.body, recorder.Code, recorder.Body.String())
		}
		var response map[string]bool
		if err := json.Unmarshal(recorder.Body.Bytes(), &response); err != nil {
			t.Fatal(err)
		}
		if _, ok := response["encrypted"]; ok {
			t.Fatalf("unencrypted response must not claim encrypted: %v", response)
		}
		task, ok := executor.task.(*socket.UpdatePresenceTask)
		if !ok {
			t.Fatalf("executor received %T, want *socket.UpdatePresenceTask", executor.task)
		}
		if task.ThreadType != int64(test.wantType) || task.IsGroupThread != test.wantGroup {
			t.Fatalf("unexpected task: %+v", task)
		}
	}
	if executor.calls != 3 {
		t.Fatalf("executor calls = %d, want 3", executor.calls)
	}
}

func TestTypingSendRouteUsesEncryptedPresenceForE2EEThread(t *testing.T) {
	state, _ := newTypingSendTestState(t)
	if _, err := state.db.Exec(`INSERT INTO threads (id, is_group, is_e2ee) VALUES ('404', 0, 1), ('505', 1, 1)`); err != nil {
		t.Fatal(err)
	}
	sender := &capturePresenceSender{}
	state.typingPresenceSender = sender
	mux := http.NewServeMux()
	registerTypingSendRoute(mux, state)

	recorder := postTyping(t, mux, "404", `{"typing":true}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("e2ee dm status = %d, want 200: %s", recorder.Code, recorder.Body.String())
	}
	if sender.jid.User != "404" || string(sender.jid.Server) != waTypes.MessengerServer || sender.state != waTypes.ChatPresenceComposing || sender.media != waTypes.ChatPresenceMediaText {
		t.Fatalf("unexpected presence for dm: %+v", sender)
	}
	recorder = postTyping(t, mux, "505", `{"typing":false}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("e2ee group status = %d, want 200: %s", recorder.Code, recorder.Body.String())
	}
	if sender.jid.User != "505" || string(sender.jid.Server) != waTypes.GroupServer || sender.state != waTypes.ChatPresencePaused {
		t.Fatalf("unexpected presence for group: %+v", sender)
	}
	var response map[string]bool
	if err := json.Unmarshal(recorder.Body.Bytes(), &response); err != nil {
		t.Fatal(err)
	}
	if !response["encrypted"] {
		t.Fatalf("e2ee response must be marked encrypted: %v", response)
	}
}

func TestTypingSendRouteEncryptedThreadRequiresPresenceSender(t *testing.T) {
	state, _ := newTypingSendTestState(t)
	if _, err := state.db.Exec(`INSERT INTO threads (id, is_e2ee) VALUES ('404', 1)`); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	registerTypingSendRoute(mux, state)
	// No waClient and no injected sender: encrypted typing must not silently drop.
	if recorder := postTyping(t, mux, "404", `{"typing":true}`); recorder.Code != http.StatusServiceUnavailable {
		t.Fatalf("missing e2ee sender status = %d, want 503: %q", recorder.Code, recorder.Body.String())
	}
}

func TestTypingSendRoutePropagatesExecutorFailure(t *testing.T) {
	state, _ := newTypingSendTestState(t)
	if _, err := state.db.Exec(`INSERT INTO threads (id) VALUES ('303')`); err != nil {
		t.Fatal(err)
	}
	state.typingTaskExecutor = &captureTaskExecutor{err: context.DeadlineExceeded}
	mux := http.NewServeMux()
	registerTypingSendRoute(mux, state)
	if recorder := postTyping(t, mux, "303", `{"typing":true}`); recorder.Code != http.StatusBadGateway {
		t.Fatalf("executor failure status = %d, want 502: %q", recorder.Code, recorder.Body.String())
	}
}
