package auth

import (
	"database/sql"
	"path/filepath"
	"testing"
)

func TestInstagramCookieSelectionIsScoped(t *testing.T) {
	rows := []cookieRow{
		{host: ".instagram.com", name: "sessionid", value: "session"},
		{host: "www.instagram.com", name: "csrftoken", value: "csrf"},
		{host: ".instagram.com", name: "ds_user_id", value: "123"},
		{host: "instagram.com.evil.test", name: "sessionid", value: "wrong"},
		{host: ".facebook.com", name: "xs", value: "other"},
	}
	cookies := selectInstagramCookies(rows)
	if len(cookies) != 3 || cookies[0].Value != "session" {
		t.Fatalf("unexpected selection: %d", len(cookies))
	}
	if len(selectInstagramCookies(rows[:2])) != 0 {
		t.Fatal("accepted incomplete session")
	}
}

func TestReadInstagramCookiesFromSQLite(t *testing.T) {
	path := filepath.Join(t.TempDir(), "Cookies")
	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec("CREATE TABLE cookies(host_key TEXT, name TEXT, value TEXT, encrypted_value BLOB)")
	if err != nil {
		t.Fatal(err)
	}
	for _, row := range []cookieRow{{host: ".instagram.com", name: "sessionid", value: "session"}, {host: ".instagram.com", name: "csrftoken", value: "csrf"}, {host: ".instagram.com", name: "ds_user_id", value: "123"}} {
		if _, err = db.Exec("INSERT INTO cookies VALUES(?,?,?,?)", row.host, row.name, row.value, []byte(nil)); err != nil {
			t.Fatal(err)
		}
	}
	if err = db.Close(); err != nil {
		t.Fatal(err)
	}
	cookies, err := readInstagramChromiumCookies(path, "unused")
	if err != nil || len(cookies) != 3 {
		t.Fatalf("read failed: %v, count %d", err, len(cookies))
	}
}
