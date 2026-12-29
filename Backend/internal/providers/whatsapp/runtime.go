package whatsapp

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
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/store/sqlstore"
	"go.mau.fi/whatsmeow/types/events"
	waLog "go.mau.fi/whatsmeow/util/log"

	"messenger-native/backend/internal/infrastructure/database"
	"messenger-native/backend/internal/infrastructure/httpapi"
	"messenger-native/backend/internal/provider"
)

// Runtime implements provider.Runtime for WhatsApp.
type Runtime struct{}

func (Runtime) ID() provider.ID { return provider.WhatsApp }

func (Runtime) Capabilities() []provider.Capability {
	return []provider.Capability{
		// Shared flags
		provider.ThreadSearch,
		provider.Typing,
		provider.EncryptedHistory,
		provider.Polls,
		provider.Stickers,
		provider.Forwarding,
		// 18 WhatsApp-unique flags (locked contract #8)
		provider.PairPhone,
		provider.HistorySync,
		provider.Communities,
		provider.Newsletters,
		provider.StatusStories,
		provider.BroadcastLists,
		provider.ViewOnce,
		provider.DisappearingMessages,
		provider.StarredMessages,
		provider.KeepInChat,
		provider.GroupSafetyControls,
		provider.LocationMessages,
		provider.ContactCards,
		provider.PlayedReceipts,
		provider.NumberLookup,
		provider.PrivacyControls,
		provider.Labels,
		provider.LIDResolution,
	}
}

func (Runtime) Run(cfg provider.Config) {
	if cfg.Socket == "" || cfg.Database == "" || len(cfg.CookieImport) > 0 {
		log.Fatal("invalid WhatsApp backend configuration")
	}
	dir := filepath.Dir(cfg.Database)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		log.Fatal(err)
	}
	if err := os.Chmod(dir, 0o700); err != nil {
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
	// Shutdown order: disconnect waClient first (in shutdown goroutine), then defer db.Close().
	defer db.Close()
	db.SetMaxOpenConns(1)
	if err = database.ConfigureConnection(db, cfg.Database); err != nil {
		log.Fatal(err)
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	waStore := sqlstore.NewWithDB(db, "sqlite3", waLog.Noop)
	if err = waStore.Upgrade(ctx); err != nil {
		log.Fatal("upgrade whatsmeow schema: ", err)
	}
	if err = initWhatsAppSchema(db); err != nil {
		log.Fatal("init whatsapp schema: ", err)
	}
	if err = database.SecureSidecars(cfg.Database); err != nil {
		log.Fatal(err)
	}

	if err = os.MkdirAll(filepath.Dir(cfg.Socket), 0o700); err != nil {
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
	if err = os.Chmod(cfg.Socket, 0o600); err != nil {
		log.Fatal(err)
	}

	wc, err := newWhatsmeowClient(db, waStore)
	if err != nil {
		log.Fatal("init whatsmeow client: ", err)
	}
	state := newRuntimeState(ctx, db, wc)
	state.restorePersistedSession(ctx)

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
		// Disconnect waClient first; db.Close() runs via defer in Run().
		state.closeClient()
	}()

	if err = server.Serve(listener); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Print(err)
	}
	stop()
	<-shutdownDone
}

type runtimeState struct {
	mu          sync.RWMutex
	authMu      sync.Mutex
	ctx         context.Context
	db          *sql.DB
	client      Client
	accountID   string
	jid         string
	lid         string
	phone       string
	displayName string
	pushName    string
	connected   bool
	authStep    string // idle|awaiting_qr|awaiting_pair_code|syncing|connected
	qrCode      string
	pairCode    string
	expiresAt   int64
	historySync HistorySyncStatus
	lastError   string
	sessionGen  uint64

	// pollVoteDecryptor overrides poll vote decryption (offline tests).
	pollVoteDecryptor func(context.Context, *events.Message) (*waE2E.PollVoteMessage, error)
	inFlightAvatars   map[string]struct{}
	avatarSem         chan struct{}
	revision          atomic.Int64
}

func newRuntimeState(ctx context.Context, db *sql.DB, client Client) *runtimeState {
	if ctx == nil {
		ctx = context.Background()
	}
	s := &runtimeState{
		ctx:             ctx,
		db:              db,
		client:          client,
		authStep:        "idle",
		historySync:     loadSyncState(db),
		inFlightAvatars: make(map[string]struct{}),
		avatarSem:       make(chan struct{}, 4),
	}
	if client != nil {
		client.SetEventHandler(s.handleEvent)
	}
	return s
}

func (s *runtimeState) restorePersistedSession(ctx context.Context) {
	if s.db == nil {
		return
	}
	acct, err := loadConfig(s.db, configKeyAccount)
	if err != nil || acct == "" {
		return
	}
	user, err := loadSessionRecord(s.db, acct)
	if err != nil {
		return
	}
	s.mu.Lock()
	s.accountID = user.AccountID
	s.jid = user.JID
	s.lid = user.LID
	s.phone = user.Phone
	s.displayName = user.DisplayName
	s.pushName = user.PushName
	s.authStep = "connected"
	s.mu.Unlock()

	if c := s.activeClient(); c != nil && c.IsLoggedIn() {
		acct := user.AccountID
		go func() {
			if err := c.Connect(ctx); err == nil {
				s.mu.Lock()
				if s.accountID == acct && c.IsConnected() {
					s.connected = true
					selfJID := s.jid
					s.mu.Unlock()
					s.revision.Add(1)
					s.scheduleSelfAndInboxAvatars(acct, selfJID)
					return
				}
				s.mu.Unlock()
			}
		}()
	}
}

func (s *runtimeState) account() string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.accountID
}

func (s *runtimeState) ourJID() string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.jid != "" {
		return s.jid
	}
	return s.accountID
}

func (s *runtimeState) activeClient() Client {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.client
}

func (s *runtimeState) statusSnapshot() StatusResponse {
	s.mu.RLock()
	defer s.mu.RUnlock()
	authenticated := s.accountID != ""
	step := s.authStep
	if step == "" {
		step = "idle"
	}
	connState := "disconnected"
	if s.connected && authenticated {
		connState = "connected"
	} else if step != "idle" {
		connState = step
	}
	avatarURL := ""
	if authenticated && s.db != nil {
		lookupJID := s.jid
		if lookupJID == "" {
			lookupJID = s.accountID
		}
		if entry, ok := getAvatarCache(s.db, s.accountID, lookupJID); ok && !entry.IsMissing {
			avatarURL = entry.URL
		}
	}
	return StatusResponse{
		Authenticated:   authenticated,
		Connected:       s.connected && authenticated,
		ConnectionState: connState,
		AccountID:       s.accountID,
		JID:             s.jid,
		LID:             s.lid,
		Phone:           s.phone,
		DisplayName:     s.displayName,
		PushName:        s.pushName,
		AvatarURL:       avatarURL,
		AuthStep:        step,
		QRCode:          s.qrCode,
		PairCode:        s.pairCode,
		ExpiresAt:       s.expiresAt,
		HistorySync:     s.historySync,
		Error:           s.lastError,
		Revision:        s.revision.Load(),
	}
}

func (s *runtimeState) applyAuthenticatedUser(user AuthUser) {
	if user.AccountID == "" {
		user.AccountID = user.JID
	}
	s.mu.Lock()
	s.accountID = user.AccountID
	s.jid = user.JID
	s.lid = user.LID
	if user.Phone != "" {
		s.phone = user.Phone
	}
	if user.DisplayName != "" {
		s.displayName = user.DisplayName
	}
	if user.PushName != "" {
		s.pushName = user.PushName
	}
	if s.displayName == "" {
		s.displayName = s.pushName
	}
	s.connected = true
	s.authStep = "connected"
	s.qrCode = ""
	s.pairCode = ""
	s.expiresAt = 0
	s.lastError = ""
	s.sessionGen++
	s.mu.Unlock()
	s.revision.Add(1)
	if s.db != nil {
		_ = saveSessionRecord(s.db, user)
		if user.LID != "" && user.JID != "" {
			_ = upsertLIDMapping(s.db, user.AccountID, user.LID, user.JID)
		}
	}
	s.scheduleSelfAndInboxAvatars(user.AccountID, user.JID)
}

const (
	avatarCacheTTL        = 6 * time.Hour
	avatarMissingCacheTTL = 12 * time.Hour
)

func (s *runtimeState) scheduleSelfAndInboxAvatars(accountID, selfJID string) {
	jids := make([]string, 0, 51)
	if selfJID != "" {
		jids = append(jids, selfJID)
	}
	if missing, err := listThreadsMissingAvatars(s.db, accountID, 50); err == nil {
		jids = append(jids, missing...)
	}
	s.scheduleAvatarHydration(accountID, jids, false)
}

func (s *runtimeState) scheduleAvatarHydration(accountID string, jids []string, force bool) int {
	if accountID == "" || s.db == nil || len(jids) == 0 {
		return 0
	}
	client := s.activeClient()
	if client == nil || !client.IsLoggedIn() {
		return 0
	}
	now := time.Now().Unix()
	toFetch := make([]string, 0, len(jids))
	s.mu.Lock()
	if s.inFlightAvatars == nil {
		s.inFlightAvatars = make(map[string]struct{})
	}
	for _, raw := range jids {
		jid := strings.TrimSpace(raw)
		if jid == "" || jid == "status@broadcast" || strings.HasSuffix(jid, "@broadcast") {
			continue
		}
		key := accountID + "\x00" + jid
		if _, busy := s.inFlightAvatars[key]; busy {
			continue
		}
		if !force {
			if cached, ok := getAvatarCache(s.db, accountID, jid); ok {
				ttl := avatarCacheTTL
				if cached.IsMissing {
					ttl = avatarMissingCacheTTL
				}
				if now-cached.FetchedAt < int64(ttl.Seconds()) {
					continue
				}
			}
		}
		s.inFlightAvatars[key] = struct{}{}
		toFetch = append(toFetch, jid)
	}
	s.mu.Unlock()
	if len(toFetch) == 0 {
		return 0
	}
	go s.hydrateAvatarsBatch(accountID, client, toFetch)
	return len(toFetch)
}

func (s *runtimeState) hydrateAvatarsBatch(accountID string, client Client, jids []string) {
	var wg sync.WaitGroup
	var updated atomic.Bool
	for _, jid := range jids {
		jid := jid
		wg.Add(1)
		go func() {
			defer wg.Done()
			defer func() {
				s.mu.Lock()
				delete(s.inFlightAvatars, accountID+"\x00"+jid)
				s.mu.Unlock()
			}()
			if s.avatarSem != nil {
				select {
				case s.avatarSem <- struct{}{}:
					defer func() { <-s.avatarSem }()
				case <-s.ctx.Done():
					return
				}
			}
			if s.account() != accountID || !client.IsLoggedIn() {
				return
			}
			var existingID string
			if cached, ok := getAvatarCache(s.db, accountID, jid); ok && cached.PictureID != "" {
				existingID = cached.PictureID
			}
			isCommunity := false
			if t, exists, err := getThread(s.db, accountID, jid); err == nil && exists {
				isCommunity = t.IsParentCommunity
			}
			ctx, cancel := context.WithTimeout(s.ctx, 10*time.Second)
			url, picID, notSet, err := client.GetProfilePicture(ctx, jid, true, isCommunity, existingID)
			cancel()
			if err != nil {
				return
			}
			if notSet {
				_ = upsertAvatarCache(s.db, accountID, jid, "", "", true)
				_ = updateThreadAvatarURL(s.db, accountID, jid, "")
				updated.Store(true)
				return
			}
			if url == "" && existingID != "" {
				// Unchanged picture ID — just refresh fetched_at timestamp.
				if cached, ok := getAvatarCache(s.db, accountID, jid); ok {
					_ = upsertAvatarCache(s.db, accountID, jid, cached.URL, cached.PictureID, false)
					if cached.URL != "" {
						_ = updateThreadAvatarURL(s.db, accountID, jid, cached.URL)
						updated.Store(true)
					}
				}
				return
			}
			if url != "" {
				_ = upsertAvatarCache(s.db, accountID, jid, url, picID, false)
				_ = updateThreadAvatarURL(s.db, accountID, jid, url)
				updated.Store(true)
			}
		}()
	}
	wg.Wait()
	if updated.Load() {
		s.revision.Add(1)
	}
}

func (s *runtimeState) clearSession(wipeData bool) {
	s.mu.Lock()
	oldAcct := s.accountID
	oldJID := s.jid
	if oldJID == "" {
		oldJID = oldAcct
	}
	s.accountID = ""
	s.jid = ""
	s.lid = ""
	s.phone = ""
	s.displayName = ""
	s.pushName = ""
	s.connected = false
	s.authStep = "idle"
	s.qrCode = ""
	s.pairCode = ""
	s.expiresAt = 0
	s.historySync = HistorySyncStatus{Phase: "idle"}
	s.lastError = ""
	s.sessionGen++
	s.mu.Unlock()
	s.revision.Add(1)
	if wipeData && s.db != nil {
		_ = wipeAccountData(s.db, oldAcct, oldJID)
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

func (s *runtimeState) handler() http.Handler {
	mux := http.NewServeMux()
	s.routes(mux)
	return httpapi.ErrorEnvelopeHandler(httpapi.AccountScope(mux, s.account, isPublicRoute))
}
