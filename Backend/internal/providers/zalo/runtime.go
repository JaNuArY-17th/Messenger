package zalo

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

	"github.com/amrakk/zcago"
	"github.com/amrakk/zcago/listener"
	"messenger-native/backend/internal/infrastructure/database"
	"messenger-native/backend/internal/infrastructure/httpapi"
	"messenger-native/backend/internal/provider"
)

type Runtime struct{}

func (Runtime) ID() provider.ID                     { return provider.Zalo }
func (Runtime) Capabilities() []provider.Capability { return nil }

type state struct {
	importMu        sync.Mutex
	backupJobMu     sync.Mutex
	backupJob       *backupImportJob
	importMediaRoot string
	monitorOnly     bool
	connection      string
	authMu          sync.Mutex
	preloadWake     chan struct{}
	cloudWake       chan struct{}
	diagnostics     syncDiagnostics
	attempt         int64
	mu              sync.RWMutex
	db              *sql.DB
	ctx             context.Context
	client          zcago.API
	listener        listener.Listener
	cancel          context.CancelFunc
	qrCancel        context.CancelFunc
	qrImage         string
	qrState         string
	authFailure     string
	account         string
	name            string
	avatar          string
	revision        atomic.Int64
	listenerErrors  atomic.Int64
	history         *historySync
	phone           *phoneSync
	phoneResult     phoneStatus
	syncStatus      string
	mobileTempKey   string
	hydrated        sync.Map
	typing          map[string]map[string]time.Time
}

func (Runtime) Run(cfg provider.Config) {
	if cfg.Socket == "" || cfg.Database == "" || len(cfg.CookieImport) != 0 {
		log.Fatal("invalid Zalo configuration")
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
		log.Fatal(err)
	}
	if err = database.PrepareEncrypted(cfg.Database, key); err != nil {
		log.Fatal(err)
	}
	db, err := sql.Open("sqlite3", database.EncryptedDSN(cfg.Database, key))
	if err != nil {
		log.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	if err = initSchema(db); err != nil {
		log.Fatal(err)
	}
	if err = migrateZaloRichHistory(db); err != nil {
		log.Printf("zalo rich history migration: %v", err)
	}
	if err = os.Chmod(cfg.Database, 0600); err != nil {
		log.Fatal(err)
	}
	if err = os.MkdirAll(filepath.Dir(cfg.Socket), 0700); err != nil {
		log.Fatal(err)
	}
	if err = os.Remove(cfg.Socket); err != nil && !errors.Is(err, os.ErrNotExist) {
		log.Fatal(err)
	}
	ln, err := net.Listen("unix", cfg.Socket)
	if err != nil {
		log.Fatal(err)
	}
	defer os.Remove(cfg.Socket)
	if err = os.Chmod(cfg.Socket, 0600); err != nil {
		log.Fatal(err)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	s := &state{db: db, ctx: ctx, qrState: "idle", importMediaRoot: filepath.Join(dir, "ImportedMedia"), monitorOnly: os.Getenv("MESSENGER_ZALO_MONITOR") == "1"}
	mux := http.NewServeMux()
	s.routes(mux)
	scoped := httpapi.AccountScope(mux, s.activeAccount, publicRequest)
	server := &http.Server{Handler: scoped, ReadHeaderTimeout: 5 * time.Second}
	go func() { _, _ = io.Copy(io.Discard, os.Stdin); stop() }()
	done := make(chan struct{})
	go func() {
		defer close(done)
		<-ctx.Done()
		shutdown, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = server.Shutdown(shutdown)
		s.disconnect()
	}()
	if err = server.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Print(err)
	}
	stop()
	<-done
}
func (s *state) activeAccount() string { s.mu.RLock(); defer s.mu.RUnlock(); return s.account }
func (s *state) disconnect() {
	s.mu.Lock()
	cancel, qrCancel := s.cancel, s.qrCancel
	phone := s.phone
	s.phone = nil
	s.phoneResult = phoneStatus{State: "idle"}
	s.attempt++
	s.cancel = nil
	s.qrCancel = nil
	s.listener = nil
	s.history = nil
	s.preloadWake = nil
	s.cloudWake = nil
	s.syncStatus = ""
	s.mobileTempKey = ""
	s.hydrated.Clear()
	s.typing = nil
	s.client = nil
	s.account = ""
	s.name = ""
	s.avatar = ""
	s.connection = ""
	s.qrImage = ""
	s.qrState = "idle"
	s.authFailure = ""
	s.mu.Unlock()
	if phone != nil {
		phone.cancel()
	}
	if qrCancel != nil {
		qrCancel()
	}
	if cancel != nil {
		cancel()
	}
	s.revision.Add(1)
}

// Login cancellation must be available before an account exists.
func publicRequest(r *http.Request) bool {
	switch r.Method {
	case http.MethodGet:
		return r.URL.Path == "/v1/health" || r.URL.Path == "/v1/login/status"
	case http.MethodPost:
		switch r.URL.Path {
		case "/v1/login/qr", "/v1/login/password", "/v1/login/cancel", "/v1/login/restore", "/v1/logout":
			return true
		}
	}
	return false
}
