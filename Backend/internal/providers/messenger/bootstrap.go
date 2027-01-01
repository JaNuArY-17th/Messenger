package messenger

import (
	"context"
	"database/sql"
	"errors"
	"messenger-native/backend/internal/infrastructure/database"
	"messenger-native/backend/internal/providers/messenger/auth"
	"messenger-native/backend/internal/providers/messenger/mapping"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	"messenger-native/backend/internal/providers/messenger/storage/schema"

	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"

	"go.mau.fi/whatsmeow/store/sqlstore"
)

func Run(args []string, socketPath, databasePath string) {
	if len(args) > 0 && args[0] == "cookie-import" {
		if len(args) != 2 {
			fmt.Fprintln(os.Stderr, "cookie-import expects --from-browser or --login")
			os.Exit(2)
		}
		if err := auth.RunCookieImport(context.Background(), args[1], os.Stdout, os.Stderr); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}
	if socketPath == "" || databasePath == "" {
		log.Fatal("-socket and -database are required")
	}
	if err := os.MkdirAll(filepath.Dir(databasePath), 0o700); err != nil {
		log.Fatalf("create database directory: %v", err)
	}
	if err := os.Chmod(filepath.Dir(databasePath), 0o700); err != nil {
		log.Fatalf("secure database directory: %v", err)
	}
	lockFile, err := database.AcquireLock(databasePath)
	if err != nil {
		log.Fatalf("another local backend already owns this database or its lock is unavailable: %v", err)
	}
	defer lockFile.Close()
	databaseKey := make([]byte, database.KeySize)
	if _, err := io.ReadFull(os.Stdin, databaseKey); err != nil {
		log.Fatalf("read local database key from parent process: %v", err)
	}
	if err := database.PrepareEncrypted(databasePath, databaseKey); err != nil {
		database.ZeroKey(databaseKey)
		log.Fatalf("prepare encrypted local database: %v", err)
	}
	stagingRoot := filepath.Join(filepath.Dir(databasePath), "Staging")
	if err := os.MkdirAll(stagingRoot, 0o700); err != nil {
		database.ZeroKey(databaseKey)
		log.Fatalf("create staging directory: %v", err)
	}
	if err := os.Chmod(stagingRoot, 0o700); err != nil {
		database.ZeroKey(databaseKey)
		log.Fatalf("secure staging directory: %v", err)
	}
	dsn := database.EncryptedDSN(databasePath, databaseKey)
	database.ZeroKey(databaseKey)
	db, err := sql.Open("sqlite3", dsn)
	if err != nil {
		log.Fatalf("open database: %v", err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	if err := db.Ping(); err != nil {
		log.Fatalf("unlock encrypted local database: %v", err)
	}
	if err := schema.CheckDatabaseSchemaVersion(db); err != nil {
		log.Fatalf("check local database schema compatibility: %v", err)
	}
	if err := schema.EnsureBaseSchema(db); err != nil {
		log.Fatalf("initialize database: %v", err)
	}
	if err := schema.MigrateDatabaseSchema(context.Background(), db); err != nil {
		log.Fatalf("migrate local database schema: %v", err)
	}
	if err := schema.EnsureTableColumn(db, "outbox", "message_id", `ALTER TABLE outbox ADD COLUMN message_id TEXT NOT NULL DEFAULT ''`); err != nil {
		log.Fatalf("initialize send confirmations: %v", err)
	}
	if _, err := db.Exec(conversationThemeSchema); err != nil {
		log.Fatalf("initialize conversation themes: %v", err)
	}
	if err := mapping.RepairAvatarURLs(context.Background(), db); err != nil {
		log.Fatalf("repair avatar URLs: %v", err)
	}
	if err := recoverInterruptedOutbox(context.Background(), db); err != nil {
		log.Fatalf("recover interrupted outgoing messages: %v", err)
	}
	if err := repairWhatsmeowSchemaIfVersionMissing(context.Background(), db); err != nil {
		log.Fatalf("repair E2EE device storage schema: %v", err)
	}
	waStore := sqlstore.NewWithDB(db, "sqlite3", nil)
	if err := waStore.Upgrade(context.Background()); err != nil {
		log.Fatalf("upgrade E2EE device storage: %v", err)
	}
	if err := database.ConfigureConnection(db, databasePath); err != nil {
		log.Fatalf("configure local database: %v", err)
	}

	if err := os.MkdirAll(filepath.Dir(socketPath), 0o700); err != nil {
		log.Fatalf("create socket directory: %v", err)
	}
	if err := os.Remove(socketPath); err != nil && !errors.Is(err, os.ErrNotExist) {
		log.Fatalf("remove stale socket: %v", err)
	}
	listener, err := net.Listen("unix", socketPath)
	if err != nil {
		log.Fatalf("listen on local API socket: %v", err)
	}
	defer os.Remove(socketPath)
	if err := os.Chmod(socketPath, 0o600); err != nil {
		log.Fatalf("secure local API socket: %v", err)
	}

	mux := http.NewServeMux()
	state := &messengerRuntime{stagingRoot: stagingRoot, db: db, waStore: waStore, events: eventstore.New(), backfill: newBackfillCoordinator()}
	registerRoutes(mux, state)
	server := &http.Server{
		Handler:           errorEnvelopeHandler(accountScopeHandler(mux, state)),
		ReadHeaderTimeout: 5 * time.Second,
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	go func() {
		_, _ = io.Copy(io.Discard, os.Stdin)
		stop()
	}()
	go func() {
		<-ctx.Done()
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = server.Shutdown(shutdownCtx)
	}()

	log.Printf("local API listening on %s", socketPath)
	if err := server.Serve(listener); err != nil && !errors.Is(err, http.ErrServerClosed) {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

// repairWhatsmeowSchemaIfVersionMissing recovers databases where an earlier
// account switch cleared whatsmeow_version along with the empty whatsmeow_*
// tables. When whatsmeow_version has no rows and whatsmeow_device is empty,
// dropping the whatsmeow_* tables lets waStore.Upgrade recreate them cleanly
// at the current schema version.
func repairWhatsmeowSchemaIfVersionMissing(ctx context.Context, db *sql.DB) error {
	hasDevice, err := schema.TableExists(ctx, db, "whatsmeow_device")
	if err != nil || !hasDevice {
		return err
	}
	hasVersion, err := schema.TableExists(ctx, db, "whatsmeow_version")
	if err != nil {
		return err
	}
	if hasVersion {
		var versionRows int
		if err := db.QueryRowContext(ctx, `SELECT COUNT(*) FROM whatsmeow_version`).Scan(&versionRows); err != nil {
			return err
		}
		if versionRows > 0 {
			return nil
		}
	}
	var deviceRows int
	if err := db.QueryRowContext(ctx, `SELECT COUNT(*) FROM whatsmeow_device`).Scan(&deviceRows); err != nil {
		return err
	}
	if deviceRows > 0 {
		// Only recover the version when every existing table matches the
		// schema produced by the installed whatsmeow migrator.
		reference, err := sql.Open("sqlite3", ":memory:?_foreign_keys=on")
		if err != nil {
			return err
		}
		defer reference.Close()
		if err = sqlstore.NewWithDB(reference, "sqlite3", nil).Upgrade(ctx); err != nil {
			return err
		}
		rows, err := db.QueryContext(ctx, `SELECT name, sql FROM sqlite_master WHERE type='table' AND name GLOB 'whatsmeow_*' AND name!='whatsmeow_version'`)
		if err != nil {
			return err
		}
		type tableDefinition struct{ name, ddl string }
		var definitions []tableDefinition
		for rows.Next() {
			var item tableDefinition
			if err = rows.Scan(&item.name, &item.ddl); err != nil {
				rows.Close()
				return err
			}
			definitions = append(definitions, item)
		}
		err = rows.Err()
		rows.Close()
		if err != nil {
			return err
		}
		var expectedTables int
		if err = reference.QueryRowContext(ctx, `SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name GLOB 'whatsmeow_*' AND name!='whatsmeow_version'`).Scan(&expectedTables); err != nil {
			return err
		}
		if len(definitions) != expectedTables {
			return fmt.Errorf("cannot safely recover incomplete whatsmeow schema")
		}
		for _, item := range definitions {
			var ddl string
			if err = reference.QueryRowContext(ctx, `SELECT sql FROM sqlite_master WHERE type='table' AND name=?`, item.name).Scan(&ddl); err != nil || ddl != item.ddl {
				return fmt.Errorf("cannot safely recover whatsmeow schema for %s", item.name)
			}
		}
		var version int
		var compat sql.NullInt64
		if err = reference.QueryRowContext(ctx, "SELECT version, compat FROM whatsmeow_version LIMIT 1").Scan(&version, &compat); err != nil {
			return err
		}
		tx, err := db.BeginTx(ctx, nil)
		if err != nil {
			return err
		}
		defer tx.Rollback()
		if _, err = tx.ExecContext(ctx, "CREATE TABLE IF NOT EXISTS whatsmeow_version (version INTEGER, compat INTEGER)"); err != nil {
			return err
		}
		if _, err = tx.ExecContext(ctx, "INSERT INTO whatsmeow_version (version, compat) VALUES (?, ?)", version, compat); err != nil {
			return err
		}
		return tx.Commit()
	}
	rows, err := db.QueryContext(ctx, `SELECT name FROM sqlite_master WHERE type='table' AND name LIKE 'whatsmeow_%'`)
	if err != nil {
		return err
	}
	var tables []string
	for rows.Next() {
		var name string
		if err := rows.Scan(&name); err != nil {
			_ = rows.Close()
			return err
		}
		tables = append(tables, name)
	}
	if err := rows.Err(); err != nil {
		_ = rows.Close()
		return err
	}
	_ = rows.Close()

	var foreignKeys int
	_ = db.QueryRowContext(ctx, `PRAGMA foreign_keys`).Scan(&foreignKeys)
	if _, err := db.ExecContext(ctx, `PRAGMA foreign_keys = OFF`); err != nil {
		return err
	}
	defer func() {
		if foreignKeys != 0 {
			_, _ = db.ExecContext(ctx, `PRAGMA foreign_keys = ON`)
		}
	}()
	for _, name := range tables {
		if _, err := db.ExecContext(ctx, `DROP TABLE IF EXISTS "`+name+`"`); err != nil {
			return err
		}
	}
	log.Printf("repaired empty whatsmeow_version by dropping %d empty whatsmeow_* tables", len(tables))
	return nil
}
