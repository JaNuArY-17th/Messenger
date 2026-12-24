package zalo

import (
	"context"
	"database/sql"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/amrakk/zcago"
	"github.com/amrakk/zcago/api"
	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

func testState(t *testing.T) *state {
	t.Helper()
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	db.SetMaxOpenConns(1)
	t.Cleanup(func() { db.Close() })
	if err = initSchema(db); err != nil {
		t.Fatal(err)
	}
	return &state{db: db, ctx: context.Background(), account: "42"}
}
func TestThreadKeysAndMessages(t *testing.T) {
	for _, tc := range []struct {
		key, id string
		typ     model.ThreadType
		valid   bool
	}{
		{"u-123", "123", model.ThreadTypeUser, true}, {"g-456", "456", model.ThreadTypeGroup, true},
		{"u-", "", 0, false}, {"g-12/3", "", 0, false}, {"123", "", 0, false}, {"u-abc", "", 0, false},
	} {
		id, typ, ok := parseThread(tc.key)
		if id != tc.id || typ != tc.typ || ok != tc.valid {
			t.Errorf("%s: %s %v %v", tc.key, id, typ, ok)
		}
	}
	body := "hello"
	d := model.TMessage{MsgID: "m1", UIDFrom: "123", IDTo: "42", DName: "Alice", TS: "1700000000", Content: model.Content{String: &body}}
	key, m, ok := mapMessage(model.NewUserMessage("42", d), false, "42")
	if !ok || key != "u-123" || m.Body != "hello" || m.Timestamp != 1700000000000 || m.Outgoing {
		t.Fatalf("%s %+v %v", key, m, ok)
	}
	d.IDTo = "456"
	key, m, ok = mapMessage(model.NewUserMessage("42", d), true, "42")
	if !ok || key != "g-456" || m.SenderID != "123" {
		t.Fatalf("%s %+v %v", key, m, ok)
	}
}
func TestHistoryDedupAndAccountIsolation(t *testing.T) {
	s := testState(t)
	body := "hello"
	d := model.TMessage{MsgID: "1", UIDFrom: "123", IDTo: "42", DName: "Alice", TS: "1700000000000", Content: model.Content{String: &body}}
	m := model.NewUserMessage("42", d)
	s.saveMessage("42", m, false, true)
	s.saveMessage("42", m, false, false)
	var count int
	var unread bool
	if err := s.db.QueryRow("SELECT count(*) FROM zalo_messages").Scan(&count); err != nil || count != 1 {
		t.Fatalf("count %d %v", count, err)
	}
	if err := s.db.QueryRow("SELECT unread FROM zalo_threads WHERE account='42'").Scan(&unread); err != nil || unread {
		t.Fatalf("unread %v %v", unread, err)
	}
	d.MsgID = "2"
	d.TS = "1700000000001"
	s.saveMessage("42", model.NewUserMessage("42", d), true, false)
	if err := s.db.QueryRow("SELECT unread FROM zalo_threads WHERE account='42' AND id='g-42'").Scan(&unread); err != nil || !unread {
		t.Fatalf("group unread %v %v", unread, err)
	}
	mux := http.NewServeMux()
	s.routes(mux)
	handler := httpapi.AccountScope(mux, s.activeAccount, func(*http.Request) bool { return false })
	for _, tc := range []struct {
		account string
		status  int
	}{{"", 400}, {"43", 409}, {"42", 200}} {
		req := httptest.NewRequest("GET", "/v1/zalo/inbox", nil)
		req.Header.Set("X-Account-ID", tc.account)
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		if rec.Code != tc.status {
			t.Fatalf("account %s: %d %s", tc.account, rec.Code, rec.Body.String())
		}
	}
}

type fakeClient struct {
	zcago.API
	calls int
	last  api.MessageContent
}

func (c *fakeClient) GetOwnID() string { return "42" }
func (c *fakeClient) SendMessage(ctx context.Context, id string, typ model.ThreadType, m api.MessageContent) (*api.SendMessageResponse, error) {
	c.calls++
	c.last = m
	return &api.SendMessageResponse{Message: &api.SendMessageResult{MsgID: "99"}}, nil
}

func TestTextReplyIsScopedAndIdempotent(t *testing.T) {
	s := testState(t)
	c := &fakeClient{}
	s.client = c
	body := "original"
	d := model.TMessage{MsgID: "12", CliMsgID: "13", MsgType: "webchat", UIDFrom: "123", IDTo: "42", DName: "Alice", TS: "1700000000000", Content: model.Content{String: &body}}
	s.saveMessage("42", model.NewUserMessage("42", d), false, true)
	mux := http.NewServeMux()
	s.routes(mux)
	handler := httpapi.AccountScope(mux, s.activeAccount, func(*http.Request) bool { return false })
	call := func(method, path, body string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		req.Header.Set("X-Account-ID", "42")
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		return rec
	}
	for _, tc := range []struct {
		body   string
		status int
	}{
		{`{"requestID":"reply","body":"answer","replyTo":"12"}`, 200},
		{`{"requestID":"reply","body":"answer","replyTo":"12"}`, 200},
		{`{"requestID":"reply","body":"answer"}`, 409},
		{`{"requestID":"other","body":"answer","replyTo":"999"}`, 409},
	} {
		if rec := call("POST", "/v1/zalo/send/u-123", tc.body); rec.Code != tc.status {
			t.Fatalf("%d %s", rec.Code, rec.Body.String())
		}
	}
	if c.calls != 1 || c.last.Quote == nil || c.last.Quote.MsgID != "12" || c.last.Quote.UIDFrom != "123" {
		t.Fatalf("calls=%d quote=%+v", c.calls, c.last.Quote)
	}
	rec := call("GET", "/v1/zalo/messages/u-123", "")
	var result struct {
		Messages []message `json:"messages"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &result); err != nil || len(result.Messages) != 2 {
		t.Fatalf("messages: %s %v", rec.Body.String(), err)
	}
	if r := result.Messages[0].ReplyTo; r == nil || r.TargetID != "12" || r.SenderName != "Alice" || r.Snippet != "original" {
		t.Fatalf("reply: %+v", r)
	}
}
func TestSendReplyFallsBackToMessagesTableWhenMetaMissing(t *testing.T) {
	s := testState(t)
	c := &fakeClient{}
	s.client = c
	if _, err := s.db.Exec(
		"INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES('42','u-123','1408567775383461107','123','','',1700000000000,0,0)",
	); err != nil {
		t.Fatalf("insert synced message: %v", err)
	}
	mux := http.NewServeMux()
	s.routes(mux)
	handler := httpapi.AccountScope(mux, s.activeAccount, func(*http.Request) bool { return false })
	req := httptest.NewRequest("POST", "/v1/zalo/send/u-123", strings.NewReader(`{"requestID":"reply-synced","body":"answer","replyTo":"1408567775383461107"}`))
	req.Header.Set("X-Account-ID", "42")
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != 200 {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	if c.calls != 1 || c.last.Quote == nil || c.last.Quote.MsgID != "1408567775383461107" || c.last.Quote.UIDFrom != "123" || c.last.Quote.Content.String == nil || *c.last.Quote.Content.String != "[Attachment]" {
		t.Fatalf("unexpected quote: calls=%d quote=%+v", c.calls, c.last.Quote)
	}
	missingReq := httptest.NewRequest("POST", "/v1/zalo/send/u-123", strings.NewReader(`{"requestID":"reply-missing","body":"answer","replyTo":"999999"}`))
	missingReq.Header.Set("X-Account-ID", "42")
	missingRec := httptest.NewRecorder()
	handler.ServeHTTP(missingRec, missingReq)
	if missingRec.Code != 409 {
		t.Fatalf("expected 409 for missing target, got %d: %s", missingRec.Code, missingRec.Body.String())
	}
}
func TestSendIsIdempotent(t *testing.T) {
	s := testState(t)
	c := &fakeClient{}
	s.client = c
	mux := http.NewServeMux()
	s.routes(mux)
	handler := httpapi.AccountScope(mux, s.activeAccount, func(*http.Request) bool { return false })
	for _, tc := range []struct {
		body   string
		status int
	}{
		{`{"requestID":"req","body":"hello"}`, 200},
		{`{"requestID":"req","body":"hello"}`, 200},
		{`{"requestID":"req","body":"different"}`, 409},
	} {
		req := httptest.NewRequest("POST", "/v1/zalo/send/u-123", strings.NewReader(tc.body))
		req.Header.Set("X-Account-ID", "42")
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		if rec.Code != tc.status {
			t.Fatalf("%d %s", rec.Code, rec.Body.String())
		}
	}
	if c.calls != 1 {
		t.Fatalf("sent %d times", c.calls)
	}
}

func TestLoginCancellationWorksBeforeSignIn(t *testing.T) {
	s := testState(t)
	s.account = ""
	canceled := false
	s.qrCancel = func() { canceled = true }
	s.qrState = "scan"
	mux := http.NewServeMux()
	s.routes(mux)
	handler := httpapi.AccountScope(mux, s.activeAccount, publicRequest)
	req := httptest.NewRequest("POST", "/v1/login/cancel", nil)
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != 200 || !canceled || s.qrState != "idle" {
		t.Fatalf("cancel: %d %s canceled=%v state=%s", rec.Code, rec.Body.String(), canceled, s.qrState)
	}
	req = httptest.NewRequest("GET", "/v1/zalo/inbox", nil)
	rec = httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != 401 {
		t.Fatalf("inbox: %d", rec.Code)
	}
}

type panickingQR struct{ zcago.Zalo }

func TestZaloSocketRejectsCollisionAndRecoversStaleSocket(t *testing.T) {
	dir, err := os.MkdirTemp("", "zsock-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "s")
	listener, lock, err := listenZaloSocket(path)
	if err != nil {
		t.Fatal(err)
	}
	if _, _, err = listenZaloSocket(path); err == nil {
		t.Fatal("accepted duplicate socket")
	}
	conn, err := net.Dial("unix", path)
	if err != nil {
		t.Fatalf("original socket was removed: %v", err)
	}
	conn.Close()
	listener.(*net.UnixListener).SetUnlinkOnClose(false)
	listener.Close()
	lock.Close()
	listener, lock, err = listenZaloSocket(path)
	if err != nil {
		t.Fatalf("failed to recover stale socket: %v", err)
	}
	listener.Close()
	lock.Close()
}

type identityTestClient struct {
	zcago.API
	id string
}

func (c identityTestClient) GetOwnID() string { return c.id }
func (c identityTestClient) GetAccountInfo(context.Context) (*api.GetAccountInfoResponse, error) {
	return &api.GetAccountInfoResponse{}, nil
}

func TestActivateRejectsDifferentAccountBeforeSavingCredentials(t *testing.T) {
	s := testState(t)
	s.expectedAccount = "42"
	if _, err := s.db.Exec("INSERT INTO zalo_session(id, credentials, account) VALUES(1, ?, ?)", "original", "42"); err != nil {
		t.Fatal(err)
	}
	if err := s.activate(context.Background(), identityTestClient{id: "99"}, []byte("replacement")); err != errAccountMismatch {
		t.Fatalf("expected errAccountMismatch, got %v", err)
	}
	s.expectedAccount = ""
	s.excludedAccounts = map[string]bool{"99": true}
	if err := s.activate(context.Background(), identityTestClient{id: "99"}, []byte("replacement")); err != errAccountDuplicate {
		t.Fatalf("expected errAccountDuplicate, got %v", err)
	}
	var saved string
	if err := s.db.QueryRow("SELECT credentials FROM zalo_session WHERE id=1").Scan(&saved); err != nil || saved != "original" {
		t.Fatalf("credentials changed: %q, %v", saved, err)
	}
}

func TestRestoreRejectsMismatchedSavedAccountBeforeNetwork(t *testing.T) {
	s := testState(t)
	s.expectedAccount = "42"
	if _, err := s.db.Exec("INSERT INTO zalo_session(id, credentials, account) VALUES(1, ?, ?)", "{}", "99"); err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPost, "/v1/login/restore", nil)
	rec := httptest.NewRecorder()
	s.restore(rec, req)
	if rec.Code != http.StatusConflict {
		t.Fatalf("expected 409 Conflict, got %d: %s", rec.Code, rec.Body.String())
	}
	s.expectedAccount = ""
	s.excludedAccounts = map[string]bool{"99": true}
	rec = httptest.NewRecorder()
	s.restore(rec, req)
	if rec.Code != http.StatusConflict {
		t.Fatalf("expected 409 Conflict for duplicate, got %d: %s", rec.Code, rec.Body.String())
	}
}

func TestDisconnectClearsVoIPQueue(t *testing.T) {
	s := testState(t)
	s.voipAccount = "42"
	s.voipQueue = []json.RawMessage{json.RawMessage(`{"act":"test"}`)}
	s.voipWake = make(chan struct{}, 1)
	s.disconnect()
	if s.voipAccount != "" || len(s.voipQueue) != 0 || s.voipWake != nil {
		t.Fatalf("expected voip state cleared, got account=%q queue=%d wake=%v", s.voipAccount, len(s.voipQueue), s.voipWake)
	}
}

func TestLogoutWipeRemovesAccountDataAndPreservesOtherAccounts(t *testing.T) {
	s := testState(t)
	s.importMediaRoot = filepath.Join(t.TempDir(), "ImportedMedia")
	if err := os.MkdirAll(s.importMediaRoot, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(s.importMediaRoot, "a.jpg"), []byte("x"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := s.db.Exec("INSERT INTO zalo_session(id, credentials, account) VALUES(1, 'cred', '42')"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.db.Exec("INSERT INTO zalo_threads(account, id, title) VALUES('42', 'u-1', 'Old'), ('99', 'u-2', 'Keep')"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.db.Exec("INSERT INTO zalo_messages(account, thread, id, sender, name, body, ts, outgoing) VALUES('42', 'u-1', 'm1', '1', 'A', 'hi', 1, 0), ('99', 'u-2', 'm2', '2', 'B', 'keep', 2, 0)"); err != nil {
		t.Fatal(err)
	}
	s.expectedAccount = "42"
	mux := http.NewServeMux()
	s.routes(mux)
	req := httptest.NewRequest(http.MethodPost, "/v1/logout", strings.NewReader(`{"wipeLocalData":true}`))
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("logout wipe failed: %d %s", rec.Code, rec.Body.String())
	}
	var count42, count99, sess int
	_ = s.db.QueryRow("SELECT count(*) FROM zalo_messages WHERE account='42'").Scan(&count42)
	_ = s.db.QueryRow("SELECT count(*) FROM zalo_messages WHERE account='99'").Scan(&count99)
	_ = s.db.QueryRow("SELECT count(*) FROM zalo_session").Scan(&sess)
	if count42 != 0 || sess != 0 || count99 != 1 || s.expectedAccount != "" {
		t.Fatalf("unexpected state: count42=%d count99=%d sess=%d expected=%q", count42, count99, sess, s.expectedAccount)
	}
	if _, err := os.Stat(s.importMediaRoot); !os.IsNotExist(err) {
		t.Fatalf("expected ImportedMedia removed, stat err=%v", err)
	}
}

func TestLogoutWithoutWipePreservesSavedSessionWhenInactive(t *testing.T) {
	s := testState(t)
	s.account = ""
	s.client = nil
	if _, err := s.db.Exec("INSERT INTO zalo_session(id, credentials, account) VALUES(1, 'cred', '42')"); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	s.routes(mux)
	req := httptest.NewRequest(http.MethodPost, "/v1/logout", strings.NewReader(`{"wipeLocalData":false}`))
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("logout failed: %d %s", rec.Code, rec.Body.String())
	}
	var sess int
	_ = s.db.QueryRow("SELECT count(*) FROM zalo_session").Scan(&sess)
	if sess != 1 {
		t.Fatalf("expected inactive non-wipe logout to preserve session, got %d", sess)
	}
}

func (panickingQR) LoginQR(context.Context, *zcago.LoginQROption, zcago.LoginQRCallback) (zcago.API, error) {
	panic("upstream cleanup")
}
func TestQRFailureDoesNotCrashBackend(t *testing.T) {
	client, err := loginQR(context.Background(), panickingQR{}, nil)
	if client != nil || err == nil {
		t.Fatalf("expected failed login")
	}
}
