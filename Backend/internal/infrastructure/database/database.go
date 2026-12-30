package database

import (
	"context"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strconv"

	sqlcipher "github.com/mutecomm/go-sqlcipher/v4"
)

const KeySize = 32

func AcquireLock(databasePath string) (*os.File, error) {
	lockFile, err := os.OpenFile(databasePath+".lock", os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	if err := os.Chmod(lockFile.Name(), 0o600); err != nil {
		lockFile.Close()
		return nil, err
	}
	if err := lockExclusive(lockFile); err != nil {
		lockFile.Close()
		return nil, err
	}
	if err := lockFile.Truncate(0); err != nil {
		lockFile.Close()
		return nil, err
	}
	if _, err := lockFile.WriteString(strconv.Itoa(os.Getpid()) + "\n"); err != nil {
		lockFile.Close()
		return nil, err
	}
	return lockFile, nil
}

func EncryptedDSN(path string, key []byte) string {
	query := url.Values{}
	query.Set("_pragma_key", "x'"+hex.EncodeToString(key)+"'")
	query.Set("_pragma_cipher_page_size", "4096")
	query.Set("_foreign_keys", "on")
	query.Set("_busy_timeout", "5000")
	return FileURI(path, query)
}

// FileURI builds a SQLite URI filename. On Windows a drive path needs forward
// slashes and a leading slash (file:///C:/...), or SQLite reads it as a host.
func FileURI(path string, query url.Values) string {
	if runtime.GOOS == "windows" {
		path = filepath.ToSlash(path)
		if filepath.VolumeName(path) != "" && path[0] != '/' {
			path = "/" + path
		}
	}
	return (&url.URL{Scheme: "file", Path: path, RawQuery: query.Encode()}).String()
}

// ConfigureConnection applies consistent SQLite durability, WAL, and file
// permission settings across all backend providers.
func ConfigureConnection(db *sql.DB, path string) error {
	if _, err := db.Exec(`PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON; PRAGMA busy_timeout=5000;`); err != nil {
		return fmt.Errorf("configure local database pragmas: %w", err)
	}
	return SecureSidecars(path)
}

// SecureSidecars restricts permissions on the database file and WAL/SHM sidecars.
func SecureSidecars(path string) error {
	if err := os.Chmod(path, 0o600); err != nil {
		return fmt.Errorf("secure database: %w", err)
	}
	for _, sidecar := range []string{"-wal", "-shm"} {
		if err := os.Chmod(path+sidecar, 0o600); err != nil && !errors.Is(err, os.ErrNotExist) {
			return fmt.Errorf("secure database sidecar %s: %w", sidecar, err)
		}
	}
	return nil
}

// ZeroKey wipes an in-memory encryption key slice after database initialization.
func ZeroKey(key []byte) {
	for i := range key {
		key[i] = 0
	}
}

func PrepareEncrypted(path string, key []byte) error {
	if len(key) != KeySize {
		return fmt.Errorf("database key must be %d bytes", KeySize)
	}
	tempPath := path + ".encrypted-migration"
	backupPath := path + ".plaintext-migration-backup"

	if _, err := os.Stat(path); errors.Is(err, os.ErrNotExist) {
		if err := recoverDatabaseMigration(path, tempPath, backupPath, key); err != nil {
			return err
		}
	} else if err != nil {
		return fmt.Errorf("inspect local database: %w", err)
	}

	info, err := os.Stat(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("inspect local database: %w", err)
	}
	if info.Size() == 0 {
		return migratePlaintextDatabase(path, key)
	}
	encrypted, err := sqlcipher.IsEncrypted(path)
	if err != nil {
		return fmt.Errorf("inspect local database format: %w", err)
	}
	if !encrypted {
		if _, err := os.Stat(backupPath); err == nil {
			return errors.New("both the active and migration-backup databases are plaintext; refusing to choose one automatically")
		}
		return migratePlaintextDatabase(path, key)
	}
	if err := verifyEncryptedDatabase(path, key); err != nil {
		return fmt.Errorf("open encrypted local database: %w", err)
	}
	if err := os.Remove(tempPath); err != nil && !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("remove stale encrypted migration file: %w", err)
	}
	if err := os.Remove(backupPath); err != nil && !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("remove verified plaintext migration backup: %w", err)
	}
	return nil
}

func recoverDatabaseMigration(path, tempPath, backupPath string, key []byte) error {
	if _, err := os.Stat(path); err == nil {
		return nil
	} else if !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("inspect local database during migration recovery: %w", err)
	}
	if _, err := os.Stat(tempPath); err == nil {
		if err := verifyEncryptedDatabase(tempPath, key); err == nil {
			if renameErr := os.Rename(tempPath, path); renameErr != nil {
				return fmt.Errorf("complete encrypted database migration: %w", renameErr)
			}
			return verifyEncryptedDatabase(path, key)
		}
		if err := os.Remove(tempPath); err != nil && !errors.Is(err, os.ErrNotExist) {
			return fmt.Errorf("remove incomplete encrypted migration file: %w", err)
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("inspect encrypted migration file: %w", err)
	}
	if _, err := os.Stat(backupPath); err == nil {
		if err := os.Rename(backupPath, path); err != nil {
			return fmt.Errorf("restore plaintext database after interrupted migration: %w", err)
		}
		return nil
	} else if !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("inspect plaintext migration backup: %w", err)
	}
	return nil
}

func migratePlaintextDatabase(path string, key []byte) error {
	tempPath := path + ".encrypted-migration"
	backupPath := path + ".plaintext-migration-backup"
	if _, err := os.Stat(backupPath); err == nil {
		return errors.New("plaintext migration backup already exists; refusing to overwrite it")
	} else if !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("inspect plaintext migration backup: %w", err)
	}
	if err := os.Remove(tempPath); err != nil && !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("remove incomplete encrypted migration file: %w", err)
	}

	source, err := sql.Open("sqlite3", path)
	if err != nil {
		return fmt.Errorf("open plaintext database for migration: %w", err)
	}
	sourceClosed := false
	defer func() {
		if !sourceClosed {
			_ = source.Close()
		}
	}()
	source.SetMaxOpenConns(1)
	if err := source.PingContext(context.Background()); err != nil {
		return fmt.Errorf("read plaintext database for migration: %w", err)
	}
	var busy, walFrames, checkpointedFrames int
	if err := source.QueryRow(`PRAGMA wal_checkpoint(TRUNCATE)`).Scan(&busy, &walFrames, &checkpointedFrames); err != nil || busy != 0 {
		if err != nil {
			return fmt.Errorf("checkpoint plaintext database before migration: %w", err)
		}
		return errors.New("plaintext database is still in use; migration was stopped")
	}
	if f, openErr := os.OpenFile(tempPath, os.O_CREATE|os.O_EXCL|os.O_RDWR, 0o600); openErr == nil {
		_ = f.Close()
	} else {
		return fmt.Errorf("create encrypted migration file: %w", openErr)
	}
	if _, err := source.ExecContext(context.Background(), `ATTACH DATABASE ? AS encrypted KEY ?`, tempPath, "x'"+hex.EncodeToString(key)+"'"); err != nil {
		_ = os.Remove(tempPath)
		return fmt.Errorf("create encrypted migration database: %w", err)
	}
	var exportStatus any
	if err := source.QueryRow(`SELECT sqlcipher_export('encrypted')`).Scan(&exportStatus); err != nil {
		_, _ = source.ExecContext(context.Background(), `DETACH DATABASE encrypted`)
		_ = os.Remove(tempPath)
		return fmt.Errorf("encrypt local database contents: %w", err)
	}
	if _, err := source.ExecContext(context.Background(), `DETACH DATABASE encrypted`); err != nil {
		_ = os.Remove(tempPath)
		return fmt.Errorf("close encrypted migration database: %w", err)
	}
	sourceClosed = true
	if err := source.Close(); err != nil {
		return fmt.Errorf("close plaintext database after migration: %w", err)
	}
	if err := os.Chmod(tempPath, 0o600); err != nil {
		return fmt.Errorf("secure encrypted migration file: %w", err)
	}
	if err := verifyEncryptedDatabase(tempPath, key); err != nil {
		return fmt.Errorf("verify encrypted migration output: %w", err)
	}
	for _, suffix := range []string{"-wal", "-shm"} {
		if err := os.Remove(path + suffix); err != nil && !errors.Is(err, os.ErrNotExist) {
			return fmt.Errorf("remove checkpointed plaintext database sidecar: %w", err)
		}
	}
	if err := os.Rename(path, backupPath); err != nil {
		return fmt.Errorf("preserve plaintext database during migration: %w", err)
	}
	if err := os.Rename(tempPath, path); err != nil {
		_ = os.Rename(backupPath, path)
		return fmt.Errorf("install encrypted local database: %w", err)
	}
	if err := verifyEncryptedDatabase(path, key); err != nil {
		_ = os.Remove(path)
		_ = os.Rename(backupPath, path)
		return fmt.Errorf("verify installed encrypted local database: %w", err)
	}
	if err := os.Remove(backupPath); err != nil {
		return fmt.Errorf("remove plaintext database after verified migration: %w", err)
	}
	if directory, err := os.Open(filepath.Dir(path)); err == nil {
		_ = directory.Sync()
		_ = directory.Close()
	}
	return nil
}

func verifyEncryptedDatabase(path string, key []byte) error {
	encrypted, err := sqlcipher.IsEncrypted(path)
	if err != nil {
		return err
	}
	if !encrypted {
		return errors.New("database file is not encrypted")
	}
	db, err := sql.Open("sqlite3", EncryptedDSN(path, key))
	if err != nil {
		return err
	}
	defer db.Close()
	var tableCount int
	if err := db.QueryRow(`SELECT count(*) FROM sqlite_master`).Scan(&tableCount); err != nil {
		return err
	}
	return nil
}
