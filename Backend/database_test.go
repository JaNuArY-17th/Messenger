package main

import (
	"database/sql"
	"os"
	"path/filepath"
	"testing"

	sqlcipher "github.com/mutecomm/go-sqlcipher/v4"
	_ "modernc.org/sqlite"
)

func TestPrepareEncryptedDatabaseMigratesPlaintextAndPreservesRows(t *testing.T) {
	path := filepath.Join(t.TempDir(), "messenger.sqlite")
	legacy, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := legacy.Exec(`CREATE TABLE secret_rows (id INTEGER PRIMARY KEY, payload BLOB NOT NULL); INSERT INTO secret_rows VALUES (1, X'00FF1020')`); err != nil {
		legacy.Close()
		t.Fatal(err)
	}
	if err := legacy.Close(); err != nil {
		t.Fatal(err)
	}
	key := []byte("0123456789abcdef0123456789abcdef")
	if err := prepareEncryptedDatabase(path, key); err != nil {
		t.Fatalf("encrypt existing database: %v", err)
	}
	if encrypted, err := sqlcipher.IsEncrypted(path); err != nil || !encrypted {
		t.Fatalf("encrypted database detection = %t, %v; want true, nil", encrypted, err)
	}
	if _, err := os.Stat(path + ".plaintext-migration-backup"); !os.IsNotExist(err) {
		t.Fatalf("plaintext migration backup still exists: %v", err)
	}
	db, err := sql.Open("sqlite3", encryptedDatabaseDSN(path, key))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	var payload []byte
	if err := db.QueryRow(`SELECT payload FROM secret_rows WHERE id=1`).Scan(&payload); err != nil {
		t.Fatal(err)
	}
	if got, want := string(payload), string([]byte{0, 0xff, 0x10, 0x20}); got != want {
		t.Fatalf("migrated payload = %x, want %x", payload, []byte(want))
	}
}

func TestDatabaseLockEnforcesSingleWriterAndReleasesOnClose(t *testing.T) {
	path := filepath.Join(t.TempDir(), "messenger.sqlite")
	first, err := acquireDatabaseLock(path)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := acquireDatabaseLock(path); err == nil {
		t.Fatal("second backend acquired the database lock while the first held it")
	}
	if err := first.Close(); err != nil {
		t.Fatal(err)
	}
	third, err := acquireDatabaseLock(path)
	if err != nil {
		t.Fatalf("database lock was not released on close: %v", err)
	}
	if err := third.Close(); err != nil {
		t.Fatal(err)
	}
}

func TestRecoverDatabaseMigrationPromotesVerifiedEncryptedTemporaryFile(t *testing.T) {
	directory := t.TempDir()
	path := filepath.Join(directory, "messenger.sqlite")
	tempPath := path + ".encrypted-migration"
	backupPath := path + ".plaintext-migration-backup"
	key := []byte("0123456789abcdef0123456789abcdef")
	db, err := sql.Open("sqlite3", encryptedDatabaseDSN(tempPath, key))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`CREATE TABLE migrated (value TEXT); INSERT INTO migrated VALUES ('recovered')`); err != nil {
		db.Close()
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}

	if err := recoverDatabaseMigration(path, tempPath, backupPath, key); err != nil {
		t.Fatalf("recover verified encrypted temporary database: %v", err)
	}
	if err := verifyEncryptedDatabase(path, key); err != nil {
		t.Fatalf("recovered database is not readable with the expected key: %v", err)
	}
	if _, err := os.Stat(tempPath); !os.IsNotExist(err) {
		t.Fatalf("temporary migration file still exists: %v", err)
	}
}

func TestRecoverDatabaseMigrationRestoresPlaintextBackupWhenTemporaryFileIsInvalid(t *testing.T) {
	directory := t.TempDir()
	path := filepath.Join(directory, "messenger.sqlite")
	tempPath := path + ".encrypted-migration"
	backupPath := path + ".plaintext-migration-backup"
	key := []byte("0123456789abcdef0123456789abcdef")
	legacy, err := sql.Open("sqlite", backupPath)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := legacy.Exec(`CREATE TABLE recovered (value TEXT); INSERT INTO recovered VALUES ('plaintext preserved')`); err != nil {
		legacy.Close()
		t.Fatal(err)
	}
	if err := legacy.Close(); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(tempPath, []byte("incomplete"), 0o600); err != nil {
		t.Fatal(err)
	}

	if err := recoverDatabaseMigration(path, tempPath, backupPath, key); err != nil {
		t.Fatalf("restore plaintext backup after interrupted migration: %v", err)
	}
	if _, err := os.Stat(tempPath); !os.IsNotExist(err) {
		t.Fatalf("invalid temporary migration file still exists: %v", err)
	}
	recovered, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer recovered.Close()
	var value string
	if err := recovered.QueryRow(`SELECT value FROM recovered`).Scan(&value); err != nil {
		t.Fatal(err)
	}
	if value != "plaintext preserved" {
		t.Fatalf("recovered value = %q, want %q", value, "plaintext preserved")
	}
}

func TestWrongDatabaseKeyDoesNotModifyEncryptedFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), "messenger.sqlite")
	key := []byte("0123456789abcdef0123456789abcdef")
	db, err := sql.Open("sqlite3", encryptedDatabaseDSN(path, key))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`CREATE TABLE preserved (value TEXT); INSERT INTO preserved VALUES ('still here')`); err != nil {
		db.Close()
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	before, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	wrongKey := []byte("abcdef0123456789abcdef0123456789")
	if err := prepareEncryptedDatabase(path, wrongKey); err == nil {
		t.Fatal("opening an encrypted database with the wrong key unexpectedly succeeded")
	}
	after, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if string(after) != string(before) {
		t.Fatal("wrong-key check modified the encrypted database")
	}
}
