package instagram

import (
	"context"
	"database/sql"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"messenger-native/backend/internal/infrastructure/database"
	"messenger-native/backend/internal/infrastructure/httpapi"
	"messenger-native/backend/internal/provider"

	"github.com/rs/zerolog"
	"go.mau.fi/mautrix-meta/pkg/instameow"
)

type Runtime struct{}

func (Runtime) ID() provider.ID                     { return provider.Instagram }
func (Runtime) Capabilities() []provider.Capability { return nil }
func (Runtime) Run(cfg provider.Config) {
	if cfg.Socket == "" || cfg.Database == "" || len(cfg.CookieImport) > 0 {
		log.Fatal("invalid Instagram backend configuration")
	}
	dir := filepath.Dir(cfg.Database)
	if err := os.MkdirAll(dir, 0700); err != nil {
		log.Fatal(err)
	}
	if err := os.Chmod(dir, 0700); err != nil {
		log.Fatal(err)
	}
	lock, err := database.AcquireLock(cfg.Database)
	if err != nil {
		log.Fatal(err)
	}
	defer lock.Close()
	key := make([]byte, database.KeySize)
	if _, err = io.ReadFull(os.Stdin, key); err != nil {
		log.Fatal("read database key: ", err)
	}
	if err = database.PrepareEncrypted(cfg.Database, key); err != nil {
		database.ZeroKey(key)
		log.Fatal(err)
	}
	db, err := sql.Open("sqlite3", database.EncryptedDSN(cfg.Database, key))
	database.ZeroKey(key)
	if err != nil {
		log.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	if err = database.ConfigureConnection(db, cfg.Database); err != nil {
		log.Fatal(err)
	}
	if _, err = db.Exec("CREATE TABLE IF NOT EXISTS instagram_sends (account TEXT NOT NULL, request_id TEXT NOT NULL, thread_id TEXT NOT NULL, body TEXT NOT NULL, state TEXT NOT NULL, message_id TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(account,request_id))"); err != nil {
		log.Fatal(err)
	}
	if err = initInstagramMessageSchema(db); err != nil {
		log.Fatal(err)
	}
	var hasCreatedAt int
	if err = db.QueryRow("SELECT count(*) FROM pragma_table_info('instagram_sends') WHERE name='created_at'").Scan(&hasCreatedAt); err != nil {
		log.Fatal(err)
	}
	if hasCreatedAt == 0 {
		if _, err = db.Exec("ALTER TABLE instagram_sends ADD COLUMN created_at INTEGER NOT NULL DEFAULT 0"); err != nil {
			log.Fatal(err)
		}
	}
	if err = database.SecureSidecars(cfg.Database); err != nil {
		log.Fatal(err)
	}
	if err = os.MkdirAll(filepath.Dir(cfg.Socket), 0700); err != nil {
		log.Fatal(err)
	}
	if err = os.Remove(cfg.Socket); err != nil && !errors.Is(err, os.ErrNotExist) {
		log.Fatal(err)
	}
	listener, err := net.Listen("unix", cfg.Socket)
	if err != nil {
		log.Fatal(err)
	}
	defer os.Remove(cfg.Socket)
	if err = os.Chmod(cfg.Socket, 0600); err != nil {
		log.Fatal(err)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	state := &runtimeState{db: db, ctx: ctx}
	mux := http.NewServeMux()
	state.routes(mux)
	scoped := httpapi.AccountScope(mux, state.account, func(r *http.Request) bool {
		return r.URL.Path == "/v1/health" || r.URL.Path == "/v1/login/cookies"
	})
	handler := httpapi.ErrorEnvelopeHandler(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// Keep account validation and the operation on the same session without
		// holding sessionMu across the network-bound cookie verification in login.
		if r.URL.Path == "/v1/login/cookies" {
			scoped.ServeHTTP(w, r)
			return
		}
		if r.URL.Path == "/v1/logout" {
			state.sessionMu.Lock()
			defer state.sessionMu.Unlock()
		} else {
			state.sessionMu.RLock()
			defer state.sessionMu.RUnlock()
		}
		scoped.ServeHTTP(w, r)
	}))
	server := &http.Server{Handler: handler, ReadHeaderTimeout: 5 * time.Second}
	go func() { _, _ = io.Copy(io.Discard, os.Stdin); stop() }()
	shutdownDone := make(chan struct{})
	go func() {
		defer close(shutdownDone)
		<-ctx.Done()
		shutdown, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = server.Shutdown(shutdown)
		state.sessionMu.Lock()
		state.disconnect()
		state.sessionMu.Unlock()
		state.bgWG.Wait()
	}()
	if err = server.Serve(listener); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Print(err)
	}
	stop()
	<-shutdownDone
}

type runtimeState struct {
	sessionMu     sync.RWMutex
	mu            sync.RWMutex
	loginMu       sync.Mutex
	client        *instameow.Client
	sessionCancel context.CancelFunc
	accountID     string
	username      string
	name          string
	avatar        string
	status        string
	revision      atomic.Int64
	threadIDs     map[string]string
	unread        map[string]unreadState
	countMu       sync.Mutex
	countClient   *instameow.Client
	countAt       time.Time
	countBaseline     map[string]unreadSnapshot
	resnapshotRunning bool
	typingUntil       map[string]map[int64]time.Time
	historyCache      instagramHistoryCache
	bgWG              sync.WaitGroup
	db                *sql.DB
	ctx               context.Context
}

func (s *runtimeState) longThreadID(id string) string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.threadIDs[id]
}

func (s *runtimeState) rememberThreadID(id, longID string) {
	if id == "" || longID == "" {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.threadIDs == nil {
		s.threadIDs = make(map[string]string)
	}
	s.threadIDs[id] = longID
}

func (s *runtimeState) rememberThreadIDForClient(client *instameow.Client, id, longID string) {
	if id == "" || longID == "" || client == nil {
		return
	}
	s.mu.Lock()
	if s.client == client {
		if s.threadIDs == nil {
			s.threadIDs = make(map[string]string)
		}
		s.threadIDs[id] = longID
	}
	s.mu.Unlock()
}

func (s *runtimeState) sessionCtx() context.Context {
	if s.ctx != nil {
		return s.ctx
	}
	return context.Background()
}

func (s *runtimeState) account() string { s.mu.RLock(); defer s.mu.RUnlock(); return s.accountID }
func (s *runtimeState) disconnect() {
	s.mu.Lock()
	c := s.client
	cancel := s.sessionCancel
	s.client = nil
	s.sessionCancel = nil
	s.accountID = ""
	s.username = ""
	s.name = ""
	s.avatar = ""
	s.status = ""
	s.threadIDs = nil
	s.unread = nil
	s.typingUntil = nil
	s.resnapshotRunning = false
	s.mu.Unlock()
	s.countMu.Lock()
	s.countClient = nil
	s.countBaseline = nil
	s.countAt = time.Time{}
	s.countMu.Unlock()
	s.historyCache.Clear()
	if cancel != nil {
		cancel()
	}
	if c != nil {
		c.Disconnect()
	}
	s.revision.Add(1)
}
func (s *runtimeState) snapshot() (*instameow.Client, string, string, string, string) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.client, s.accountID, s.name, s.username, s.avatar
}
func quietLog() zerolog.Logger { return zerolog.Nop() }
