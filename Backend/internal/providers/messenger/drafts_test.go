package messenger

import (
	"context"
	"database/sql"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"

	_ "modernc.org/sqlite"
)

func TestDraftsAreScopedToAccountAndCanBeCleared(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	db.SetMaxOpenConns(1)
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE drafts (account_id TEXT NOT NULL, thread_id TEXT NOT NULL, body TEXT NOT NULL, updated_at INTEGER NOT NULL, PRIMARY KEY(account_id, thread_id))`); err != nil {
		t.Fatal(err)
	}
	state := &messengerRuntime{db: db}
	mux := http.NewServeMux()
	registerDraftRoutes(mux, state)
	request := func(method, account, body string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(method, "/v1/threads/thread-1/draft", strings.NewReader(body))
		req.SetPathValue("threadID", "thread-1")
		req = req.WithContext(context.WithValue(req.Context(), accountIDContextKey{}, account))
		response := httptest.NewRecorder()
		mux.ServeHTTP(response, req)
		return response
	}
	if got := request("GET", "account-a", ""); got.Code != http.StatusOK || got.Body.String() != `{"body":""}`+"\n" {
		t.Fatalf("empty draft response = %d %s", got.Code, got.Body.String())
	}
	if got := request("PUT", "account-a", `{"body":"draft A"}`); got.Code != http.StatusOK {
		t.Fatalf("save response = %d %s", got.Code, got.Body.String())
	}
	if got := request("PUT", "account-b", `{"body":"draft B"}`); got.Code != http.StatusOK {
		t.Fatalf("save second account response = %d %s", got.Code, got.Body.String())
	}
	for account, want := range map[string]string{"account-a": "draft A", "account-b": "draft B"} {
		got := request("GET", account, "")
		if got.Code != http.StatusOK || !strings.Contains(got.Body.String(), `"body":"`+want+`"`) {
			t.Errorf("draft for %s = %d %s", account, got.Code, got.Body.String())
		}
	}
	if got := request("PUT", "account-a", `{"body":""}`); got.Code != http.StatusOK {
		t.Fatalf("clear response = %d %s", got.Code, got.Body.String())
	}
	if got := request("GET", "account-a", ""); !strings.Contains(got.Body.String(), `"body":""`) {
		t.Fatalf("cleared draft response = %s", got.Body.String())
	}
	if got := request("GET", "", ""); got.Code != http.StatusBadRequest {
		t.Fatalf("missing account status = %d, want 400", got.Code)
	}
}

func TestDraftSurvivesDatabaseReopen(t *testing.T) {
	databasePath := filepath.Join(t.TempDir(), "drafts.sqlite")
	db, err := sql.Open("sqlite", databasePath)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`CREATE TABLE drafts (account_id TEXT NOT NULL, thread_id TEXT NOT NULL, body TEXT NOT NULL, updated_at INTEGER NOT NULL, PRIMARY KEY(account_id, thread_id))`); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	registerDraftRoutes(mux, &messengerRuntime{db: db})
	put := httptest.NewRequest("PUT", "/v1/threads/thread-1/draft", strings.NewReader(`{"body":"kept across restart"}`))
	put.SetPathValue("threadID", "thread-1")
	put = put.WithContext(context.WithValue(put.Context(), accountIDContextKey{}, "account-a"))
	putResponse := httptest.NewRecorder()
	mux.ServeHTTP(putResponse, put)
	if putResponse.Code != http.StatusOK {
		t.Fatalf("save draft status = %d: %s", putResponse.Code, putResponse.Body.String())
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}

	db, err = sql.Open("sqlite", databasePath)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	mux = http.NewServeMux()
	registerDraftRoutes(mux, &messengerRuntime{db: db})
	get := httptest.NewRequest("GET", "/v1/threads/thread-1/draft", nil)
	get.SetPathValue("threadID", "thread-1")
	get = get.WithContext(context.WithValue(get.Context(), accountIDContextKey{}, "account-a"))
	getResponse := httptest.NewRecorder()
	mux.ServeHTTP(getResponse, get)
	if getResponse.Code != http.StatusOK || !strings.Contains(getResponse.Body.String(), `"body":"kept across restart"`) {
		t.Fatalf("restored draft = %d %s", getResponse.Code, getResponse.Body.String())
	}
}
