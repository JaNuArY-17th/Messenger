package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"mime"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/rs/zerolog"
	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/cookies"
	"go.mau.fi/mautrix-meta/pkg/messagix/httpclient"
	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/mautrix-meta/pkg/messagix/types"
	"go.mau.fi/util/exhttp"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/proto/waMediaTransport"
	"go.mau.fi/whatsmeow/store/sqlstore"
	waTypes "go.mau.fi/whatsmeow/types"
	"google.golang.org/protobuf/proto"
	"maunium.net/go/mautrix/bridgev2"
)

type healthResponse struct {
	Status           string `json:"status"`
	ConnectionStatus string `json:"connectionStatus"`
	Version          int    `json:"protocolVersion"`
}

type backendState struct {
	mu                         sync.RWMutex
	loginMu                    sync.Mutex
	client                     *messagix.Client
	pendingLogin               *messagix.Client
	pendingLoginStarted        bool
	pendingLoginStep           *bridgev2.LoginStep
	pendingLoginCancel         context.CancelCauseFunc
	status                     string
	userID                     int64
	name                       string
	avatarURL                  string
	db                         *sql.DB
	historyMu                  sync.Mutex
	historyPreviewMu           sync.Mutex
	historyRunMu               sync.Mutex
	hydrationMu                sync.Mutex
	hydratingContacts          bool
	hydratedContacts           map[int64]time.Time
	hydratedGroups             map[int64]time.Time
	bulkContactsSyncedUserID   int64
	joinedGroupsSyncedUserID   int64
	threadListBackfillMu       sync.Mutex
	threadBackfillCancel       context.CancelFunc
	threadBackfillRunning      bool
	threadBackfillRegularPages int
	threadBackfillE2EEPages    int
	diagMu                     sync.Mutex
	recentErrors               []string
	mediaRefreshMu             sync.Mutex
	mediaRefreshLocks          map[string]*sync.Mutex
	backfill                   *backfillCoordinator
	waStore                    *sqlstore.Container
	waClient                   *whatsmeow.Client
	waClientUserID             int64
	events                     *eventNotifier
}

type syncEventResponse struct {
	Cursor           int64       `json:"cursor"`
	ResetRequired    bool        `json:"resetRequired"`
	ConnectionStatus string      `json:"connectionStatus"`
	Events           []syncEvent `json:"events"`
}

type syncEvent struct {
	Sequence int64  `json:"sequence"`
	ThreadID string `json:"threadID"`
}

func main() {
	if len(os.Args) >= 2 && os.Args[1] == "cookie-import" {
		if len(os.Args) != 3 {
			fmt.Fprintln(os.Stderr, "cookie-import expects --from-browser or --login")
			os.Exit(2)
		}
		if err := runCookieImport(context.Background(), os.Args[2], os.Stdout, os.Stderr); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}
	socketPath := flag.String("socket", "", "Unix socket path for the local API")
	databasePath := flag.String("database", "", "SQLite database path")
	flag.Parse()
	if *socketPath == "" || *databasePath == "" {
		log.Fatal("-socket and -database are required")
	}
	if err := os.MkdirAll(filepath.Dir(*databasePath), 0o700); err != nil {
		log.Fatalf("create database directory: %v", err)
	}
	if err := os.Chmod(filepath.Dir(*databasePath), 0o700); err != nil {
		log.Fatalf("secure database directory: %v", err)
	}
	lockFile, err := acquireDatabaseLock(*databasePath)
	if err != nil {
		log.Fatalf("another local backend already owns this database or its lock is unavailable: %v", err)
	}
	defer lockFile.Close()
	databaseKey := make([]byte, databaseKeySize)
	if _, err := io.ReadFull(os.Stdin, databaseKey); err != nil {
		log.Fatalf("read local database key from parent process: %v", err)
	}
	if err := prepareEncryptedDatabase(*databasePath, databaseKey); err != nil {
		log.Fatalf("prepare encrypted local database: %v", err)
	}
	stagingRoot := filepath.Join(filepath.Dir(*databasePath), "Staging")
	if err := os.MkdirAll(stagingRoot, 0o700); err != nil {
		log.Fatalf("create staging directory: %v", err)
	}
	if err := os.Chmod(stagingRoot, 0o700); err != nil {
		log.Fatalf("secure staging directory: %v", err)
	}
	dsn := encryptedDatabaseDSN(*databasePath, databaseKey)
	db, err := sql.Open("sqlite3", dsn)
	if err != nil {
		log.Fatalf("open database: %v", err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	if err := db.Ping(); err != nil {
		log.Fatalf("unlock encrypted local database: %v", err)
	}
	if err := checkDatabaseSchemaVersion(db); err != nil {
		log.Fatalf("check local database schema compatibility: %v", err)
	}
	if _, err := db.Exec(`PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; CREATE TABLE IF NOT EXISTS backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); CREATE TABLE IF NOT EXISTS threads (id TEXT PRIMARY KEY, title TEXT NOT NULL, snippet TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, unread INTEGER NOT NULL DEFAULT 0, folder TEXT NOT NULL DEFAULT 'inbox', last_read_at INTEGER NOT NULL DEFAULT 0, is_group INTEGER NOT NULL DEFAULT 0, is_e2ee INTEGER NOT NULL DEFAULT 0); CREATE INDEX IF NOT EXISTS threads_folder_updated_id ON threads(folder, updated_at DESC, id DESC); CREATE INDEX IF NOT EXISTS threads_unread_folder_updated_id ON threads(unread, folder, updated_at DESC, id DESC); CREATE TABLE IF NOT EXISTS thread_mutes (thread_id TEXT PRIMARY KEY REFERENCES threads(id) ON DELETE CASCADE, muted INTEGER NOT NULL); CREATE TABLE IF NOT EXISTS contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT ''); CREATE TABLE IF NOT EXISTS thread_participants (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '', PRIMARY KEY(thread_id, contact_id)); CREATE INDEX IF NOT EXISTS thread_participants_thread ON thread_participants(thread_id); CREATE TABLE IF NOT EXISTS messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0); CREATE INDEX IF NOT EXISTS messages_thread_timestamp ON messages(thread_id, timestamp DESC); CREATE TABLE IF NOT EXISTS thread_message_ranges (thread_id TEXT PRIMARY KEY, has_more_before INTEGER NOT NULL, updated_at INTEGER NOT NULL); CREATE TABLE IF NOT EXISTS message_attachments (attachment_id TEXT PRIMARY KEY, message_id TEXT NOT NULL, filename TEXT NOT NULL DEFAULT '', mime_type TEXT NOT NULL DEFAULT '', playable_url TEXT NOT NULL DEFAULT '', preview_url TEXT NOT NULL DEFAULT '', preview_width INTEGER NOT NULL DEFAULT 0, preview_height INTEGER NOT NULL DEFAULT 0); CREATE INDEX IF NOT EXISTS attachments_message ON message_attachments(message_id); CREATE TABLE IF NOT EXISTS reactions (message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE, actor_id TEXT NOT NULL, emoji TEXT NOT NULL, count INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(message_id, actor_id)); CREATE INDEX IF NOT EXISTS reactions_message ON reactions(message_id); CREATE TABLE IF NOT EXISTS outbox (request_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, body TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'queued', created_at INTEGER NOT NULL, payload_hash TEXT NOT NULL DEFAULT ''); CREATE INDEX IF NOT EXISTS outbox_state_created ON outbox(state, created_at); CREATE TABLE IF NOT EXISTS sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL); CREATE INDEX IF NOT EXISTS sync_events_thread_sequence ON sync_events(thread_id, sequence);`); err != nil {
		log.Fatalf("initialize database: %v", err)
	}
	if err := migrateDatabaseSchema(context.Background(), db); err != nil {
		log.Fatalf("migrate local database schema: %v", err)
	}
	if err := ensureTableColumn(db, "outbox", "message_id", `ALTER TABLE outbox ADD COLUMN message_id TEXT NOT NULL DEFAULT ''`); err != nil {
		log.Fatalf("initialize send confirmations: %v", err)
	}
	if _, err := db.Exec(conversationThemeSchema); err != nil {
		log.Fatalf("initialize conversation themes: %v", err)
	}
	if err := repairAvatarURLs(context.Background(), db); err != nil {
		log.Fatalf("repair avatar URLs: %v", err)
	}
	if err := recoverInterruptedOutbox(context.Background(), db); err != nil {
		log.Fatalf("recover interrupted outgoing messages: %v", err)
	}
	waStore := sqlstore.NewWithDB(db, "sqlite3", nil)
	if err := waStore.Upgrade(context.Background()); err != nil {
		log.Fatalf("upgrade E2EE device storage: %v", err)
	}
	if err := os.Chmod(*databasePath, 0o600); err != nil {
		log.Fatalf("secure database: %v", err)
	}
	for _, sidecar := range []string{"-wal", "-shm"} {
		if err := os.Chmod(*databasePath+sidecar, 0o600); err != nil && !errors.Is(err, os.ErrNotExist) {
			log.Fatalf("secure database sidecar %s: %v", sidecar, err)
		}
	}

	if err := os.MkdirAll(filepath.Dir(*socketPath), 0o700); err != nil {
		log.Fatalf("create socket directory: %v", err)
	}
	if err := os.Remove(*socketPath); err != nil && !errors.Is(err, os.ErrNotExist) {
		log.Fatalf("remove stale socket: %v", err)
	}
	listener, err := net.Listen("unix", *socketPath)
	if err != nil {
		log.Fatalf("listen on local API socket: %v", err)
	}
	defer os.Remove(*socketPath)
	if err := os.Chmod(*socketPath, 0o600); err != nil {
		log.Fatalf("secure local API socket: %v", err)
	}

	mux := http.NewServeMux()
	state := &backendState{db: db, waStore: waStore, events: newEventNotifier(), backfill: newBackfillCoordinator()}
	registerThreadPageRoute(mux, db)
	registerThreadBackfillRoutes(mux, state)
	registerDiagnosticsRoute(mux, state)
	registerTypingRoute(mux, db)
	mux.HandleFunc("GET /v1/health", func(w http.ResponseWriter, _ *http.Request) {
		state.mu.RLock()
		status := state.status
		state.mu.RUnlock()
		if status == "" {
			status = "disconnected"
		}
		writeJSON(w, healthResponse{Status: "ready", ConnectionStatus: status, Version: 1})
	})
	mux.HandleFunc("GET /v1/session/credentials", func(w http.ResponseWriter, r *http.Request) {
		state.mu.RLock()
		defer state.mu.RUnlock()
		client, userID := state.client, state.userID
		if client == nil || userID <= 0 {
			http.Error(w, "Messenger is not signed in", http.StatusUnauthorized)
			return
		}
		if expectedAccountID := accountIDFromContext(r.Context()); expectedAccountID != "" && expectedAccountID != strconv.FormatInt(userID, 10) {
			http.Error(w, "request account does not match the active Messenger session", http.StatusConflict)
			return
		}
		var nativeSession *types.NativeSession
		if client.MessengerLite != nil {
			nativeSession = client.MessengerLite.GetNativeSession()
		}
		writeJSON(w, map[string]any{"userID": userID, "platform": client.Platform.String(), "cookies": client.GetCookies().GetAll(), "nativeSession": nativeSession})
	})
	mux.HandleFunc("POST /v1/logout", func(w http.ResponseWriter, _ *http.Request) {
		cancelInFlightNativeLogin(state)
		state.loginMu.Lock()
		state.mu.Lock()
		client, pending, e2eeClient := state.client, state.pendingLogin, state.waClient
		state.client, state.pendingLogin = nil, nil
		state.waClient = nil
		state.waClientUserID = 0
		state.pendingLoginStarted = false
		state.pendingLoginStep = nil
		state.pendingLoginCancel = nil
		state.status, state.userID, state.name, state.avatarURL = "disconnected", 0, "", ""
		state.mu.Unlock()
		cancelThreadBackfill(state)
		resetHydrationCooldowns(state)
		state.loginMu.Unlock()
		if client != nil {
			client.Disconnect()
		}
		if e2eeClient != nil {
			e2eeClient.Disconnect()
		}
		if pending != nil && pending != client {
			pending.Disconnect()
		}
		if state.db != nil {
			_ = clearHistoryAndBackfillState(context.Background(), state.db)
		}
		writeJSON(w, map[string]string{"state": "signed_out"})
	})
	mux.HandleFunc("POST /v1/sync", func(w http.ResponseWriter, r *http.Request) {
		state.mu.RLock()
		client, status, userID := state.client, state.status, state.userID
		state.mu.RUnlock()
		if client == nil || status != "connected" || userID <= 0 {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 90*time.Second)
		defer cancel()
		_, batch, err := client.LoadMessagesPage(ctx)
		if err != nil {
			http.Error(w, "Messenger sync failed", http.StatusBadGateway)
			return
		}
		if err := persistTable(ctx, db, batch, state.events); err != nil {
			http.Error(w, "sync succeeded but local state could not be updated", http.StatusInternalServerError)
			return
		}
		resetHydrationCooldowns(state)
		resetThreadBackfillState(ctx, db, userID)
		go startThreadBackfill(state, client, userID)
		go hydrateMissingContactsAsync(state)
		go runEncryptedHistoryPreviewBackfill(state, client, userID)
		go runEncryptedHistoryBackfill(state, client, userID)
		writeJSON(w, map[string]string{"state": "synced"})
	})
	registerEventRoute(mux, state)
	registerProfileRoute(mux, state)
	registerOutboxRoutes(mux, state)
	registerStickerRoutes(mux, state)
	registerDraftRoutes(mux, state)
	registerHistoryRoutes(mux, state)
	registerNativeLoginCancelRoute(mux, state)
	mux.HandleFunc("POST /v1/login/native/steps", func(w http.ResponseWriter, r *http.Request) {
		var input struct {
			UserInput map[string]string `json:"userInput"`
			Reset     bool              `json:"reset"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 64*1024)
		if err := json.NewDecoder(r.Body).Decode(&input); err != nil {
			http.Error(w, "invalid login request", http.StatusBadRequest)
			return
		}
		if input.Reset {
			cancelInFlightNativeLogin(state)
		}
		state.loginMu.Lock()
		defer state.loginMu.Unlock()
		if input.Reset {
			state.mu.Lock()
			previousPending := state.pendingLogin
			state.pendingLogin = nil
			state.pendingLoginStarted = false
			state.pendingLoginStep = nil
			state.mu.Unlock()
			if previousPending != nil {
				previousPending.Disconnect()
			}
		}
		state.mu.RLock()
		loginClient, loginStarted, lastStep := state.pendingLogin, state.pendingLoginStarted, state.pendingLoginStep
		state.mu.RUnlock()
		if loginClient == nil {
			loginClient = messagix.NewClient(&cookies.Cookies{Platform: types.MessengerLiteAndroid}, zerolog.New(os.Stderr).With().Timestamp().Logger(), &messagix.Config{ClientSettings: exhttp.SensibleClientSettings})
			state.mu.Lock()
			state.pendingLogin = loginClient
			state.pendingLoginStarted = false
			state.pendingLoginStep = nil
			state.mu.Unlock()
			loginStarted = false
			lastStep = nil
		}
		waitCtx, cancelWait := context.WithCancelCause(r.Context())
		ctx, cancelTimeout := context.WithTimeout(waitCtx, 70*time.Second)
		state.mu.Lock()
		state.pendingLoginCancel = cancelWait
		state.mu.Unlock()
		defer func() {
			state.mu.Lock()
			state.pendingLoginCancel = nil
			state.mu.Unlock()
			cancelTimeout()
			cancelWait(nil)
		}()
		var step *bridgev2.LoginStep
		var newCookies *cookies.Cookies
		var err error
		if !loginStarted {
			step, newCookies, err = loginClient.MessengerLite.DoLoginSteps(ctx, nil)
			state.mu.Lock()
			state.pendingLoginStarted = true
			state.mu.Unlock()
			if err == nil && step != nil && hasCredentialFields(step) && input.UserInput["username"] != "" && input.UserInput["password"] != "" {
				step, newCookies, err = loginClient.MessengerLite.DoLoginSteps(ctx, input.UserInput)
			}
		} else {
			step, newCookies, err = loginClient.MessengerLite.DoLoginSteps(ctx, input.UserInput)
		}
		if err != nil {
			if errors.Is(context.Cause(ctx), bridgev2.ErrLoginStepCancelled) || errors.Is(err, bridgev2.ErrLoginStepCancelled) {
				writeJSON(w, map[string]string{"state": "cancelled"})
				return
			}
			if errors.Is(err, context.DeadlineExceeded) && lastStep != nil && lastStep.Type == bridgev2.LoginStepTypeDisplayAndWait {
				writeJSON(w, map[string]any{"state": "waiting", "step": lastStep})
				return
			}
			writeNativeLoginFailure(w, err, http.StatusUnauthorized, "Native Messenger sign-in failed.")
			return
		}
		if step != nil {
			state.mu.Lock()
			state.pendingLoginStep = step
			state.mu.Unlock()
			writeJSON(w, map[string]any{"state": "input_required", "step": step})
			return
		}
		if newCookies == nil {
			http.Error(w, "native login returned no session", http.StatusUnauthorized)
			return
		}
		loginClient.GetCookies().UpdateValues(newCookies.GetAll())
		account, initialTable, err := loginClient.LoadMessagesPage(ctx)
		if err != nil {
			writeNativeLoginFailure(w, err, http.StatusBadGateway, "Messenger inbox could not be loaded after sign-in.")
			return
		}
		if err := prepareAccount(ctx, db, strconv.FormatInt(account.GetFBID(), 10)); err != nil {
			http.Error(w, "failed to prepare account storage", http.StatusInternalServerError)
			return
		}
		if err := persistTable(ctx, db, initialTable, state.events); err != nil {
			http.Error(w, "failed to store initial inbox", http.StatusInternalServerError)
			return
		}
		state.mu.Lock()
		previousClient := state.client
		previousE2EEClient := state.waClient
		state.waClient = nil
		state.waClientUserID = 0
		state.client = loginClient
		state.pendingLogin = nil
		state.pendingLoginStarted = false
		state.pendingLoginStep = nil
		state.status = "connecting"
		state.userID = account.GetFBID()
		state.name = account.GetName()
		state.avatarURL = account.GetAvatarURL()
		state.mu.Unlock()
		persistSelfContact(ctx, db, account)
		if previousClient != nil {
			previousClient.Disconnect()
		}
		if previousE2EEClient != nil {
			previousE2EEClient.Disconnect()
		}
		loginClient.SetEventHandler(func(eventCtx context.Context, event any) {
			handleClientEvent(eventCtx, state, loginClient, account.GetFBID(), event)
		})
		if err := loginClient.Connect(context.Background()); err != nil {
			loginClient.Disconnect()
			state.mu.Lock()
			state.client = nil
			state.status = "error"
			state.mu.Unlock()
			http.Error(w, "Messenger connection failed", http.StatusBadGateway)
			return
		}
		nativeSession := loginClient.MessengerLite.GetNativeSession()
		platform := resolveNativeLoginPlatform(newCookies, nativeSession)
		writeJSON(w, map[string]any{
			"state":              "connected",
			"userID":             account.GetFBID(),
			"name":               account.GetName(),
			"username":           account.GetUsername(),
			"avatarURL":          account.GetAvatarURL(),
			"platform":           platform,
			"cookies":            newCookies.GetAll(),
			"nativeSession":      nativeSession,
			"initialTableLoaded": initialTable != nil,
		})
	})
	mux.HandleFunc("POST /v1/login/cookies", func(w http.ResponseWriter, r *http.Request) {
		var input struct {
			Platform      string               `json:"platform"`
			Cookies       map[string]string    `json:"cookies"`
			NativeSession *types.NativeSession `json:"nativeSession"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 64*1024)
		if err := json.NewDecoder(r.Body).Decode(&input); err != nil {
			http.Error(w, "invalid login request", http.StatusBadRequest)
			return
		}
		platform := types.PlatformFromString(input.Platform)
		if !platform.IsMessenger() || len(input.Cookies) == 0 {
			http.Error(w, "supported Messenger platform and cookies are required", http.StatusBadRequest)
			return
		}
		if platform.IsMessengerLite() && input.NativeSession == nil {
			http.Error(w, "native Messenger Lite session is required", http.StatusBadRequest)
			return
		}
		cookieJar := &cookies.Cookies{Platform: platform}
		cookieValues := make(map[cookies.MetaCookieName]string, len(input.Cookies))
		for name, value := range input.Cookies {
			if value != "" {
				cookieValues[cookies.MetaCookieName(name)] = value
			}
		}
		cookieJar.UpdateValues(cookieValues)
		if missing := cookieJar.GetMissingCookieNames(); len(missing) > 0 {
			http.Error(w, "missing required session cookies", http.StatusBadRequest)
			return
		}
		client := messagix.NewClient(cookieJar, zerolog.New(os.Stderr).With().Timestamp().Logger(), &messagix.Config{ClientSettings: exhttp.SensibleClientSettings})
		if platform.IsMessengerLite() && client.MessengerLite != nil {
			client.MessengerLite.SetNativeSession(input.NativeSession)
		}
		state.loginMu.Lock()
		defer state.loginMu.Unlock()
		ctx, cancel := context.WithTimeout(r.Context(), 90*time.Second)
		defer cancel()
		account, initialTable, err := client.LoadMessagesPage(ctx)
		if err != nil {
			client.Disconnect()
			http.Error(w, "Messenger login or inbox load failed", http.StatusUnauthorized)
			return
		}
		if err := prepareAccount(ctx, db, strconv.FormatInt(account.GetFBID(), 10)); err != nil {
			client.Disconnect()
			http.Error(w, "failed to prepare account storage", http.StatusInternalServerError)
			return
		}
		if err := persistTable(ctx, db, initialTable, state.events); err != nil {
			client.Disconnect()
			http.Error(w, "failed to store initial inbox", http.StatusInternalServerError)
			return
		}
		state.mu.Lock()
		previousClient := state.client
		previousE2EEClient := state.waClient
		state.waClient = nil
		state.waClientUserID = 0
		state.client = client
		state.status = "connecting"
		state.userID = account.GetFBID()
		state.name = account.GetName()
		state.avatarURL = account.GetAvatarURL()
		state.mu.Unlock()
		persistSelfContact(ctx, db, account)
		if previousClient != nil {
			previousClient.Disconnect()
		}
		if previousE2EEClient != nil {
			previousE2EEClient.Disconnect()
		}
		client.SetEventHandler(func(eventCtx context.Context, event any) {
			handleClientEvent(eventCtx, state, client, account.GetFBID(), event)
		})
		if err := client.Connect(context.Background()); err != nil {
			client.Disconnect()
			state.mu.Lock()
			state.client = nil
			state.status = "error"
			state.mu.Unlock()
			http.Error(w, "Messenger connection failed", http.StatusBadGateway)
			return
		}
		writeJSON(w, map[string]any{"status": "connected", "userID": account.GetFBID(), "name": account.GetName(), "username": account.GetUsername(), "avatarURL": account.GetAvatarURL(), "initialTableLoaded": initialTable != nil})
	})
	registerThreadSearchRoute(mux, db)
	mux.HandleFunc("GET /v1/search/users", func(w http.ResponseWriter, r *http.Request) {
		query := strings.TrimSpace(r.URL.Query().Get("q"))
		if len(query) > 256 {
			http.Error(w, "search query is too long", http.StatusBadRequest)
			return
		}
		if len([]rune(query)) < 2 {
			writeJSON(w, []any{})
			return
		}
		state.mu.RLock()
		client, status := state.client, state.status
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		response, err := client.ExecuteTasks(ctx, &socket.SearchUserTask{Query: query, SupportedTypes: []table.SearchType{table.SearchTypeContact, table.SearchTypeGroup, table.SearchTypePage, table.SearchTypeNonContact, table.SearchTypeIGContactFollowing, table.SearchTypeIGContactNonFollowing, table.SearchTypeIGNonContactFollowing, table.SearchTypeIGNonContactNonFollowing, table.SearchTypeCommunityMessagingThread}, SurfaceType: 5})
		if err != nil {
			http.Error(w, "Messenger user search failed", http.StatusBadGateway)
			return
		}
		results := make([]map[string]any, 0, len(response.LSInsertSearchResult))
		seen := make(map[int64]bool)
		for _, result := range response.LSInsertSearchResult {
			userID := result.GetFBID()
			canMessage := result.CanViewerMessage || (result.OtherUserId != 0 && result.BlockedByViewerStatus == 0)
			if userID == 0 || !result.ThreadType.IsOneToOne() || !canMessage || seen[userID] {
				continue
			}
			seen[userID] = true
			results = append(results, map[string]any{"userID": strconv.FormatInt(userID, 10), "title": result.DisplayName, "avatarURL": result.ProfilePicUrl})
		}
		writeJSON(w, results)
	})
	mux.HandleFunc("POST /v1/chats", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			UserID string `json:"userID"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil || command.UserID == "" {
			http.Error(w, "userID is required", http.StatusBadRequest)
			return
		}
		userID, err := strconv.ParseInt(command.UserID, 10, 64)
		if err != nil || userID <= 0 {
			http.Error(w, "invalid user ID", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status := state.client, state.status
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		response, err := client.ExecuteTasks(ctx, &socket.CreateThreadTask{ThreadFBID: userID, SyncGroup: 1})
		if err != nil {
			http.Error(w, "Messenger could not open this conversation", http.StatusBadGateway)
			return
		}
		if err := persistTable(ctx, db, response, state.events); err != nil {
			http.Error(w, "conversation opened but local state could not be updated", http.StatusInternalServerError)
			return
		}
		threadID := userID
		if len(response.LSUpdateOrInsertThread) > 0 {
			threadID = response.LSUpdateOrInsertThread[len(response.LSUpdateOrInsertThread)-1].ThreadKey
		} else if len(response.LSDeleteThenInsertThread) > 0 {
			threadID = response.LSDeleteThenInsertThread[len(response.LSDeleteThenInsertThread)-1].ThreadKey
		}
		writeJSON(w, map[string]string{"threadID": strconv.FormatInt(threadID, 10)})
	})
	mux.HandleFunc("GET /v1/threads/{threadID}/messages", func(w http.ResponseWriter, r *http.Request) {
		limit := 50
		if value := r.URL.Query().Get("limit"); value != "" {
			parsed, err := strconv.Atoi(value)
			if err != nil || parsed < 1 || parsed > 100 {
				http.Error(w, "limit must be between 1 and 100", http.StatusBadRequest)
				return
			}
			limit = parsed
		}
		before := int64(^uint64(0) >> 1)
		beforeID := r.URL.Query().Get("beforeID")
		if value := r.URL.Query().Get("before"); value != "" {
			parsed, err := strconv.ParseInt(value, 10, 64)
			if err != nil {
				http.Error(w, "before must be a timestamp in milliseconds", http.StatusBadRequest)
				return
			}
			before = parsed
		}
		if beforeID != "" && r.URL.Query().Get("before") == "" {
			http.Error(w, "before timestamp is required with beforeID", http.StatusBadRequest)
			return
		}
		rows, err := queryMessagePage(r.Context(), db, r.PathValue("threadID"), before, beforeID, limit+1)
		if err != nil {
			http.Error(w, "database unavailable", http.StatusInternalServerError)
			return
		}
		type messageRow struct {
			id, threadID, senderID, senderName, senderAvatarURL, body string
			timestamp, sendStatus                                     int64
			outgoing                                                  bool
			replyToID, replyToSenderName, replyToSnippet              string
		}
		baseMessages := make([]messageRow, 0, limit)
		hasMoreCached := false
		for rows.Next() {
			var message messageRow
			if err := rows.Scan(&message.id, &message.threadID, &message.senderID, &message.senderName, &message.senderAvatarURL, &message.body, &message.timestamp, &message.outgoing, &message.sendStatus, &message.replyToID, &message.replyToSenderName, &message.replyToSnippet); err != nil {
				rows.Close()
				http.Error(w, "database read failed", http.StatusInternalServerError)
				return
			}
			baseMessages = append(baseMessages, message)
			if len(baseMessages) > limit {
				hasMoreCached = true
				baseMessages = baseMessages[:limit]
				break
			}
		}
		if err := rows.Err(); err != nil {
			rows.Close()
			http.Error(w, "database read failed", http.StatusInternalServerError)
			return
		}
		if err := rows.Close(); err != nil {
			http.Error(w, "database read failed", http.StatusInternalServerError)
			return
		}
		messageIDs := make([]string, len(baseMessages))
		for i, message := range baseMessages {
			messageIDs[i] = message.id
		}
		metadata, err := loadMessageMetadata(r.Context(), db, messageIDs)
		if err != nil {
			http.Error(w, "message metadata read failed", http.StatusInternalServerError)
			return
		}
		messageRefs := make([]pageMessageRef, len(baseMessages))
		for i, message := range baseMessages {
			messageRefs[i] = pageMessageRef{id: message.id, timestamp: message.timestamp}
		}
		readReceiptsByMessage := loadReadReceiptsForPage(r.Context(), db, r.PathValue("threadID"), messageRefs)
		messages := make([]map[string]any, 0, len(baseMessages))
		for _, message := range baseMessages {
			item := metadata[message.id]
			entry := map[string]any{
				"id":          message.id,
				"threadID":    message.threadID,
				"senderID":    message.senderID,
				"senderName":  message.senderName,
				"body":        message.body,
				"timestamp":   message.timestamp,
				"outgoing":    message.outgoing,
				"reactions":   item.Reactions,
				"attachments": item.Attachments,
			}
			if message.senderAvatarURL != "" {
				entry["senderAvatarURL"] = message.senderAvatarURL
			}
			if len(item.ReactionDetails) > 0 {
				entry["reactionDetails"] = item.ReactionDetails
			}
			if message.replyToID != "" || message.replyToSnippet != "" {
				reply := map[string]any{
					"senderName": message.replyToSenderName,
					"snippet":    message.replyToSnippet,
				}
				if message.replyToID != "" {
					reply["targetID"] = message.replyToID
				}
				entry["replyTo"] = reply
			}
			if message.outgoing && message.sendStatus > 0 {
				switch message.sendStatus {
				case 1:
					entry["deliveryStatus"] = "sending"
				case 2:
					entry["deliveryStatus"] = "sent"
				default:
					entry["deliveryStatus"] = "delivered"
				}
			}
			if receipts := readReceiptsByMessage[message.id]; len(receipts) > 0 {
				entry["readReceipts"] = receipts
			}
			messages = append(messages, entry)
		}
		state.mu.RLock()
		connectionStatus := state.status
		state.mu.RUnlock()
		if connectionStatus == "" {
			connectionStatus = "disconnected"
		}
		availability, err := readMessageHistoryAvailability(r.Context(), db, r.PathValue("threadID"))
		if err != nil {
			http.Error(w, "message history status unavailable", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]any{
			"theme":            readThemeResponse(r.Context(), db, r.PathValue("threadID")),
			"messages":         messages,
			"hasMoreCached":    hasMoreCached,
			"historyState":     availability.State,
			"hasMoreBefore":    availability.HasMoreBefore,
			"connectionStatus": connectionStatus,
		})
	})
	mux.HandleFunc("GET /v1/media/{attachmentID}", func(w http.ResponseWriter, r *http.Request) {
		attID := r.PathValue("attachmentID")
		var messageID, playableURL, previewURL, mimeType, directPath, mediaType, objectID, serverMediaType string
		var mediaKey, fileSHA256, fileEncSHA256, localData []byte
		var isEncrypted int
		var urlExpiresAt int64
		if err := db.QueryRowContext(r.Context(), `SELECT message_id, playable_url, preview_url, mime_type, direct_path, media_type, media_key, file_sha256, file_enc_sha256, is_encrypted, local_data, object_id, server_media_type, url_expires_at FROM message_attachments WHERE attachment_id=?`, attID).Scan(&messageID, &playableURL, &previewURL, &mimeType, &directPath, &mediaType, &mediaKey, &fileSHA256, &fileEncSHA256, &isEncrypted, &localData, &objectID, &serverMediaType, &urlExpiresAt); err != nil {
			http.Error(w, "media is unavailable", http.StatusNotFound)
			return
		}
		if len(localData) > 0 {
			writeMedia(w, localData, mimeType)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 60*time.Second)
		defer cancel()

		// Receiver-fetch stickers resolve dynamically via GraphQL before CDN download (mautrix-meta from-whatsapp.go).
		if strings.HasPrefix(playableURL, "receiver-fetch://") {
			receiverFetchID := strings.TrimPrefix(playableURL, "receiver-fetch://")
			state.mu.RLock()
			client, status := state.client, state.status
			state.mu.RUnlock()
			if client == nil || status != "connected" {
				http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
				return
			}
			rfMedia, err := client.FetchReceiverFetchMedia(ctx, receiverFetchID)
			if err != nil || rfMedia == nil || rfMedia.URL == "" {
				http.Error(w, "Messenger sticker download failed", http.StatusBadGateway)
				return
			}
			effectiveMIME := firstNonEmpty(rfMedia.MimeType, mimeType)
			_, _ = db.ExecContext(ctx, `UPDATE message_attachments SET playable_url=?, mime_type=CASE WHEN ?!='' THEN ? ELSE mime_type END WHERE attachment_id=?`, rfMedia.URL, effectiveMIME, effectiveMIME, attID)
			payload, remoteMIME, err := fetchMetaMedia(ctx, state, rfMedia.URL, effectiveMIME)
			if err != nil {
				http.Error(w, "Messenger media download failed", http.StatusBadGateway)
				return
			}
			writeMedia(w, payload, firstNonEmpty(effectiveMIME, remoteMIME))
			return
		}

		if isEncrypted != 0 && len(mediaKey) > 0 {
			waType := waMediaTypeFromString(mediaType)
			effectiveDirectPath := directPath
			if effectiveDirectPath == "" && strings.HasPrefix(playableURL, "/") {
				effectiveDirectPath = playableURL
			} else if effectiveDirectPath == "" && playableURL != "" {
				if parsed, err := url.Parse(playableURL); err == nil {
					effectiveDirectPath = parsed.RequestURI()
				}
			}

			state.mu.RLock()
			waClient := state.waClient
			fbClient, status, userID := state.client, state.status, state.userID
			state.mu.RUnlock()
			if (waClient == nil || !waClient.IsConnected()) && fbClient != nil && status == "connected" && userID > 0 {
				state.historyMu.Lock()
				_, _ = getOrRegisterE2EEDevice(ctx, state, fbClient, userID)
				state.historyMu.Unlock()
				state.mu.RLock()
				waClient = state.waClient
				state.mu.RUnlock()
			}

			if waClient != nil && effectiveDirectPath != "" {
				integral := &waMediaTransport.WAMediaTransport_Integral{
					DirectPath:    &effectiveDirectPath,
					MediaKey:      mediaKey,
					FileSHA256:    fileSHA256,
					FileEncSHA256: fileEncSHA256,
				}
				payload, err := waClient.DownloadFB(ctx, integral, waType)
				if err != nil && (errors.Is(err, whatsmeow.ErrMediaDownloadFailedWith403) || errors.Is(err, whatsmeow.ErrMediaDownloadFailedWith404) || errors.Is(err, whatsmeow.ErrMediaDownloadFailedWith410)) && objectID != "" {
					if resignedPath, refreshErr := refreshE2EEAttachmentDirectPath(ctx, state, attID, messageID, objectID, firstNonEmpty(serverMediaType, mediaType, "file"), effectiveDirectPath); refreshErr == nil && resignedPath != "" {
						integral.DirectPath = &resignedPath
						payload, err = waClient.DownloadFB(ctx, integral, waType)
					}
				}
				if err == nil && len(payload) > 0 {
					writeMedia(w, payload, mimeType)
					return
				}
			}
			for _, candidate := range []string{playableURL, previewURL} {
				if !strings.HasPrefix(candidate, "https://") {
					continue
				}
				encryptedPayload, remoteMIME, err := fetchMetaMedia(ctx, state, candidate, mimeType)
				if err == nil && len(encryptedPayload) > 0 {
					if decrypted, decErr := decryptWhatsAppMedia(encryptedPayload, mediaKey, fileSHA256, fileEncSHA256, waType); decErr == nil && len(decrypted) > 0 {
						writeMedia(w, decrypted, firstNonEmpty(mimeType, remoteMIME))
						return
					}
				}
			}
			http.Error(w, "encrypted Messenger media could not be decrypted", http.StatusBadGateway)
			return
		}

		// Lightspeed media: proactively refresh if near expiry, otherwise download and refresh once on 401/403/404/410.
		if isAttachmentURLExpired(urlExpiresAt, time.Now()) {
			if freshPlayable, freshPreview, refreshErr := refreshLightspeedAttachmentURL(ctx, state, attID, playableURL, previewURL); refreshErr == nil {
				playableURL = firstNonEmpty(freshPlayable, playableURL)
				previewURL = firstNonEmpty(freshPreview, previewURL)
			}
		}

		downloadFirstCandidate := func(pURL, prevURL string) ([]byte, string, error) {
			var lastErr error
			seen := make(map[string]struct{}, 2)
			for _, candidate := range []string{pURL, prevURL} {
				if candidate == "" {
					continue
				}
				if _, dup := seen[candidate]; dup {
					continue
				}
				seen[candidate] = struct{}{}
				payload, remoteMIME, dlErr := fetchMetaMedia(ctx, state, candidate, mimeType)
				if dlErr == nil && len(payload) > 0 {
					return payload, remoteMIME, nil
				}
				lastErr = dlErr
			}
			if lastErr == nil {
				return nil, "", errors.New("media URL is unavailable")
			}
			return nil, "", lastErr
		}

		if playableURL == "" && previewURL == "" {
			http.Error(w, "media URL is unavailable", http.StatusNotFound)
			return
		}
		payload, remoteMIME, err := downloadFirstCandidate(playableURL, previewURL)
		if err != nil && isMediaExpiredHTTPStatus(err) {
			if freshPlayable, freshPreview, refreshErr := refreshLightspeedAttachmentURL(ctx, state, attID, playableURL, previewURL); refreshErr == nil {
				payload, remoteMIME, err = downloadFirstCandidate(freshPlayable, freshPreview)
			}
		}
		if err != nil {
			http.Error(w, "Messenger media download failed", http.StatusBadGateway)
			return
		}
		writeMedia(w, payload, firstNonEmpty(mimeType, remoteMIME))
	})
	mux.HandleFunc("GET /v1/media/proxy", func(w http.ResponseWriter, r *http.Request) {
		mediaURL := r.URL.Query().Get("url")
		if _, err := validateMetaMediaURL(mediaURL); err != nil {
			http.Error(w, "media URL is not allowed", http.StatusForbidden)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 60*time.Second)
		defer cancel()
		payload, mimeType, err := fetchMetaMedia(ctx, state, mediaURL, "")
		if err != nil {
			http.Error(w, "Messenger media download failed", http.StatusBadGateway)
			return
		}
		writeMedia(w, payload, mimeType)
	})
	mux.HandleFunc("POST /v1/threads/{threadID}/history", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			BeforeMessageID string `json:"beforeMessageID"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil {
			http.Error(w, "invalid history request", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status, userID := state.client, state.status, state.userID
		state.mu.RUnlock()
		if client == nil || status != "connected" || userID <= 0 {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		threadIDStr := r.PathValue("threadID")
		threadID, err := strconv.ParseInt(threadIDStr, 10, 64)
		if err != nil || threadID <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		var timestamp int64
		if command.BeforeMessageID != "" {
			if err := db.QueryRowContext(r.Context(), `SELECT timestamp FROM messages WHERE id=? AND thread_id=?`, command.BeforeMessageID, threadIDStr).Scan(&timestamp); err != nil {
				http.Error(w, "history anchor is unavailable", http.StatusNotFound)
				return
			}
		}
		var isE2EE, isGroup bool
		_ = db.QueryRowContext(r.Context(), `SELECT is_e2ee, is_group FROM threads WHERE id=?`, threadIDStr).Scan(&isE2EE, &isGroup)
		var openThreadIDStr string
		if hasCutovers, tblErr := tableExistsInDB(r.Context(), db, "thread_cutovers"); tblErr == nil && hasCutovers {
			_ = db.QueryRowContext(r.Context(), `SELECT open_thread_id FROM thread_cutovers WHERE e2ee_thread_id=?`, threadIDStr).Scan(&openThreadIDStr)
		}
		openThreadKey, _ := strconv.ParseInt(openThreadIDStr, 10, 64)

		ctx, cancel := context.WithTimeout(r.Context(), 35*time.Second)
		defer cancel()

		messageCount := 0
		if isE2EE {
			state.historyMu.Lock()
			device, devErr := readHistoryDevice(ctx, db, userID)
			state.historyMu.Unlock()
			if devErr != nil {
				http.Error(w, "encrypted history state unavailable", http.StatusInternalServerError)
				return
			}
			if device == nil || device.ID == "" {
				if openThreadKey > 0 {
					var exhausted bool
					messageCount, exhausted, err = executeLightspeedHistoryFetch(ctx, state, client, openThreadKey, timestamp, command.BeforeMessageID, threadID)
					if err != nil {
						http.Error(w, "Messenger history fetch failed", http.StatusBadGateway)
						return
					}
					if exhausted {
						_, _ = db.ExecContext(ctx, `INSERT INTO thread_message_ranges (thread_id, has_more_before, updated_at) VALUES (?, 0, ?) ON CONFLICT(thread_id) DO UPDATE SET has_more_before=0, updated_at=excluded.updated_at`, threadIDStr, time.Now().UnixMilli())
					}
				} else {
					writeJSON(w, map[string]any{"state": "restore_required", "historyState": "restore_required", "hasMoreBefore": false, "messagesFetched": 0})
					return
				}
			} else {
				var cursor encryptedBackfillCursor
				var rawCursor string
				_ = db.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key=?`, encryptedBackfillStateKey(userID, threadIDStr)).Scan(&rawCursor)
				if rawCursor != "" {
					_ = json.Unmarshal([]byte(rawCursor), &cursor)
				}
				hasMoreEncrypted := !cursor.Complete
				if hasMoreEncrypted || (command.BeforeMessageID == "" && messageCount == 0) {
					var fetchErr error
					messageCount, hasMoreEncrypted, fetchErr = fetchEncryptedThreadPage(ctx, state, client, userID, threadIDStr, isGroup, timestamp)
					if fetchErr != nil {
						http.Error(w, "Encrypted Messenger history fetch failed", http.StatusBadGateway)
						return
					}
				}
				if !hasMoreEncrypted && messageCount == 0 && openThreadKey > 0 {
					var exhausted bool
					messageCount, exhausted, err = executeLightspeedHistoryFetch(ctx, state, client, openThreadKey, timestamp, command.BeforeMessageID, threadID)
					if err != nil {
						http.Error(w, "Messenger history fetch failed", http.StatusBadGateway)
						return
					}
					if exhausted {
						_, _ = db.ExecContext(ctx, `INSERT INTO thread_message_ranges (thread_id, has_more_before, updated_at) VALUES (?, 0, ?) ON CONFLICT(thread_id) DO UPDATE SET has_more_before=0, updated_at=excluded.updated_at`, threadIDStr, time.Now().UnixMilli())
					}
				}
			}
		} else {
			var exhausted bool
			messageCount, exhausted, err = executeLightspeedHistoryFetch(ctx, state, client, threadID, timestamp, command.BeforeMessageID, 0)
			if err != nil {
				http.Error(w, "Messenger history fetch failed", http.StatusBadGateway)
				return
			}
			if exhausted {
				if _, err := db.ExecContext(r.Context(), `INSERT INTO thread_message_ranges (thread_id, has_more_before, updated_at) VALUES (?, 0, ?) ON CONFLICT(thread_id) DO UPDATE SET has_more_before=0, updated_at=excluded.updated_at`, threadIDStr, time.Now().UnixMilli()); err != nil {
					http.Error(w, "history was empty but its boundary could not be saved", http.StatusInternalServerError)
					return
				}
			}
		}
		availability, err := readMessageHistoryAvailability(r.Context(), db, threadIDStr)
		if err != nil {
			http.Error(w, "history loaded but status could not be read", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]any{"state": "loaded", "historyState": availability.State, "hasMoreBefore": availability.HasMoreBefore, "messagesFetched": messageCount})
	})
	mux.HandleFunc("POST /v1/threads/{threadID}/read", func(w http.ResponseWriter, r *http.Request) {
		state.mu.RLock()
		client, status := state.client, state.status
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		threadID, err := strconv.ParseInt(r.PathValue("threadID"), 10, 64)
		if err != nil || threadID <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		var watermark int64
		if err := db.QueryRowContext(r.Context(), `SELECT COALESCE(MAX(timestamp), 0) FROM messages WHERE thread_id=?`, r.PathValue("threadID")).Scan(&watermark); err != nil {
			http.Error(w, "database unavailable", http.StatusInternalServerError)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		response, err := client.ExecuteTasks(ctx, &socket.ThreadMarkReadTask{ThreadId: threadID, LastReadWatermarkTs: watermark, SyncGroup: 1})
		if err != nil {
			http.Error(w, "Messenger read receipt failed", http.StatusBadGateway)
			return
		}
		if err := persistTable(ctx, db, response, state.events); err != nil {
			http.Error(w, "read receipt sent but local state update failed", http.StatusInternalServerError)
			return
		}
		if err := persistLocalReadState(ctx, db, state.events, r.PathValue("threadID"), watermark); err != nil {
			http.Error(w, "read receipt was sent but local read state could not be saved", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]string{"state": "read"})
	})
	mux.HandleFunc("POST /v1/threads/{threadID}/mute", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			Muted bool `json:"muted"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil {
			http.Error(w, "invalid mute request", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status := state.client, state.status
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		threadID, err := strconv.ParseInt(r.PathValue("threadID"), 10, 64)
		if err != nil || threadID <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		muteUntil := int64(0)
		if command.Muted {
			muteUntil = time.Now().AddDate(100, 0, 0).UnixMilli()
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		response, err := client.ExecuteTasks(ctx, &socket.MuteThreadTask{ThreadKey: threadID, MailboxType: 0, MuteExpireTimeMS: muteUntil, SyncGroup: 1})
		if err != nil {
			http.Error(w, "Messenger mute update failed", http.StatusBadGateway)
			return
		}
		if err := persistTable(ctx, db, response, state.events); err != nil {
			http.Error(w, "mute update sent but local state could not be updated", http.StatusInternalServerError)
			return
		}
		if err := persistLocalMuteState(ctx, db, state.events, r.PathValue("threadID"), command.Muted); err != nil {
			http.Error(w, "mute update was sent but local mute state could not be saved", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]bool{"muted": command.Muted})
	})
	mux.HandleFunc("POST /v1/messages", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			ClientRequestID  string `json:"clientRequestID"`
			ThreadID         string `json:"threadID"`
			Body             string `json:"body"`
			ReplyToMessageID string `json:"replyToMessageID,omitempty"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 64*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil || command.ClientRequestID == "" || command.ThreadID == "" || command.Body == "" {
			http.Error(w, "clientRequestID, threadID, and body are required", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client := state.client
		connectionState := state.status
		waClient, self, owner := state.waClient, state.userID, state.waClientUserID
		state.mu.RUnlock()
		var encrypted, group bool
		if err := db.QueryRowContext(r.Context(), `SELECT is_e2ee OR EXISTS (SELECT 1 FROM hybrid_thread_mappings hm WHERE hm.wa_thread_jid=threads.id),is_group FROM threads WHERE id=?`, command.ThreadID).Scan(&encrypted, &group); err != nil || self <= 0 {
			http.Error(w, "thread unavailable", http.StatusBadRequest)
			return
		}
		payloadHash, err := fingerprintOutboxPayload(outboxPayloadFingerprint{
			Kind:             "text",
			ThreadID:         command.ThreadID,
			Body:             command.Body,
			ReplyToMessageID: command.ReplyToMessageID,
		})
		if err != nil {
			http.Error(w, "could not fingerprint send request", http.StatusInternalServerError)
			return
		}
		created, currentState, err := insertOutboxRequest(r.Context(), db, command.ClientRequestID, command.ThreadID, command.Body, payloadHash)
		if errors.Is(err, errIdempotencyConflict) {
			http.Error(w, err.Error(), http.StatusConflict)
			return
		}
		if err != nil {
			http.Error(w, "outbox unavailable", http.StatusInternalServerError)
			return
		}
		if !created {
			var id string
			_ = db.QueryRowContext(r.Context(), `SELECT message_id FROM outbox WHERE request_id=?`, command.ClientRequestID).Scan(&id)
			w.WriteHeader(http.StatusOK)
			writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": currentState, "messageID": id})
			return
		}
		threadID, err := strconv.ParseInt(command.ThreadID, 10, 64)
		if err != nil || threadID <= 0 {
			_, _ = db.ExecContext(r.Context(), `UPDATE outbox SET state='failed' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "threadID must be a Messenger thread ID", http.StatusBadRequest)
			return
		}
		if _, err := db.ExecContext(r.Context(), `UPDATE outbox SET state='sending' WHERE request_id=?`, command.ClientRequestID); err != nil {
			http.Error(w, "failed to prepare send request", http.StatusInternalServerError)
			return
		}
		otid := methods.GenerateEpochID()
		sendCtx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		send := textSend{request: command.ClientRequestID, thread: threadID, self: self, body: command.Body, replyID: command.ReplyToMessageID, otid: otid}
		ack := sendAck{state: "failed"}
		defer func() {
			ctx, done := context.WithTimeout(context.Background(), 5*time.Second)
			defer done()
			state.mu.RLock()
			sameAccount := state.userID == self
			state.mu.RUnlock()
			if !sameAccount {
				http.Error(w, "account changed", http.StatusConflict)
				return
			}
			if err := send.save(ctx, db, ack); err != nil {
				_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
				ack = sendAck{state: "uncertain"}
			}
			if ack.state == "sent" && state.events != nil {
				state.events.notify()
			}
			writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": ack.state, "messageID": ack.id, "offlineThreadingID": strconv.FormatInt(otid, 10)})
		}()
		if send.replyID != "" {
			if err := db.QueryRowContext(sendCtx, `SELECT sender_id,body FROM messages WHERE id=? AND thread_id=?`, send.replyID, command.ThreadID).Scan(&send.replySender, &send.replyBody); err != nil || send.replySender <= 0 {
				return
			}
		}
		if encrypted {
			if owner == self {
				ack = send.sendEncrypted(sendCtx, waClient, group)
			}
			return
		}
		task := &socket.SendMessageTask{
			ThreadId:         threadID,
			Otid:             otid,
			Source:           table.MESSENGER_INBOX_IN_THREAD,
			SendType:         table.TEXT,
			SyncGroup:        1,
			Text:             command.Body,
			InitiatingSource: table.FACEBOOK_INBOX,
		}
		if send.replyID != "" {
			task.ReplyMetaData = &socket.ReplyMetaData{ReplyMessageId: send.replyID, ReplySourceType: 1, ReplySender: send.replySender}
		}
		if client == nil || connectionState != "connected" {
			return
		}
		if err := client.WaitUntilCanSendMessages(sendCtx, 15*time.Second); err != nil {
			return
		}
		ack.state = "uncertain"
		response, err := client.ExecuteTasks(sendCtx, task)
		if err != nil {
			return
		}
		ack = lightspeedAck(response, otid)
		if response != nil {
			if err := persistTable(sendCtx, db, response, state.events); err != nil {
				log.Print("text send: sync table persistence failed")
			}
		}
	})
	mux.HandleFunc("POST /v1/messages/media", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			ClientRequestID string `json:"clientRequestID"`
			ThreadID        string `json:"threadID"`
			StagingPath     string `json:"stagingPath"`
			Filename        string `json:"filename"`
			MimeType        string `json:"mimeType"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 32*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil || command.ClientRequestID == "" || command.ThreadID == "" || command.StagingPath == "" || command.Filename == "" || command.MimeType == "" {
			http.Error(w, "clientRequestID, threadID, staged file, filename, and mimeType are required", http.StatusBadRequest)
			return
		}
		if filepath.Base(command.Filename) != command.Filename || strings.ContainsRune(command.Filename, 0) || strings.ContainsAny(command.Filename, "\r\n\"") {
			http.Error(w, "invalid filename", http.StatusBadRequest)
			return
		}
		mediaType, _, err := mime.ParseMediaType(command.MimeType)
		if err != nil {
			http.Error(w, "invalid mimeType", http.StatusBadRequest)
			return
		}
		command.MimeType = mediaType
		state.mu.RLock()
		client, status := state.client, state.status
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		threadID, err := strconv.ParseInt(command.ThreadID, 10, 64)
		if err != nil || threadID <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		stagingCanonical, err := filepath.EvalSymlinks(stagingRoot)
		if err != nil {
			http.Error(w, "file staging is unavailable", http.StatusInternalServerError)
			return
		}
		fileCanonical, err := filepath.EvalSymlinks(command.StagingPath)
		if err != nil {
			http.Error(w, "staged file is unavailable", http.StatusNotFound)
			return
		}
		relativePath, err := filepath.Rel(stagingCanonical, fileCanonical)
		if err != nil || relativePath == ".." || strings.HasPrefix(relativePath, ".."+string(filepath.Separator)) {
			http.Error(w, "staged file is outside the app directory", http.StatusForbidden)
			return
		}
		file, err := os.Open(fileCanonical)
		if err != nil {
			http.Error(w, "staged file is unavailable", http.StatusNotFound)
			return
		}
		defer file.Close()
		info, err := file.Stat()
		if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > 50*1024*1024 {
			http.Error(w, "attachment must be a regular file smaller than 50 MB", http.StatusBadRequest)
			return
		}
		payload, err := io.ReadAll(io.LimitReader(file, 50*1024*1024+1))
		if err != nil || len(payload) == 0 || len(payload) > 50*1024*1024 {
			http.Error(w, "could not read attachment", http.StatusBadRequest)
			return
		}
		payloadHash, err := fingerprintAttachmentPayload(command.ThreadID, command.Filename, command.MimeType, payload)
		if err != nil {
			http.Error(w, "could not fingerprint attachment request", http.StatusInternalServerError)
			return
		}
		created, currentState, err := insertOutboxRequest(r.Context(), db, command.ClientRequestID, command.ThreadID, command.Filename, payloadHash)
		if errors.Is(err, errIdempotencyConflict) {
			http.Error(w, err.Error(), http.StatusConflict)
			return
		}
		if err != nil {
			http.Error(w, "outbox unavailable", http.StatusInternalServerError)
			return
		}
		if !created {
			writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": currentState})
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 5*time.Minute)
		defer cancel()
		var isE2EE, isGroup bool
		_ = db.QueryRowContext(ctx, `SELECT is_e2ee, is_group FROM threads WHERE id=?`, command.ThreadID).Scan(&isE2EE, &isGroup)
		attKind := inferAttachmentKind(command.MimeType, "file")
		imgW, imgH := detectImageDimensions(payload)

		state.mu.RLock()
		waClient, selfUserID := state.waClient, state.userID
		state.mu.RUnlock()
		if isE2EE && waClient != nil {
			_, _ = db.ExecContext(ctx, `UPDATE outbox SET state='sending' WHERE request_id=?`, command.ClientRequestID)
			sentMsgID, attID, sendErr := sendE2EEMediaMessage(ctx, db, state.events, waClient, selfUserID, command.ThreadID, isGroup, command.Filename, command.MimeType, attKind, payload, imgW, imgH)
			if sendErr != nil {
				_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
				http.Error(w, "encrypted attachment send failed: "+sendErr.Error(), http.StatusBadGateway)
				return
			}
			if _, err := db.ExecContext(ctx, `UPDATE outbox SET state='sent' WHERE request_id=?`, command.ClientRequestID); err != nil {
				http.Error(w, "attachment sent but local send status could not be saved", http.StatusInternalServerError)
				return
			}
			writeJSON(w, map[string]string{
				"clientRequestID": command.ClientRequestID,
				"state":           "sent",
				"messageID":       sentMsgID,
				"attachmentID":    attID,
			})
			return
		}

		upload, err := client.GetHTTP().SendMercuryUploadRequest(ctx, threadID, &httpclient.MercuryUploadMedia{Filename: command.Filename, MimeType: command.MimeType, MediaData: payload})
		if err != nil || upload == nil || upload.Payload.RealMetadata == nil || upload.Payload.RealMetadata.GetFbId() == 0 {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='failed' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "Messenger attachment upload failed", http.StatusBadGateway)
			return
		}
		otid := methods.GenerateEpochID()
		_, _ = db.ExecContext(ctx, `UPDATE outbox SET state='sending' WHERE request_id=?`, command.ClientRequestID)
		response, err := client.ExecuteTasks(ctx, &socket.SendMessageTask{ThreadId: threadID, Otid: otid, Source: table.MESSENGER_INBOX_IN_THREAD, SendType: table.MEDIA, AttachmentFBIds: []int64{upload.Payload.RealMetadata.GetFbId()}, SyncGroup: 1, InitiatingSource: table.FACEBOOK_INBOX})
		if err != nil {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "attachment send result is uncertain; check the conversation before retrying", http.StatusBadGateway)
			return
		}
		if err := persistTable(ctx, db, response, state.events); err != nil {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "attachment sent but local state could not be updated", http.StatusInternalServerError)
			return
		}
		fbIDStr := strconv.FormatInt(upload.Payload.RealMetadata.GetFbId(), 10)
		sentMsgID := ensureSentLightspeedMediaPersisted(ctx, db, state.events, response, command.ThreadID, selfUserID, otid, fbIDStr, command.Filename, command.MimeType, attKind, payload, imgW, imgH)
		if _, err := db.ExecContext(ctx, `UPDATE outbox SET state='sent' WHERE request_id=?`, command.ClientRequestID); err != nil {
			http.Error(w, "attachment sent but local send status could not be saved", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]string{
			"clientRequestID":    command.ClientRequestID,
			"state":              "sent",
			"offlineThreadingID": strconv.FormatInt(otid, 10),
			"messageID":          sentMsgID,
			"attachmentID":       fbIDStr,
		})
	})
	mux.HandleFunc("POST /v1/reactions", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			ThreadID  string `json:"threadID"`
			MessageID string `json:"messageID"`
			Emoji     string `json:"emoji"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil || command.ThreadID == "" || command.MessageID == "" {
			http.Error(w, "threadID and messageID are required", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status, actorID := state.client, state.status, state.userID
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		var storedThreadID string
		var timestamp int64
		if err := db.QueryRowContext(r.Context(), `SELECT thread_id, timestamp FROM messages WHERE id=?`, command.MessageID).Scan(&storedThreadID, &timestamp); err != nil || storedThreadID != command.ThreadID {
			http.Error(w, "reaction target is unavailable in this conversation", http.StatusNotFound)
			return
		}
		threadKey, err := strconv.ParseInt(command.ThreadID, 10, 64)
		if err != nil {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		response, err := client.ExecuteTasks(ctx, &socket.SendReactionTask{
			ThreadKey:       threadKey,
			TimestampMs:     timestamp,
			MessageID:       command.MessageID,
			ActorID:         actorID,
			Reaction:        command.Emoji,
			SyncGroup:       1,
			SendAttribution: table.MESSENGER_INBOX_IN_THREAD,
		})
		if err != nil {
			http.Error(w, "Messenger reaction failed", http.StatusBadGateway)
			return
		}
		if err := persistTable(ctx, db, response, state.events); err != nil {
			http.Error(w, "reaction sent but local state update failed", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]string{"state": "sent"})
	})
	mux.HandleFunc("POST /v1/threads/{threadID}/quick-reaction", func(w http.ResponseWriter, r *http.Request) {
		state.mu.RLock()
		client, status, actorID := state.client, state.status, state.userID
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		threadID := r.PathValue("threadID")
		threadKey, err := strconv.ParseInt(threadID, 10, 64)
		if err != nil || threadKey <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		var messageID string
		var timestamp int64
		if err := db.QueryRowContext(r.Context(), `SELECT id, timestamp FROM messages WHERE thread_id=? ORDER BY timestamp DESC, id DESC LIMIT 1`, threadID).Scan(&messageID, &timestamp); err != nil {
			http.Error(w, "conversation has no recent message", http.StatusNotFound)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		response, err := client.ExecuteTasks(ctx, &socket.SendReactionTask{ThreadKey: threadKey, TimestampMs: timestamp, MessageID: messageID, ActorID: actorID, Reaction: "👍", SyncGroup: 1, SendAttribution: table.MESSENGER_INBOX_IN_THREAD})
		if err != nil {
			http.Error(w, "Messenger quick reaction failed", http.StatusBadGateway)
			return
		}
		if err := persistTable(ctx, db, response, state.events); err != nil {
			http.Error(w, "reaction sent but local state could not be updated", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]string{"state": "sent"})
	})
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

	log.Printf("local API listening on %s", *socketPath)
	if err := server.Serve(listener); err != nil && !errors.Is(err, http.ErrServerClosed) {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func refreshThreadThemes(ctx context.Context, state *backendState, client *messagix.Client, updates []*table.LSUpdateThreadTheme) {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	seen := make(map[int64]bool)
	var tasks []socket.Task
	for _, update := range updates {
		if update == nil || update.ThreadKey == 0 || seen[update.ThreadKey] {
			continue
		}
		seen[update.ThreadKey] = true
		tasks = append(tasks, &socket.FetchAdditionalThreadData{ThreadKey: update.ThreadKey})
	}
	if len(tasks) == 0 {
		return
	}
	batch, err := client.ExecuteTasks(ctx, tasks...)
	if err != nil {
		log.Printf("refresh thread theme metadata: %v", err)
		return
	}
	if err := persistTableWithRemap(ctx, state.db, batch, state.backfill.snapshotRemap(), state.events); err != nil {
		log.Printf("persist thread theme metadata: %v", err)
	}
}

func handleClientEvent(ctx context.Context, state *backendState, sourceClient *messagix.Client, sourceUserID int64, event any) {
	ctx = context.WithValue(ctx, accountIDContextKey{}, strconv.FormatInt(sourceUserID, 10))
	switch event.(type) {
	case *messagix.ConnectedEvent, *messagix.ReconnectedEvent:
		if setMessengerConnectionStatusForClient(state, sourceClient, sourceUserID, "connected") {
			go startEncryptedHistoryAndRealtime(state, sourceClient, sourceUserID)
			go hydrateMissingContactsAsync(state)
		}
	case *messagix.TransientDisconnectEvent:
		setMessengerConnectionStatusForClient(state, sourceClient, sourceUserID, "reconnecting")
	case *messagix.PermanentErrorEvent:
		setMessengerConnectionStatusForClient(state, sourceClient, sourceUserID, "error")
	case *table.LSTable:
		tbl := event.(*table.LSTable)
		remap := state.backfill.snapshotRemap()
		if err := persistTableWithRemap(ctx, state.db, tbl, remap, state.events); err != nil {
			log.Printf("failed to persist Messenger sync table: %v", err)
		} else {
			if len(tbl.LSUpdateThreadTheme) > 0 {
				// The update payload has two unnamed fields upstream. Request thread
				// metadata rather than guessing which field contains the theme ID.
				go refreshThreadThemes(context.WithoutCancel(ctx), state, sourceClient, tbl.LSUpdateThreadTheme)
			}
			if state.backfill != nil {
				state.backfill.notifyTable(tbl, func(id int64) int64 {
					if mapped, ok := remap[id]; ok {
						return mapped
					}
					return id
				})
			}
			go hydrateMissingContactsAsync(state)
		}
	}
}

func setMessengerConnectionStatusForClient(state *backendState, sourceClient *messagix.Client, sourceUserID int64, status string) bool {
	state.mu.Lock()
	if state.client != sourceClient || state.userID != sourceUserID {
		state.mu.Unlock()
		return false
	}
	changed := state.status != status
	state.status = status
	state.mu.Unlock()
	if changed && state.events != nil {
		state.events.notify()
	}
	return true
}

func setMessengerConnectionStatus(state *backendState, status string) (*messagix.Client, int64) {
	state.mu.Lock()
	changed := state.status != status
	state.status = status
	client, userID := state.client, state.userID
	state.mu.Unlock()
	if changed && state.events != nil {
		state.events.notify()
	}
	return client, userID
}

func writeJSON(w http.ResponseWriter, value any) {
	payload, err := json.Marshal(value)
	if err != nil {
		http.Error(w, "failed to encode response", http.StatusInternalServerError)
		return
	}
	payload = append(payload, '\n')
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Content-Length", strconv.Itoa(len(payload)))
	_, _ = w.Write(payload)
}

func queryMessagePage(ctx context.Context, db *sql.DB, threadID string, before int64, beforeID string, limit int) (*sql.Rows, error) {
	baseQuery := `SELECT m.id, m.thread_id, m.sender_id,
		COALESCE(NULLIF(tp.nickname, ''), NULLIF(c.name, ''), m.sender_id),
		COALESCE(c.avatar_url, ''),
		m.body, m.timestamp, m.outgoing, m.send_status,
		m.reply_to_id,
		COALESCE(NULLIF(rtp.nickname, ''), NULLIF(rc.name, ''), m.reply_to_sender_id),
		m.reply_to_snippet
		FROM messages m
		LEFT JOIN contacts c ON c.id = m.sender_id
		LEFT JOIN thread_participants tp ON tp.thread_id = m.thread_id AND tp.contact_id = m.sender_id
		LEFT JOIN contacts rc ON rc.id = m.reply_to_sender_id
		LEFT JOIN thread_participants rtp ON rtp.thread_id = m.thread_id AND rtp.contact_id = m.reply_to_sender_id`
	if beforeID != "" {
		return db.QueryContext(ctx, baseQuery+` WHERE m.thread_id = ? AND (m.timestamp < ? OR (m.timestamp = ? AND m.id < ?)) ORDER BY m.timestamp DESC, m.id DESC LIMIT ?`, threadID, before, before, beforeID, limit)
	}
	return db.QueryContext(ctx, baseQuery+` WHERE m.thread_id = ? AND m.timestamp < ? ORDER BY m.timestamp DESC, m.id DESC LIMIT ?`, threadID, before, limit)
}

func waMediaTypeFromString(mediaType string) whatsmeow.MediaType {
	switch strings.ToLower(strings.TrimSpace(mediaType)) {
	case "video":
		return whatsmeow.MediaVideo
	case "audio":
		return whatsmeow.MediaAudio
	case "document", "file":
		return whatsmeow.MediaDocument
	default:
		return whatsmeow.MediaImage
	}
}

func sendE2EEMediaMessage(ctx context.Context, db *sql.DB, notifier *eventNotifier, waClient *whatsmeow.Client, selfUserID int64, threadID string, isGroup bool, filename, mimeType, attKind string, payload []byte, imgW, imgH int64) (string, string, error) {
	waMediaType := waMediaTypeFromString(attKind)
	uploaded, err := waClient.Upload(ctx, payload, waMediaType)
	if err != nil {
		return "", "", err
	}
	transport := &waMediaTransport.WAMediaTransport{
		Integral: &waMediaTransport.WAMediaTransport_Integral{
			FileSHA256:    uploaded.FileSHA256,
			MediaKey:      uploaded.MediaKey,
			FileEncSHA256: uploaded.FileEncSHA256,
			DirectPath:    &uploaded.DirectPath,
		},
		Ancillary: &waMediaTransport.WAMediaTransport_Ancillary{
			FileLength: &uploaded.FileLength,
			Mimetype:   &mimeType,
			ObjectID:   &uploaded.ObjectID,
		},
	}
	content := &waConsumerApplication.ConsumerApplication_Content{}
	switch attKind {
	case "image":
		imgMsg := &waConsumerApplication.ConsumerApplication_ImageMessage{}
		var anc *waMediaTransport.ImageTransport_Ancillary
		if imgW > 0 && imgH > 0 {
			w32, h32 := uint32(imgW), uint32(imgH)
			anc = &waMediaTransport.ImageTransport_Ancillary{Width: &w32, Height: &h32}
		}
		if err := imgMsg.Set(&waMediaTransport.ImageTransport{
			Integral:  &waMediaTransport.ImageTransport_Integral{Transport: transport},
			Ancillary: anc,
		}); err != nil {
			return "", "", err
		}
		content.Content = &waConsumerApplication.ConsumerApplication_Content_ImageMessage{ImageMessage: imgMsg}
	case "video":
		vidMsg := &waConsumerApplication.ConsumerApplication_VideoMessage{}
		if err := vidMsg.Set(&waMediaTransport.VideoTransport{
			Integral: &waMediaTransport.VideoTransport_Integral{Transport: transport},
		}); err != nil {
			return "", "", err
		}
		content.Content = &waConsumerApplication.ConsumerApplication_Content_VideoMessage{VideoMessage: vidMsg}
	case "audio":
		audMsg := &waConsumerApplication.ConsumerApplication_AudioMessage{}
		if err := audMsg.Set(&waMediaTransport.AudioTransport{
			Integral: &waMediaTransport.AudioTransport_Integral{Transport: transport},
		}); err != nil {
			return "", "", err
		}
		content.Content = &waConsumerApplication.ConsumerApplication_Content_AudioMessage{AudioMessage: audMsg}
	case "sticker":
		// Mirrors mautrix-meta pkg/msgconv/to-whatsapp.go: stickers travel as
		// ConsumerApplication_StickerMessage over StickerTransport (uploaded
		// with the image media type, matching upstream msgToMediaType).
		stkMsg := &waConsumerApplication.ConsumerApplication_StickerMessage{}
		var stkAnc *waMediaTransport.StickerTransport_Ancillary
		if imgW > 0 && imgH > 0 {
			w32, h32 := uint32(imgW), uint32(imgH)
			stkAnc = &waMediaTransport.StickerTransport_Ancillary{Width: &w32, Height: &h32}
		}
		if err := stkMsg.Set(&waMediaTransport.StickerTransport{
			Integral:  &waMediaTransport.StickerTransport_Integral{Transport: transport},
			Ancillary: stkAnc,
		}); err != nil {
			return "", "", err
		}
		content.Content = &waConsumerApplication.ConsumerApplication_Content_StickerMessage{StickerMessage: stkMsg}
	default:
		docMsg := &waConsumerApplication.ConsumerApplication_DocumentMessage{FileName: proto.String(filename)}
		if err := docMsg.Set(&waMediaTransport.DocumentTransport{
			Integral: &waMediaTransport.DocumentTransport_Integral{Transport: transport},
		}); err != nil {
			return "", "", err
		}
		content.Content = &waConsumerApplication.ConsumerApplication_Content_DocumentMessage{DocumentMessage: docMsg}
	}
	consumerApp := &waConsumerApplication.ConsumerApplication{
		Payload: &waConsumerApplication.ConsumerApplication_Payload{
			Payload: &waConsumerApplication.ConsumerApplication_Payload_Content{Content: content},
		},
	}
	server := waTypes.MessengerServer
	if isGroup {
		server = waTypes.GroupServer
	}
	targetJID := waTypes.NewJID(threadID, server)
	resp, err := waClient.SendFBMessage(ctx, targetJID, consumerApp, nil)
	if err != nil {
		return "", "", err
	}
	msgID := resp.ID
	if msgID == "" {
		msgID = "e2ee_" + strconv.FormatInt(time.Now().UnixNano(), 10)
	}
	attID := firstNonEmpty(uploaded.ObjectID, msgID+":0")
	ts := resp.Timestamp.UnixMilli()
	if ts <= 0 {
		ts = time.Now().UnixMilli()
	}
	senderID := strconv.FormatInt(selfUserID, 10)
	tx, txErr := db.BeginTx(ctx, nil)
	if txErr == nil {
		defer tx.Rollback()
		_, _ = tx.ExecContext(ctx, `INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES (?, ?, ?, '', ?, 1, 2) ON CONFLICT(id) DO UPDATE SET outgoing=1, send_status=2`, msgID, threadID, senderID, ts)
		_, _ = tx.ExecContext(ctx, `INSERT INTO message_attachments (attachment_id, message_id, filename, mime_type, attachment_kind, playable_url, preview_width, preview_height, file_size, media_key, file_sha256, file_enc_sha256, direct_path, media_type, object_id, server_media_type, is_encrypted, local_data) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?) ON CONFLICT(attachment_id) DO UPDATE SET message_id=excluded.message_id, local_data=excluded.local_data`,
			attID, msgID, filename, mimeType, attKind, uploaded.URL, imgW, imgH, int64(len(payload)), uploaded.MediaKey, uploaded.FileSHA256, uploaded.FileEncSHA256, uploaded.DirectPath, string(waMediaType), uploaded.ObjectID, attKind, payload)
		_, _ = tx.ExecContext(ctx, `UPDATE threads SET snippet='[Attachment]', updated_at=MAX(updated_at, ?) WHERE id=?`, ts, threadID)
		_, _ = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID)
		if err := tx.Commit(); err == nil && notifier != nil {
			notifier.notify()
		}
	}
	return msgID, attID, nil
}

func ensureSentLightspeedMediaPersisted(ctx context.Context, db *sql.DB, notifier *eventNotifier, response *table.LSTable, threadID string, selfUserID, otid int64, fbIDStr, filename, mimeType, attKind string, payload []byte, imgW, imgH int64) string {
	var sentMsgID string
	if response != nil {
		for _, m := range response.LSInsertMessage {
			if m.MessageId != "" {
				sentMsgID = m.MessageId
				break
			}
		}
		if sentMsgID == "" {
			for _, m := range response.LSUpsertMessage {
				if m.MessageId != "" {
					sentMsgID = m.MessageId
					break
				}
			}
		}
		if sentMsgID == "" {
			for _, m := range response.LSDeleteThenInsertMessage {
				if m.MessageId != "" {
					sentMsgID = m.MessageId
					break
				}
			}
		}
	}
	if sentMsgID == "" {
		sentMsgID = "sent_" + strconv.FormatInt(otid, 10)
	}
	ts := time.Now().UnixMilli()
	senderID := strconv.FormatInt(selfUserID, 10)
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return sentMsgID
	}
	defer tx.Rollback()
	_, _ = tx.ExecContext(ctx, `INSERT OR IGNORE INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES (?, ?, ?, '', ?, 1, 2)`, sentMsgID, threadID, senderID, ts)
	_, _ = tx.ExecContext(ctx, `INSERT INTO message_attachments (attachment_id, message_id, filename, mime_type, attachment_kind, preview_width, preview_height, file_size, local_data) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(attachment_id) DO UPDATE SET message_id=CASE WHEN message_attachments.message_id='' THEN excluded.message_id ELSE message_attachments.message_id END, attachment_kind=CASE WHEN message_attachments.attachment_kind='' THEN excluded.attachment_kind ELSE message_attachments.attachment_kind END, preview_width=CASE WHEN message_attachments.preview_width=0 THEN excluded.preview_width ELSE message_attachments.preview_width END, preview_height=CASE WHEN message_attachments.preview_height=0 THEN excluded.preview_height ELSE message_attachments.preview_height END, local_data=CASE WHEN message_attachments.playable_url='' AND message_attachments.preview_url='' THEN excluded.local_data ELSE message_attachments.local_data END`,
		fbIDStr, sentMsgID, filename, mimeType, attKind, imgW, imgH, int64(len(payload)), payload)
	_, _ = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID)
	if err := tx.Commit(); err == nil && notifier != nil {
		notifier.notify()
	}
	return sentMsgID
}

func prepareAccount(ctx context.Context, db *sql.DB, userID string) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var current string
	err = tx.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key='messenger_user_id'`).Scan(&current)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	if current != userID {
		for _, statement := range []string{`DELETE FROM conversation_themes`, `DELETE FROM thread_themes`, `DELETE FROM message_attachments`, `DELETE FROM thread_message_ranges`, `DELETE FROM thread_read_receipts`, `DELETE FROM thread_participants`, `DELETE FROM contacts`, `DELETE FROM threads`, `DELETE FROM outbox`} {
			if _, err := tx.ExecContext(ctx, statement); err != nil {
				return err
			}
		}
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value`, userID); err != nil {
		return err
	}
	return tx.Commit()
}

func hasCredentialFields(step *bridgev2.LoginStep) bool {
	if step == nil || step.UserInputParams == nil {
		return false
	}
	hasUsername, hasPassword := false, false
	for _, field := range step.UserInputParams.Fields {
		hasUsername = hasUsername || field.ID == "username"
		hasPassword = hasPassword || field.ID == "password"
	}
	return hasUsername && hasPassword
}

func allowedMediaHost(host string) bool {
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	for _, domain := range []string{"fbcdn.net", "fbsbx.com", "facebook.com", "messenger.com", "cdninstagram.com", "instagram.com", "whatsapp.net", "whatsapp.com"} {
		if host == domain || strings.HasSuffix(host, "."+domain) {
			return true
		}
	}
	return false
}

func validateMetaMediaURL(raw string) (*url.URL, error) {
	parsed, err := url.Parse(raw)
	if err != nil || parsed.Scheme != "https" || parsed.Hostname() == "" || parsed.User != nil || !allowedMediaHost(parsed.Hostname()) {
		return nil, errors.New("media URL is not an allowed HTTPS Meta URL")
	}
	return parsed, nil
}

func writeMedia(w http.ResponseWriter, payload []byte, mimeType string) {
	if mimeType == "" {
		mimeType = http.DetectContentType(payload)
	}
	w.Header().Set("Content-Type", mimeType)
	// The Swift Unix-socket transport consumes the HTTP body as raw bytes.
	w.Header().Set("Content-Length", strconv.Itoa(len(payload)))
	w.Header().Set("Cache-Control", "private, max-age=300")
	_, _ = w.Write(payload)
}

func firstNonEmpty(values ...string) string {
	for _, value := range values {
		if value != "" {
			return value
		}
	}
	return ""
}

func (s *backendState) recordDiagnosticError(stage string, err error) {
	if err == nil {
		return
	}
	log.Printf("%s: %v", stage, err)
	if s == nil {
		return
	}
	entry := time.Now().Format(time.RFC3339) + " | " + stage + " | " + err.Error()
	s.diagMu.Lock()
	s.recentErrors = append(s.recentErrors, entry)
	if len(s.recentErrors) > 20 {
		s.recentErrors = s.recentErrors[len(s.recentErrors)-20:]
	}
	s.diagMu.Unlock()
}

func registerDiagnosticsRoute(mux *http.ServeMux, state *backendState) {
	mux.HandleFunc("GET /v1/diagnostics", func(w http.ResponseWriter, r *http.Request) {
		ctx := r.Context()
		var totalThreads, e2eeThreads, emptyTitleThreads, emptySnippetThreads, zeroMessageE2EEThreads int
		var contactsCount, hybridMappingsCount, cutoversCount int
		_ = state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM threads`).Scan(&totalThreads)
		_ = state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM threads WHERE is_e2ee=1`).Scan(&e2eeThreads)
		_ = state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM threads WHERE title=''`).Scan(&emptyTitleThreads)
		_ = state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM threads WHERE snippet=''`).Scan(&emptySnippetThreads)
		_ = state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM threads t WHERE t.is_e2ee=1 AND NOT EXISTS (SELECT 1 FROM messages m WHERE m.thread_id=t.id)`).Scan(&zeroMessageE2EEThreads)
		_ = state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM contacts`).Scan(&contactsCount)
		if hasHybrid, _ := tableExistsInDB(ctx, state.db, "hybrid_thread_mappings"); hasHybrid {
			_ = state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM hybrid_thread_mappings`).Scan(&hybridMappingsCount)
		}
		if hasCutovers, _ := tableExistsInDB(ctx, state.db, "thread_cutovers"); hasCutovers {
			_ = state.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM thread_cutovers`).Scan(&cutoversCount)
		}
		state.mu.RLock()
		userID := state.userID
		status := state.status
		waConnected := state.waClient != nil && state.waClient.IsConnected()
		state.mu.RUnlock()

		historyEnrolled := false
		backfillState := "unknown"
		if userID > 0 {
			if dev, err := readHistoryDevice(ctx, state.db, userID); err == nil && dev != nil && dev.ID != "" {
				historyEnrolled = true
			}
			backfillState, _ = encryptedBackfillState(ctx, state.db, userID)
		}
		state.diagMu.Lock()
		recentErrs := append([]string(nil), state.recentErrors...)
		state.diagMu.Unlock()
		if recentErrs == nil {
			recentErrs = []string{}
		}

		writeJSON(w, map[string]any{
			"connectionStatus":       status,
			"totalThreads":           totalThreads,
			"e2eeThreads":            e2eeThreads,
			"emptyTitleThreads":      emptyTitleThreads,
			"emptySnippetThreads":    emptySnippetThreads,
			"zeroMessageE2EEThreads": zeroMessageE2EEThreads,
			"contactsCount":          contactsCount,
			"hybridMappingsCount":    hybridMappingsCount,
			"cutoversCount":          cutoversCount,
			"waConnected":            waConnected,
			"historyDeviceEnrolled":  historyEnrolled,
			"e2eeBackfillState":      backfillState,
			"threadBackfill":         readThreadBackfillSnapshot(ctx, state),
			"recentErrors":           recentErrs,
		})
	})
}
