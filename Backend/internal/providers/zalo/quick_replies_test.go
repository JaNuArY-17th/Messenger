package zalo

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func TestLocalQuickRepliesAccountScopeAndValidation(t *testing.T) {
	s := openTestZaloState(t)
	call := func(account, id string, handler http.HandlerFunc, body any) *httptest.ResponseRecorder {
		data, _ := json.Marshal(body)
		r := httptest.NewRequest("POST", "/", bytes.NewReader(data))
		r = r.WithContext(context.WithValue(r.Context(), httpapi.AccountIDKey{}, account))
		r.SetPathValue("id", id)
		w := httptest.NewRecorder()
		handler(w, r)
		return w
	}
	save := func(account, id, shortcut, body string) int {
		return call(account, "", s.saveLocalQuickReply, localQuickReply{id, shortcut, body}).Code
	}
	if code := save("a", "one", "/hello", " Xin chào "); code != 200 {
		t.Fatalf("save %d", code)
	}
	if code := save("a", "two", "hello", "duplicate"); code != 409 {
		t.Fatalf("duplicate %d", code)
	}
	if code := save("b", "one", "hello", "Other account"); code != 200 {
		t.Fatalf("other account %d", code)
	}
	if code := save("a", "bad", "two words", "x"); code != 400 {
		t.Fatalf("invalid %d", code)
	}
	if code := save("a", "one", "hello", "Updated"); code != 200 {
		t.Fatalf("update %d", code)
	}
	list := call("a", "", s.listLocalQuickReplies, nil)
	var replies []localQuickReply
	if json.Unmarshal(list.Body.Bytes(), &replies) != nil || len(replies) != 1 || replies[0].Text != "Updated" || replies[0].Shortcut != "hello" {
		t.Fatalf("list %s", list.Body)
	}
	if code := call("a", "one", s.deleteLocalQuickReply, nil).Code; code != 200 {
		t.Fatalf("delete %d", code)
	}
	if code := call("a", "one", s.deleteLocalQuickReply, nil).Code; code != 404 {
		t.Fatalf("delete missing %d", code)
	}
	other := call("b", "", s.listLocalQuickReplies, nil)
	if !bytes.Contains(other.Body.Bytes(), []byte("Other account")) {
		t.Fatal("other account was modified")
	}
}

func TestLocalQuickReplyLimit(t *testing.T) {
	s := openTestZaloState(t)
	tx, err := s.db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 500; i++ {
		if _, err = tx.Exec("INSERT INTO zalo_quick_replies VALUES(?,?,?,?)", "a", fmt.Sprint(i), fmt.Sprint(i), "text"); err != nil {
			t.Fatal(err)
		}
	}
	if err = tx.Commit(); err != nil {
		t.Fatal(err)
	}
	r := httptest.NewRequest("PUT", "/", bytes.NewBufferString("{\"id\":\"new\",\"shortcut\":\"new\",\"text\":\"text\"}"))
	r = r.WithContext(context.WithValue(r.Context(), httpapi.AccountIDKey{}, "a"))
	w := httptest.NewRecorder()
	s.saveLocalQuickReply(w, r)
	if w.Code != 409 {
		t.Fatalf("limit: %d", w.Code)
	}
}
