package database

import (
	"database/sql"
	"net/url"
	"os"
	"path/filepath"
	"testing"
)

func TestFileURIWindowsPaths(t *testing.T) {
	for path, want := range map[string]string{
		`C:\Users\a b\100%#\m.sqlite`: "file:///C:/Users/a%20b/100%25%23/m.sqlite?mode=ro",
		`\\server\share\m.sqlite`:     "file:////server/share/m.sqlite?mode=ro",
	} {
		if got := FileURI(path, url.Values{"mode": {"ro"}}); got != want {
			t.Errorf("FileURI(%q) = %q, want %q", path, got, want)
		}
	}
}

func TestPrepareEncryptedHandlesUnicodeAndReservedCharacters(t *testing.T) {
	path := filepath.Join(t.TempDir(), "Đặng 100% #1", "messenger.sqlite")
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	key := make([]byte, KeySize)
	db, err := sql.Open("sqlite3", EncryptedDSN(path, key))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec("CREATE TABLE sample(value TEXT)"); err != nil {
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	if err := PrepareEncrypted(path, key); err != nil {
		t.Fatal(err)
	}
}
