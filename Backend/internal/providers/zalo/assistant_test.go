package zalo

import (
	"context"
	"net/http/httptest"
	"strings"
	"testing"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func TestAssistantRequiresExplicitAccountAndThreadPermission(t *testing.T) {
	s := testState(t)
	_, err := s.db.Exec(`INSERT INTO zalo_threads(account,id,title) VALUES('42','u-1','Alice'),('42','u-2','Bob'),('43','u-1','Other');
	INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES
	('42','u-1','1','1','Alice','hello',100,0,0),('42','u-1','2','1','Alice','deleted',101,0,1),
	('42','u-2','3','2','Bob','private',102,0,0),('43','u-1','4','1','Other','secret',103,0,0)`)
	if err != nil {
		t.Fatal(err)
	}
	call := func(account, method, path, body string) (int, string) {
		r := httptest.NewRequest(method, path, strings.NewReader(body))
		r = r.WithContext(context.WithValue(r.Context(), httpapi.AccountIDKey{}, account))
		w := httptest.NewRecorder()
		if method == "PUT" {
			s.assistantSettings(w, r)
		} else {
			s.assistantRead(w, r)
		}
		return w.Code, w.Body.String()
	}
	read := "/v1/zalo/assistant/read?thread=u-1"
	if code, _ := call("42", "GET", read, ""); code != 403 {
		t.Fatal(code)
	}
	if code, _ := call("42", "PUT", "/", `{"enabled":true,"threads":["u-1"]}`); code != 200 {
		t.Fatal(code)
	}
	code, body := call("42", "GET", read, "")
	if code != 200 || !strings.Contains(body, "hello") || strings.Contains(body, "deleted") || strings.Contains(body, "secret") {
		t.Fatal(code, body)
	}
	if code, _ := call("42", "GET", "/?thread=u-2", ""); code != 403 {
		t.Fatal(code)
	}
	if code, _ := call("43", "GET", read, ""); code != 403 {
		t.Fatal(code)
	}
	if code, _ := call("42", "PUT", "/", `{"enabled":false,"threads":["u-1"]}`); code != 200 {
		t.Fatal(code)
	}
	if code, _ := call("42", "GET", read, ""); code != 403 {
		t.Fatal(code)
	}
}
