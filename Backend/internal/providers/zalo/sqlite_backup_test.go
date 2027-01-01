package zalo

import (
	"context"
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func TestSQLiteBackupScopesAccountAndMerges(t *testing.T) {
	s := testState(t)
	_, err := s.db.Exec(`INSERT INTO zalo_threads(account,id,title) VALUES('42','u-1','Alice'),('43','u-2','Private');
	INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES
	('42','u-1','1','1','Alice','hello',100,0,0),('43','u-2','2','2','Private','secret',101,0,0);
	INSERT INTO zalo_session(id,credentials) VALUES(1,'credentials')`)
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), "backup.sqlite")
	call := func(account, method string) int {
		body, _ := json.Marshal(map[string]string{"path": path})
		r := httptest.NewRequest(method, "/", strings.NewReader(string(body)))
		r = r.WithContext(context.WithValue(r.Context(), httpapi.AccountIDKey{}, account))
		w := httptest.NewRecorder()
		s.sqliteBackup(w, r)
		if w.Code >= 500 {
			t.Log(w.Body.String())
		}
		return w.Code
	}
	if code := call("42", "POST"); code != 200 {
		t.Fatal(code)
	}
	if code := call("42", "POST"); code != 409 {
		t.Fatal("overwrote backup", code)
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(raw), "credentials") || strings.Contains(string(raw), "secret") {
		t.Fatal("leaked data")
	}
	if code := call("43", "PUT"); code != 400 {
		t.Fatal("accepted wrong account", code)
	}
	if _, err = s.db.Exec("DELETE FROM zalo_messages WHERE account='42'"); err != nil {
		t.Fatal(err)
	}
	if code := call("42", "PUT"); code != 200 {
		t.Fatal("import failed", code)
	}
	var body string
	if err = s.db.QueryRow("SELECT body FROM zalo_messages WHERE account='42' AND id='1'").Scan(&body); err != nil || body != "hello" {
		t.Fatal(body, err)
	}
	if code := call("42", "PUT"); code != 200 {
		t.Fatal("repeat failed", code)
	}
	var n int
	if err = s.db.QueryRow("SELECT count(*) FROM zalo_messages WHERE account='42'").Scan(&n); err != nil || n != 1 {
		t.Fatal(n, err)
	}
	if dsn := archiveDSN(path, "ro"); !strings.Contains(dsn, "immutable=1") {
		t.Fatalf("expected immutable=1 in read-only DSN, got %q", dsn)
	}
	if dsn := legacyPCCipherDSN(path, "k"); !strings.Contains(dsn, "immutable=1") {
		t.Fatalf("expected immutable=1 in legacy PC read-only DSN, got %q", dsn)
	}
}
