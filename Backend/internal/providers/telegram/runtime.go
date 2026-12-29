package telegram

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
	"strconv"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"messenger-native/backend/internal/infrastructure/database"
	"messenger-native/backend/internal/infrastructure/httpapi"
	"messenger-native/backend/internal/provider"

	"go.mau.fi/mautrix-telegram/pkg/gotd/tgerr"
)

// Runtime implements provider.Runtime for Telegram.
type Runtime struct{}

func (Runtime) ID() provider.ID { return provider.Telegram }

func (Runtime) Capabilities() []provider.Capability {
	return []provider.Capability{
		provider.ThreadSearch,
		provider.Typing,
		provider.Polls,
		provider.Stickers,
		provider.Forwarding,
		provider.ForumTopics,
		provider.Folders,
		provider.ScheduledMessages,
		provider.AutoDelete,
		provider.Channels,
		provider.BotCommands,
		provider.SavedMessages,
	}
}

func (Runtime) Run(cfg provider.Config) {
	if cfg.Socket == "" || cfg.Database == "" || len(cfg.CookieImport) > 0 {
		log.Fatal("invalid Telegram backend configuration")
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
	if err = initTelegramSchema(db); err != nil {
		log.Fatal(err)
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

	state := newRuntimeState(ctx, db, nil)
	state.loadPersistedConfig()
	storage := &dbSessionStorage{
		db:        db,
		accountID: state.account,
	}
	state.storage = storage
	gc := newGotdClient(state.apiID, state.apiHash, storage)
	gc.onPeer = func(p storedPeer) {
		if acct := state.account(); acct != "" {
			_ = upsertPeer(db, acct, p)
		}
	}
	gc.onUpdate = func(msg *Message) {
		if msg != nil && msg.ID > 0 {
			if acct := state.account(); acct != "" {
				_ = upsertMessage(db, acct, *msg)
			}
		}
		state.revision.Add(1)
	}
	gc.onStateChange = func(connected bool, err error) {
		state.mu.Lock()
		state.connected = connected
		if err != nil {
			state.lastError = sanitizeClientError(err)
		}
		state.mu.Unlock()
		state.revision.Add(1)
	}
	state.client = gc
	go state.restorePersistedSession(ctx)

	server := &http.Server{
		Handler:           state.handler(),
		ReadHeaderTimeout: 5 * time.Second,
	}
	go func() { _, _ = io.Copy(io.Discard, os.Stdin); stop() }()

	shutdownDone := make(chan struct{})
	go func() {
		defer close(shutdownDone)
		<-ctx.Done()
		shutdown, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = server.Shutdown(shutdown)
		state.closeClient()
	}()

	if err = server.Serve(listener); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Print(err)
	}
	stop()
	<-shutdownDone
}

type runtimeState struct {
	mu            sync.RWMutex
	authMu        sync.Mutex
	ctx           context.Context
	db            *sql.DB
	storage       *dbSessionStorage
	client        Client
	apiID         int
	apiHash       string
	accountID     string
	username      string
	displayName   string
	phone         string
	avatarURL     string
	isPremium     bool
	connected     bool
	authStep      string // idle|awaiting_code|awaiting_password|awaiting_qr|connected
	pendingPhone  string
	phoneCodeHash string
	qrURL         string
	qrExpiresAt   int64
	lastError     string
	revision      atomic.Int64
	avatarMu      sync.Mutex
	avatarCache   map[string]MediaDownload
	avatarOrder   []string
}

const maxCachedAvatars = 256

func newRuntimeState(ctx context.Context, db *sql.DB, client Client) *runtimeState {
	if ctx == nil {
		ctx = context.Background()
	}
	s := &runtimeState{
		ctx:         ctx,
		db:          db,
		client:      client,
		authStep:    "idle",
		avatarCache: make(map[string]MediaDownload),
	}
	return s
}

func (s *runtimeState) cachedAvatar(key string) (MediaDownload, bool) {
	if key == "" {
		return MediaDownload{}, false
	}
	s.avatarMu.Lock()
	defer s.avatarMu.Unlock()
	if s.avatarCache == nil {
		return MediaDownload{}, false
	}
	dl, ok := s.avatarCache[key]
	return dl, ok
}

func (s *runtimeState) storeAvatar(key string, dl MediaDownload) {
	if key == "" || len(dl.Data) == 0 {
		return
	}
	s.avatarMu.Lock()
	defer s.avatarMu.Unlock()
	if s.avatarCache == nil {
		s.avatarCache = make(map[string]MediaDownload)
	}
	if _, exists := s.avatarCache[key]; !exists {
		s.avatarOrder = append(s.avatarOrder, key)
		for len(s.avatarOrder) > maxCachedAvatars {
			evict := s.avatarOrder[0]
			s.avatarOrder = s.avatarOrder[1:]
			delete(s.avatarCache, evict)
		}
	}
	s.avatarCache[key] = dl
}

func (s *runtimeState) clearAvatarCache() {
	s.avatarMu.Lock()
	defer s.avatarMu.Unlock()
	s.avatarCache = make(map[string]MediaDownload)
	s.avatarOrder = nil
}

func (s *runtimeState) loadPersistedConfig() {
	if s.db == nil {
		return
	}
	if idStr, err := loadConfig(s.db, configKeyAPIID); err == nil && idStr != "" {
		if id, err := strconv.Atoi(idStr); err == nil && id > 0 {
			s.apiID = id
		}
	}
	if hash, err := loadConfig(s.db, configKeyAPIHash); err == nil && hash != "" {
		s.apiHash = hash
	}
}

func (s *runtimeState) restorePersistedSession(ctx context.Context) {
	if s.db == nil || s.client == nil {
		return
	}
	acct, err := loadConfig(s.db, configKeyAccount)
	if err != nil || acct == "" {
		return
	}
	user, data, err := loadSessionRecord(s.db, acct)
	if err != nil || len(data) == 0 {
		return
	}
	s.mu.Lock()
	s.accountID = user.AccountID
	s.username = user.Username
	s.displayName = user.DisplayName
	s.phone = user.Phone
	s.isPremium = user.IsPremium
	s.authStep = "connected"
	s.connected = false
	s.mu.Unlock()
	if gc, ok := s.client.(*gotdClient); ok {
		if peers, err := loadPeers(s.db, acct); err == nil {
			gc.hydratePeers(peers)
		}
	}
	verifyCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	self, err := s.client.GetSelf(verifyCtx)
	if err == nil && self.AccountID != "" {
		s.applyAuthenticatedUser(self)
		return
	}
	if isAuthFatalError(err) {
		s.clearSession()
		return
	}
	s.mu.Lock()
	if s.accountID == acct {
		s.lastError = sanitizeClientError(err)
		s.connected = false
	}
	s.mu.Unlock()
}

func (s *runtimeState) account() string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.accountID
}

func (s *runtimeState) activeClient() Client {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.client
}

func (s *runtimeState) hasCredentials() bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.apiID > 0 && s.apiHash != "" {
		return true
	}
	return s.client != nil && s.client.HasCredentials()
}

func (s *runtimeState) statusSnapshot() StatusResponse {
	s.mu.RLock()
	defer s.mu.RUnlock()
	hasCreds := (s.apiID > 0 && s.apiHash != "") || (s.client != nil && s.client.HasCredentials())
	authenticated := s.accountID != ""
	connState := "disconnected"
	if s.connected && authenticated {
		connState = "connected"
	} else if s.authStep != "idle" && s.authStep != "" {
		connState = s.authStep
	}
	step := s.authStep
	if step == "" {
		step = "idle"
	}
	return StatusResponse{
		Authenticated:     authenticated,
		Connected:         s.connected && authenticated,
		ConnectionState:   connState,
		AccountID:         s.accountID,
		Username:          s.username,
		DisplayName:       s.displayName,
		Phone:             s.phone,
		AvatarURL:         s.avatarURL,
		IsPremium:         s.isPremium,
		HasAPICredentials: hasCreds,
		AuthStep:          step,
		QRURL:             s.qrURL,
		QRExpiresAt:       s.qrExpiresAt,
		Error:             s.lastError,
		Revision:          s.revision.Load(),
	}
}

func (s *runtimeState) applyAuthenticatedUser(user AuthUser) {
	s.mu.Lock()
	s.accountID = user.AccountID
	s.username = user.Username
	s.displayName = user.DisplayName
	if user.Phone != "" {
		s.phone = user.Phone
	} else if s.pendingPhone != "" {
		s.phone = s.pendingPhone
	}
	if user.AvatarURL != "" {
		s.avatarURL = user.AvatarURL
	}
	s.isPremium = user.IsPremium
	s.connected = true
	s.authStep = "connected"
	s.pendingPhone = ""
	s.phoneCodeHash = ""
	s.qrURL = ""
	s.qrExpiresAt = 0
	s.lastError = ""
	s.mu.Unlock()
	s.revision.Add(1)
	if s.db != nil {
		var sessData []byte
		if g, ok := s.client.(*gotdClient); ok && g.storage != nil {
			sessData, _ = g.storage.LoadSession(s.ctx)
		}
		_ = saveSessionRecord(s.db, user, sessData)
	}
}

func (s *runtimeState) clearSession() {
	s.mu.Lock()
	oldAcct := s.accountID
	s.accountID = ""
	s.username = ""
	s.displayName = ""
	s.phone = ""
	s.avatarURL = ""
	s.isPremium = false
	s.connected = false
	s.authStep = "idle"
	s.pendingPhone = ""
	s.phoneCodeHash = ""
	s.qrURL = ""
	s.qrExpiresAt = 0
	s.lastError = ""
	s.mu.Unlock()
	s.clearAvatarCache()
	s.revision.Add(1)
	if s.storage != nil {
		s.storage.Clear()
	}
	if s.db != nil {
		_ = deleteSessionRecord(s.db, oldAcct)
	}
}

func (s *runtimeState) closeClient() {
	s.mu.Lock()
	c := s.client
	s.connected = false
	s.mu.Unlock()
	if c != nil {
		_ = c.Close()
	}
}

func (s *runtimeState) handleClientError(w http.ResponseWriter, err error) {
	if isAuthFatalError(err) && tgerr.Is(err, "SESSION_REVOKED", "AUTH_KEY_UNREGISTERED", "USER_DEACTIVATED", "USER_DEACTIVATED_BAN") {
		s.clearSession()
	}
	writeClientError(w, err)
}

func isAuthFatalError(err error) bool {
	return errors.Is(err, ErrNotAuthenticated) || tgerr.Is(err, "SESSION_REVOKED", "AUTH_KEY_UNREGISTERED", "USER_DEACTIVATED", "USER_DEACTIVATED_BAN")
}

func (s *runtimeState) handler() http.Handler {
	mux := http.NewServeMux()
	s.routes(mux)
	return httpapi.ErrorEnvelopeHandler(httpapi.AccountScope(mux, s.account, isPublicRoute))
}
