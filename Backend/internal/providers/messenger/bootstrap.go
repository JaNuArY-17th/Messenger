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
		log.Fatalf("prepare encrypted local database: %v", err)
	}
	stagingRoot := filepath.Join(filepath.Dir(databasePath), "Staging")
	if err := os.MkdirAll(stagingRoot, 0o700); err != nil {
		log.Fatalf("create staging directory: %v", err)
	}
	if err := os.Chmod(stagingRoot, 0o700); err != nil {
		log.Fatalf("secure staging directory: %v", err)
	}
	dsn := database.EncryptedDSN(databasePath, databaseKey)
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
	waStore := sqlstore.NewWithDB(db, "sqlite3", nil)
	if err := waStore.Upgrade(context.Background()); err != nil {
		log.Fatalf("upgrade E2EE device storage: %v", err)
	}
	if err := os.Chmod(databasePath, 0o600); err != nil {
		log.Fatalf("secure database: %v", err)
	}
	for _, sidecar := range []string{"-wal", "-shm"} {
		if err := os.Chmod(databasePath+sidecar, 0o600); err != nil && !errors.Is(err, os.ErrNotExist) {
			log.Fatalf("secure database sidecar %s: %v", sidecar, err)
		}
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
