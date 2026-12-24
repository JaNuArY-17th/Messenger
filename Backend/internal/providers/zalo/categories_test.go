package zalo

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func TestCategoriesMigrateLegacyAndStayAccountScoped(t *testing.T) {
	s := testState(t)
	if _, err := s.db.Exec(`INSERT INTO zalo_threads(account,id,title,updated) VALUES('42','u-123','Alice',1);
		INSERT INTO zalo_thread_prefs(account,id,category) VALUES('42','u-123','Work')`); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	s.routes(mux)
	handler := httpapi.AccountScope(mux, s.activeAccount, func(*http.Request) bool { return false })
	call := func(account, method, path, body string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		req.Header.Set("X-Account-ID", account)
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		return rec
	}
	res := call("42", "GET", "/v1/zalo/categories", "")
	if res.Code != 200 || !strings.Contains(res.Body.String(), `"name":"Work"`) || !strings.Contains(res.Body.String(), `"name":"Công việc"`) {
		t.Fatalf("categories %d %s", res.Code, res.Body.String())
	}
	assigned := call("42", "GET", "/v1/zalo/threads/u-123/categories", "")
	if assigned.Code != 200 || !strings.Contains(assigned.Body.String(), `"name":"Work"`) {
		t.Fatalf("migration %d %s", assigned.Code, assigned.Body.String())
	}
	if err := s.bootstrapCategories("43"); err != nil {
		t.Fatal(err)
	}
	var otherCount int
	if err := s.db.QueryRow(`SELECT count(*) FROM zalo_categories WHERE account='43' AND name='Work'`).Scan(&otherCount); err != nil || otherCount != 0 {
		t.Fatalf("account leak count=%d err=%v", otherCount, err)
	}
	// A removed legacy assignment remains removed on later catalog reads.
	if _, err := s.db.Exec(`DELETE FROM zalo_thread_categories WHERE account='42' AND thread='u-123'`); err != nil {
		t.Fatal(err)
	}
	_ = call("42", "GET", "/v1/zalo/categories", "")
	assigned = call("42", "GET", "/v1/zalo/threads/u-123/categories", "")
	if assigned.Code != 200 || strings.Contains(assigned.Body.String(), `"name":"Work"`) {
		t.Fatalf("legacy assignment reappeared %s", assigned.Body.String())
	}
}

func TestCategoryCRUDAndReplaceAssignments(t *testing.T) {
	s := testState(t)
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
	created := call("POST", "/v1/zalo/categories", `{"name":"Study","color":"#7B5CF6","position":9}`)
	if created.Code != 200 || !strings.Contains(created.Body.String(), `"name":"Study"`) {
		t.Fatalf("create %d %s", created.Code, created.Body.String())
	}
	var item zaloCategory
	if err := json.Unmarshal(created.Body.Bytes(), &item); err != nil {
		t.Fatal(err)
	}
	if _, err := s.db.Exec(`INSERT INTO zalo_threads(account,id,title,updated) VALUES('42','g-7','Group',1)`); err != nil {
		t.Fatal(err)
	}
	put := call("PUT", "/v1/zalo/threads/g-7/categories", `{"categoryIDs":["`+item.ID+`","`+item.ID+`"]}`)
	if put.Code != 200 {
		t.Fatalf("assign %d %s", put.Code, put.Body.String())
	}
	got := call("GET", "/v1/zalo/threads/g-7/categories", "")
	if got.Code != 200 || strings.Count(got.Body.String(), `"id":"`+item.ID+`"`) != 1 {
		t.Fatalf("get assigned %d %s", got.Code, got.Body.String())
	}
	bad := call("PUT", "/v1/zalo/threads/g-7/categories", `{"categoryIDs":["missing"]}`)
	if bad.Code != 404 {
		t.Fatalf("missing category status %d", bad.Code)
	}
	deleted := call("DELETE", "/v1/zalo/categories/"+item.ID, "")
	if deleted.Code != 200 {
		t.Fatalf("delete %d %s", deleted.Code, deleted.Body.String())
	}
	got = call("GET", "/v1/zalo/threads/g-7/categories", "")
	if got.Code != 200 || strings.Contains(got.Body.String(), item.ID) {
		t.Fatalf("assignment not removed %d %s", got.Code, got.Body.String())
	}
	invalid := call("POST", "/v1/zalo/categories", `{"name":"Bad","color":"red"}`)
	if invalid.Code != 400 {
		t.Fatalf("invalid color status %d", invalid.Code)
	}
}

func TestStrangerFlagsRequireCompleteFriendSync(t *testing.T) {
	s := testState(t)
	threads := []thread{{ID: "u-1"}, {ID: "u-2"}, {ID: "g-3", IsGroup: true}}
	if err := hydrateStrangerFlags(s.db, "42", threads); err != nil {
		t.Fatal(err)
	}
	if threads[0].IsStranger != nil || threads[1].IsStranger != nil {
		t.Fatal("unknown friend state was classified before sync")
	}
	if _, err := s.db.Exec(`INSERT INTO zalo_friend_sync(account,completed) VALUES('42',1); INSERT INTO zalo_friend_ids(account,user_id) VALUES('42','1')`); err != nil {
		t.Fatal(err)
	}
	if err := hydrateStrangerFlags(s.db, "42", threads); err != nil {
		t.Fatal(err)
	}
	if threads[0].IsStranger == nil || *threads[0].IsStranger {
		t.Fatal("known friend should not be stranger")
	}
	if threads[1].IsStranger == nil || !*threads[1].IsStranger {
		t.Fatal("non-friend should be stranger after complete sync")
	}
	if threads[2].IsStranger != nil {
		t.Fatal("group must not be a stranger")
	}
}
