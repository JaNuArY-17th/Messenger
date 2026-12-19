package messenger

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

type nicknameTestExecutor struct {
	tasks    []socket.Task
	response *table.LSTable
	err      error
}

func (e *nicknameTestExecutor) ExecuteTasks(_ context.Context, tasks ...socket.Task) (*table.LSTable, error) {
	e.tasks = append(e.tasks, tasks...)
	return e.response, e.err
}
func nicknameTestState(t *testing.T) *messengerRuntime {
	t.Helper()
	state, db := newThreadMgmtTestState(t)
	state.userID = 7
	_, err := db.Exec(`CREATE TABLE contacts(id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '');
      CREATE TABLE thread_participants(thread_id TEXT,contact_id TEXT,nickname TEXT NOT NULL DEFAULT '', PRIMARY KEY(thread_id,contact_id));
      INSERT INTO threads(id,is_group,is_e2ee) VALUES('42',1,0),('43',1,1),('44',0,0);
      INSERT INTO contacts(id,name) VALUES('7','Me'),('8','Alice'),('9','Bob');
      INSERT INTO thread_participants VALUES('42','7',''),('42','8','A'),('43','8',''),('44','8','');`)
	if err != nil {
		t.Fatal(err)
	}
	return state
}
func TestThreadNicknameRoutes(t *testing.T) {
	state := nicknameTestState(t)
	exec := &nicknameTestExecutor{}
	state.threadMgmtTaskExecutor = exec
	mux := http.NewServeMux()
	registerThreadNicknameRoutes(mux, state)
	request := func(method, path, body string) *httptest.ResponseRecorder {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(method, path, strings.NewReader(body)))
		return rec
	}
	rec := request("GET", "/v1/threads/42/nicknames", "")
	var result struct {
		Supported    bool             `json:"supported"`
		Participants []nicknameMember `json:"participants"`
	}
	if rec.Code != 200 || json.Unmarshal(rec.Body.Bytes(), &result) != nil || !result.Supported || len(result.Participants) != 2 {
		t.Fatalf("GET %d %s", rec.Code, rec.Body.String())
	}
	rec = request("PUT", "/v1/threads/42/nicknames/8", `{"nickname":"  🍄 Alice  "}`)
	if rec.Code != 200 || len(exec.tasks) != 1 {
		t.Fatalf("PUT %d %s", rec.Code, rec.Body.String())
	}
	task, ok := exec.tasks[0].(*setThreadNicknameTask)
	if !ok || task.ThreadKey != "42" || task.ContactID != 8 || task.Nickname != "🍄 Alice" || task.SyncGroup != 1 || task.GetLabel() != "44" {
		t.Fatalf("task %+v", task)
	}
	payload, queue := task.Create()
	data, err := json.Marshal(payload)
	if err != nil || queue != "thread_participant_nickname" || string(data) != `{"thread_key":"42","contact_id":8,"nickname":"🍄 Alice","sync_group":1}` {
		t.Fatalf("payload %s %s %v", data, queue, err)
	}
	rec = request("PUT", "/v1/threads/42/nicknames/8", `{"nickname":""}`)
	if rec.Code != 200 {
		t.Fatalf("clear %d %s", rec.Code, rec.Body.String())
	}
	var nick string
	if err := state.db.QueryRow("SELECT nickname FROM thread_participants WHERE thread_id='42' AND contact_id='8'").Scan(&nick); err != nil || nick != "" {
		t.Fatalf("nickname %q %v", nick, err)
	}
	for _, tc := range []struct {
		path, body string
		status     int
	}{
		{"/v1/threads/43/nicknames/8", `{"nickname":"X"}`, 422},
		{"/v1/threads/42/nicknames/9", `{"nickname":"X"}`, 404},
		{"/v1/threads/42/nicknames/8", `{}`, 400},
		{"/v1/threads/42/nicknames/8", `{"nickname":"a\nb"}`, 400},
		{"/v1/threads/99/nicknames/8", `{"nickname":"X"}`, 404},
	} {
		rec = request("PUT", tc.path, tc.body)
		if rec.Code != tc.status {
			t.Errorf("%s %s: %d", tc.path, tc.body, rec.Code)
		}
	}
	if rec = request("GET", "/v1/threads/44/nicknames", ""); rec.Code != 200 || !strings.Contains(rec.Body.String(), `"supported":true`) {
		t.Fatalf("direct %d %s", rec.Code, rec.Body.String())
	}
	exec.err = errors.New("offline")
	rec = request("PUT", "/v1/threads/42/nicknames/8", `{"nickname":"failed"}`)
	if rec.Code != 502 {
		t.Fatalf("failed %d", rec.Code)
	}
	if err := state.db.QueryRow("SELECT nickname FROM thread_participants WHERE thread_id='42' AND contact_id='8'").Scan(&nick); err != nil || nick != "" {
		t.Fatalf("failed update persisted %q %v", nick, err)
	}
}

func TestRefreshThreadNicknamesClearsOnlyReturnedMembers(t *testing.T) {
	state := nicknameTestState(t)
	exec := &nicknameTestExecutor{response: &table.LSTable{LSAddParticipantIdToGroupThread: []*table.LSAddParticipantIdToGroupThread{
		{ThreadKey: 42, ContactId: 8, Nickname: ""},
		{ThreadKey: 99, ContactId: 7, Nickname: "wrong"},
	}}}
	state.threadMgmtTaskExecutor = exec
	mux := http.NewServeMux()
	registerThreadNicknameRoutes(mux, state)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest("POST", "/v1/threads/42/nicknames/refresh", nil))
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"changed":true`) {
		t.Fatalf("refresh %d %s", rec.Code, rec.Body.String())
	}
	var nick string
	if err := state.db.QueryRow("SELECT nickname FROM thread_participants WHERE thread_id='42' AND contact_id='8'").Scan(&nick); err != nil || nick != "" {
		t.Fatalf("nickname %q %v", nick, err)
	}
	if err := state.db.QueryRow("SELECT nickname FROM thread_participants WHERE thread_id='42' AND contact_id='7'").Scan(&nick); err != nil || nick != "" {
		t.Fatalf("other nickname %q %v", nick, err)
	}
}

func TestThreadNicknameRejectedTaskDoesNotPersist(t *testing.T) {
	state := nicknameTestState(t)
	state.threadMgmtTaskExecutor = &nicknameTestExecutor{response: &table.LSTable{
		LSHandleFailedTask: []*table.LSHandleFailedTask{{Message: "permission denied"}},
	}}
	mux := http.NewServeMux()
	registerThreadNicknameRoutes(mux, state)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest("PUT", "/v1/threads/42/nicknames/8", strings.NewReader(`{"nickname":"New"}`)))
	if rec.Code != http.StatusBadGateway {
		t.Fatalf("status %d: %s", rec.Code, rec.Body.String())
	}
	var nickname string
	if err := state.db.QueryRow("SELECT nickname FROM thread_participants WHERE thread_id='42' AND contact_id='8'").Scan(&nickname); err != nil || nickname != "A" {
		t.Fatalf("nickname %q: %v", nickname, err)
	}
}
