package auth

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestBrowserLoginPointsToInAppLoginOnWindows(t *testing.T) {
	if err := RunCookieImport(context.Background(), "--login", io.Discard, io.Discard); !errors.Is(err, errBrowserLoginWindows) {
		t.Fatalf("messenger login error = %v", err)
	}
	if err := RunInstagramBrowserLogin(context.Background(), io.Discard); !errors.Is(err, errBrowserLoginWindows) {
		t.Fatalf("instagram login error = %v", err)
	}
	if err := RunDefaultBrowserCookieImport(context.Background(), SiteMessenger, "", io.Discard); !errors.Is(err, errBrowserLoginWindows) {
		t.Fatalf("default browser cookie import error = %v", err)
	}
}

func TestFromBrowserReadsOnlyFirefoxOnWindows(t *testing.T) {
	appData := t.TempDir()
	t.Setenv("APPDATA", appData)
	err := RunCookieImport(context.Background(), "--from-browser", io.Discard, io.Discard)
	if err == nil || !strings.Contains(err.Error(), "in-app login") {
		t.Fatalf("error without Firefox = %v", err)
	}

	profile := filepath.Join(appData, "Mozilla", "Firefox", "Profiles", "test.default")
	if err := os.MkdirAll(profile, 0o700); err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite", filepath.Join(profile, "cookies.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`CREATE TABLE moz_cookies(host TEXT, name TEXT, value TEXT);
		INSERT INTO moz_cookies VALUES('.messenger.com','c_user','1'),('.messenger.com','xs','2')`); err != nil {
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	if err := RunCookieImport(context.Background(), "--from-browser", &out, io.Discard); err != nil {
		t.Fatal(err)
	}
	var cookies []browserCookie
	if err := json.Unmarshal(out.Bytes(), &cookies); err != nil || len(cookies) != 2 {
		t.Fatalf("imported %d cookies, %v", len(cookies), err)
	}
}
