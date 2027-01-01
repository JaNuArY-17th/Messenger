package zalo

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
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

func listenZaloSocket(path string) (net.Listener, *os.File, error) {
	lock, err := database.AcquireLock(path)
	if err != nil {
		return nil, nil, fmt.Errorf("Zalo socket already in use: %w", err)
	}
	if conn, dialErr := net.DialTimeout("unix", path, 200*time.Millisecond); dialErr == nil {
		conn.Close()
		lock.Close()
		return nil, nil, errors.New("Zalo socket already in use")
	} else if !errors.Is(dialErr, syscall.ECONNREFUSED) && !errors.Is(dialErr, os.ErrNotExist) {
		lock.Close()
		return nil, nil, dialErr
	}
	if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
		lock.Close()
		return nil, nil, err
	}
	listener, err := net.Listen("unix", path)
	if err != nil {
		lock.Close()
		return nil, nil, err
	}
	if err := os.Chmod(path, 0600); err != nil {
		listener.Close()
		lock.Close()
		return nil, nil, err
	}
	return listener, lock, nil
}

func (Runtime) ID() provider.ID                     { return provider.Zalo }
func (Runtime) Capabilities() []provider.Capability { return nil }

type state struct {
	importMu         sync.Mutex
	backupJobMu      sync.Mutex
	backupJob        *backupImportJob
	dataDir          string
	importMediaRoot  string
	monitorOnly      bool
	connection       string
	authMu           sync.Mutex
	preloadWake      chan struct{}
	cloudWake        chan struct{}
	diagnostics      syncDiagnostics
	attempt          int64
	mu               sync.RWMutex
	db               *sql.DB
	ctx              context.Context
	client           zcago.API
	listener         listener.Listener
	cancel           context.CancelFunc
	qrCancel         context.CancelFunc
	qrImage          string
	qrState          string
	authFailure      string
	account          string
	expectedAccount  string
	excludedAccounts map[string]bool
	friendPhoneMu    sync.Mutex
	friendPhoneAcct  string
	friendPhones     map[string]string
	friendPhoneReady bool
	name             string
	avatar           string
	revision         atomic.Int64
	listenerErrors   atomic.Int64
	history          *historySync
	phone            *phoneSync
	phoneResult      phoneStatus
	syncStatus       string
	mobileTempKey    string
	hydrating        sync.Map
	hydrated         sync.Map
	aliasMu          sync.Mutex
	aliasAccount     string
	aliasCache       map[string]string
	aliasComplete    bool
	aliasAt          time.Time
	typing           map[string]map[string]time.Time
	voipMu           sync.Mutex
	voipAccount      string
	voipQueue        []json.RawMessage
	voipWake         chan struct{}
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
	if err = initSchema(db); err != nil {
		log.Fatal(err)
	}
	if err = migrateZaloRichHistory(db); err != nil {
		log.Printf("zalo rich history migration: %v", err)
	}
	if err = database.SecureSidecars(cfg.Database); err != nil {
		log.Fatal(err)
	}
	if err = os.MkdirAll(filepath.Dir(cfg.Socket), 0700); err != nil {
		log.Fatal(err)
	}
	ln, socketLock, err := listenZaloSocket(cfg.Socket)
	if err != nil {
		log.Fatal(err)
	}
	defer socketLock.Close()
	defer os.Remove(cfg.Socket)
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	s := &state{db: db, ctx: ctx, qrState: "idle", dataDir: dir, importMediaRoot: filepath.Join(dir, "ImportedMedia"), monitorOnly: os.Getenv("MESSENGER_ZALO_MONITOR") == "1", expectedAccount: strings.TrimSpace(os.Getenv("MESSENGER_ZALO_EXPECTED_ACCOUNT"))}
	s.excludedAccounts = make(map[string]bool)
	for _, account := range strings.Split(os.Getenv("MESSENGER_ZALO_EXCLUDED_ACCOUNTS"), ",") {
		if trimmed := strings.TrimSpace(account); trimmed != "" {
			s.excludedAccounts[trimmed] = true
		}
	}
	mux := http.NewServeMux()
	s.routes(mux)
	scoped := httpapi.ErrorEnvelopeHandler(httpapi.AccountScope(mux, s.activeAccount, publicRequest))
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
	account := s.account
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
	s.aliasMu.Lock()
	s.aliasAccount = ""
	s.aliasCache = nil
	s.aliasComplete = false
	s.aliasAt = time.Time{}
	s.aliasMu.Unlock()
	s.friendPhoneMu.Lock()
	s.friendPhoneAcct = ""
	s.friendPhones = nil
	s.friendPhoneReady = false
	s.friendPhoneMu.Unlock()
	s.voipMu.Lock()
	s.voipAccount = ""
	s.voipQueue = nil
	s.voipWake = nil
	s.voipMu.Unlock()
	if account != "" {
		s.clearAccountSyncV2(account)
	}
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

var zaloAccountScopedTables = []string{
	"zalo_assistant_settings",
	"zalo_assistant_threads",
	"zalo_threads",
	"zalo_flags",
	"zalo_contacts",
	"zalo_friend_ids",
	"zalo_friend_sync",
	"zalo_group_avatars",
	"zalo_messages",
	"zalo_message_meta",
	"zalo_message_replies",
	"zalo_message_media",
	"zalo_message_reactions",
	"zalo_read_receipts",
	"zalo_thread_prefs",
	"zalo_categories",
	"zalo_thread_categories",
	"zalo_category_bootstrap",
	"zalo_message_flags",
	"zalo_keyword_rules",
	"zalo_quick_replies",
	"zalo_keyword_settings",
	"zalo_keyword_cooldowns",
	"zalo_keyword_status",
	"zalo_custom_sticker_packs",
	"zalo_local_reminders",
	"zalo_scheduled_messages",
	"zalo_sends",
	"zalo_recent_stickers",
	"zalo_rich_source",
	"zalo_messages_fts",
}

func (s *state) wipeLocalAccountData(ctx context.Context, account string) error {
	if account == "" {
		return nil
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for _, table := range zaloAccountScopedTables {
		var exists int
		if err := tx.QueryRowContext(ctx, "SELECT count(*) FROM sqlite_master WHERE (type='table' OR type='view') AND name=?", table).Scan(&exists); err != nil {
			return err
		}
		if exists == 0 {
			continue
		}
		if _, err := tx.ExecContext(ctx, "DELETE FROM "+table+" WHERE account=?", account); err != nil {
			return err
		}
	}
	return tx.Commit()
}

// Login cancellation must be available before an account exists.
func publicRequest(r *http.Request) bool {
	switch r.Method {
	case http.MethodGet:
		return r.URL.Path == "/v1/health" || r.URL.Path == "/v1/login/status"
	case http.MethodPost:
		switch r.URL.Path {
		case "/v1/login/qr", "/v1/login/password", "/v1/login/cancel", "/v1/login/restore":
			return true
		}
	}
	return false
}
