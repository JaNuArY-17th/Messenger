package instagram

import (
	"context"
	"database/sql"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	_ "github.com/mutecomm/go-sqlcipher/v4"
	"go.mau.fi/mautrix-meta/pkg/instameow"
	"go.mau.fi/mautrix-meta/pkg/messagix/httpclient"
)

func TestSendReservationPreventsDuplicateAndConflictingRequests(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	_, err = db.Exec(`CREATE TABLE instagram_sends(account TEXT, request_id TEXT, thread_id TEXT, body TEXT, state TEXT, message_id TEXT, created_at INTEGER DEFAULT 0, PRIMARY KEY(account,request_id))`)
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec("INSERT INTO instagram_sends(account,request_id,thread_id,body,state,message_id) VALUES(?,?,?,?,?,?)", "42", "req", "123", "hello\x00", "sent", "msg")
	if err != nil {
		t.Fatal(err)
	}
	s := &runtimeState{db: db, client: &instameow.Client{}, accountID: "42"}
	for _, tc := range []struct {
		body   string
		status int
		want   string
	}{
		{`{"requestID":"req","body":"hello"}`, 200, `"state":"sent"`},
		{`{"requestID":"req","body":"different"}`, 409, "conflict"},
	} {
		req := httptest.NewRequest("POST", "/v1/instagram/threads/123/send", strings.NewReader(tc.body))
		req.SetPathValue("id", "123")
		rec := httptest.NewRecorder()
		s.send(rec, req)
		if rec.Code != tc.status || !strings.Contains(rec.Body.String(), tc.want) {
			t.Fatalf("got %d %s", rec.Code, rec.Body.String())
		}
	}
}

func TestTypingResolvesThreadAndExpiresSenders(t *testing.T) {
	s := &runtimeState{
		threadIDs: map[string]string{"short": "long"},
		typingUntil: map[string]map[int64]time.Time{
			"long": {1: time.Now().Add(-time.Second), 2: time.Now().Add(time.Minute)},
		},
	}
	req := httptest.NewRequest("GET", "/typing", nil)
	req.SetPathValue("id", "short")
	rec := httptest.NewRecorder()
	s.getTyping(rec, req)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"typing":true`) || len(s.typingUntil["long"]) != 1 {
		t.Fatalf("unexpected typing state: %s %+v", rec.Body.String(), s.typingUntil)
	}
}

func TestOutboxResolutionIsAccountScopedAndDoesNotResolveInflight(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	_, err = db.Exec("CREATE TABLE instagram_sends(account TEXT, request_id TEXT, thread_id TEXT, body TEXT, state TEXT, created_at INTEGER)")
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec("INSERT INTO instagram_sends VALUES ('42','a','t','hello','uncertain',1), ('43','b','t','secret','uncertain',1), ('42','c','t','busy','pending',?)", time.Now().UnixMilli())
	if err != nil {
		t.Fatal(err)
	}
	s := &runtimeState{db: db, accountID: "42"}
	rec := httptest.NewRecorder()
	s.outbox(rec, httptest.NewRequest("GET", "/outbox", nil))
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), "hello") || strings.Contains(rec.Body.String(), "secret") || strings.Contains(rec.Body.String(), "busy") {
		t.Fatalf("unexpected outbox: %s", rec.Body.String())
	}
	for _, id := range []string{"b", "c", "a"} {
		req := httptest.NewRequest("POST", "/resolve", strings.NewReader(`{"delivered":false}`))
		req.SetPathValue("id", id)
		rec = httptest.NewRecorder()
		s.resolveSend(rec, req)
		want := 404
		if id == "a" {
			want = 200
		}
		if rec.Code != want {
			t.Errorf("%s: got %d, want %d", id, rec.Code, want)
		}
	}
}
func TestRoutesRejectInvalidRequestsWithoutSession(t *testing.T) {
	s := &runtimeState{}
	mux := http.NewServeMux()
	s.routes(mux)
	for _, tc := range []struct {
		method, path, body string
		status             int
	}{
		{"POST", "/v1/login/cookies", `{"cookies":{}}`, 400},
		{"GET", "/v1/instagram/threads/bad%2Fid/messages", "", 400},
		{"GET", "/v1/instagram/inbox", "", 401},
		{"POST", "/v1/instagram/groups", `{"userIDs":["1","1"]}`, 400},
	} {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(tc.method, tc.path, strings.NewReader(tc.body)))
		if rec.Code != tc.status {
			t.Errorf("%s: got %d %s", tc.path, rec.Code, rec.Body.String())
		}
	}
}

func TestThreadIDMapping(t *testing.T) {
	var state runtimeState
	if state.longThreadID("short") != "" {
		t.Fatal("unexpected mapping")
	}
	state.rememberThreadID("short", "long")
	state.rememberThreadID("short", "")
	if state.longThreadID("short") != "long" {
		t.Fatal("mapping missing")
	}
	state.disconnect()
	if state.longThreadID("short") != "" {
		t.Fatal("mapping survived logout")
	}
}

func TestClassifyInstagramLoginError(t *testing.T) {
	cases := []struct {
		err      error
		status   int
		category string
	}{
		{httpclient.ErrTokenInvalidated, http.StatusUnauthorized, "session_expired"},
		{httpclient.ErrChallengeRequired, http.StatusForbidden, "challenge_required"},
		{httpclient.ErrCheckpointRequired, http.StatusForbidden, "checkpoint_required"},
		{httpclient.ErrConsentRequired, http.StatusForbidden, "consent_required"},
		{httpclient.ErrAccountSuspended, http.StatusForbidden, "account_suspended"},
		{httpclient.ErrRateLimited, http.StatusTooManyRequests, "rate_limited"},
		{context.Canceled, http.StatusServiceUnavailable, "transient_network"},
		{io.EOF, http.StatusServiceUnavailable, "transient_network"},
		{instameow.ErrMailboxMissing, http.StatusServiceUnavailable, "upstream_unavailable"},
		{fmt.Errorf("wrapped: %w", httpclient.ErrPageInternalServerError), http.StatusServiceUnavailable, "upstream_unavailable"},
	}
	for _, tc := range cases {
		status, category, _ := classifyInstagramLoginError(tc.err)
		if status != tc.status || category != tc.category {
			t.Errorf("classifyInstagramLoginError(%v) = (%d, %q), want (%d, %q)", tc.err, status, category, tc.status, tc.category)
		}
	}
}
