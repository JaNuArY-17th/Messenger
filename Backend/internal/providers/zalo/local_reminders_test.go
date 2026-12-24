package zalo

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func TestLocalRemindersAccountScopeAndValidation(t *testing.T) {
	s := openTestZaloState(t)
	if _, err := s.db.Exec("INSERT INTO zalo_threads(account,id,title) VALUES('a','u-1','One'),('a','u-2','Two'),('b','u-1','Other')"); err != nil {
		t.Fatal(err)
	}
	call := func(account, thread, id string, handler http.HandlerFunc, body any) *httptest.ResponseRecorder {
		data, _ := json.Marshal(body)
		r := httptest.NewRequest("PUT", "/", bytes.NewReader(data))
		r = r.WithContext(context.WithValue(r.Context(), httpapi.AccountIDKey{}, account))
		r.SetPathValue("id", thread)
		r.SetPathValue("reminderID", id)
		w := httptest.NewRecorder()
		handler(w, r)
		return w
	}
	item := localReminder{ID: "one", ThreadID: "u-1", Title: "  Call  ", RemindAt: time.Now().Add(time.Hour).UnixMilli()}
	if w := call("a", "", "", s.saveLocalReminder, item); w.Code != 200 {
		t.Fatalf("save %d %s", w.Code, w.Body)
	}
	other := item
	other.ThreadID = "u-2"
	if w := call("a", "", "", s.saveLocalReminder, other); w.Code != 409 {
		t.Fatalf("collision %d %s", w.Code, w.Body)
	}
	if w := call("b", "", "", s.saveLocalReminder, item); w.Code != 200 {
		t.Fatalf("other account %d %s", w.Code, w.Body)
	}
	bad := item
	bad.ID = "past"
	bad.RemindAt = 1
	if w := call("a", "", "", s.saveLocalReminder, bad); w.Code != 400 {
		t.Fatalf("past %d", w.Code)
	}
	bad = item
	bad.ID = "missing"
	bad.ThreadID = "u-9"
	if w := call("a", "", "", s.saveLocalReminder, bad); w.Code != 404 {
		t.Fatalf("missing %d", w.Code)
	}
	item.Completed = true
	if w := call("a", "", "", s.saveLocalReminder, item); w.Code != 200 {
		t.Fatalf("complete %d", w.Code)
	}
	w := call("a", "u-1", "", s.listLocalReminders, nil)
	var list []localReminder
	if json.Unmarshal(w.Body.Bytes(), &list) != nil || len(list) != 1 || !list[0].Completed || list[0].Title != "Call" {
		t.Fatalf("list %s", w.Body)
	}
	if w := call("a", "u-2", "one", s.deleteLocalReminder, nil); w.Code != 404 {
		t.Fatalf("wrong thread %d", w.Code)
	}
	if w := call("a", "u-1", "one", s.deleteLocalReminder, nil); w.Code != 200 {
		t.Fatalf("delete %d", w.Code)
	}
	w = call("b", "", "", s.listLocalReminders, nil)
	if json.Unmarshal(w.Body.Bytes(), &list) != nil || len(list) != 1 {
		t.Fatalf("other list %s", w.Body)
	}
}
