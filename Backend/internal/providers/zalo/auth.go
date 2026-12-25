package zalo

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"log"
	"net"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/amrakk/zcago"
	"github.com/amrakk/zcago/config"
	"github.com/amrakk/zcago/model"
	"github.com/amrakk/zcago/session/auth"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

var (
	errAccountMismatch  = errors.New("Zalo account does not match the saved account slot")
	errAccountDuplicate = errors.New("Zalo account is already connected in another slot")
)

func zaloImageMetadata(path string) (model.AttachmentMetadata, error) {
	info, err := os.Stat(path)
	if err != nil {
		return model.AttachmentMetadata{}, err
	}
	w, h := 800, 600
	if raw, err := os.ReadFile(path); err == nil {
		w, h = decodeImageDimensions(raw)
	}
	return model.AttachmentMetadata{
		Size:   info.Size(),
		Width:  w,
		Height: h,
	}, nil
}

func newSDK() (zcago.Zalo, *trackingCookieJar) {
	jar := newTrackingCookieJar()
	z := zcago.NewZalo(
		zcago.WithLogging(false),
		zcago.WithCheckUpdate(false),
		zcago.WithSelfListen(true),
		zcago.WithImageMetadataGetter(zaloImageMetadata),
		zcago.WithHTTPClient(&http.Client{Jar: jar}),
	)
	return z, jar
}

func sdk() zcago.Zalo {
	z, _ := newSDK()
	return z
}

func isTransientRestoreError(err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, context.DeadlineExceeded) || errors.Is(err, context.Canceled) {
		return true
	}
	var netErr net.Error
	return errors.As(err, &netErr)
}

// zcago v0.3.0 can panic during QR cleanup after an early network failure.
func loginQR(ctx context.Context, z zcago.Zalo, callback zcago.LoginQRCallback) (client zcago.API, err error) {
	defer func() {
		if recover() != nil {
			client = nil
			err = errors.New("Zalo QR login failed")
		}
	}()
	return z.LoginQR(ctx, nil, callback)
}

// QR login outlives the HTTP request. Cancellation on logout invalidates the attempt.
func (s *state) startQR(w http.ResponseWriter, r *http.Request) {
	s.authMu.Lock()
	defer s.authMu.Unlock()
	s.mu.Lock()
	if s.client != nil || s.qrCancel != nil {
		s.mu.Unlock()
		http.Error(w, "Login already active", 409)
		return
	}
	ctx, cancel := context.WithTimeout(s.ctx, 3*time.Minute)
	s.attempt++
	attempt := s.attempt
	s.qrCancel = cancel
	s.qrState = "starting"
	s.qrImage = ""
	s.authFailure = ""
	s.mu.Unlock()
	go func() {
		defer cancel()
		var info auth.QRGotLoginInfoData
		var infoMu sync.Mutex
		zaloSDK, jar := newSDK()
		client, err := loginQR(ctx, zaloSDK, func(event auth.LoginQREvent) {
			switch e := event.(type) {
			case auth.EventGotLoginInfo:
				infoMu.Lock()
				info = e.Data
				infoMu.Unlock()
			case auth.EventQRCodeGenerated:
				s.mu.Lock()
				if s.attempt == attempt && s.qrCancel != nil && ctx.Err() == nil {
					s.qrImage = base64.StdEncoding.EncodeToString([]byte(e.Data.Image))
					s.qrState = "scan"
				}
				s.mu.Unlock()
			case auth.EventQRCodeScanned:
				s.mu.Lock()
				if s.attempt == attempt && ctx.Err() == nil {
					s.qrState = "confirm"
				}
				s.mu.Unlock()
			case auth.EventQRCodeExpired, auth.EventQRCodeDeclined:
				s.mu.Lock()
				if s.attempt == attempt && ctx.Err() == nil {
					s.qrImage = ""
					s.qrState = "expired"
				}
				s.mu.Unlock()
			}
		})
		if err == nil && ctx.Err() == nil {
			infoMu.Lock()
			loginInfo := info
			infoMu.Unlock()
			sc, e := client.GetContext()
			if e == nil && sc != nil {
				snapshot := jar.Snapshot()
				var cookies zcago.CookieUnion
				if len(snapshot) > 0 {
					cookies = zcago.NewCookieArray(snapshot)
				} else {
					fallback := sc.CookieJar().Cookies(&config.DefaultURL)
					for _, hc := range fallback {
						if hc.Domain == "" {
							hc.Domain = ".zalo.me"
						}
						if hc.Path == "" {
							hc.Path = "/"
						}
					}
					cookies = zcago.NewHTTPCookie(fallback)
				}
				cred := zcago.NewCredentials(loginInfo.IMEI, cookies, loginInfo.UserAgent, nil)
				if cred.IsValid() {
					if raw, e := json.Marshal(cred); e == nil {
						err = s.activate(ctx, client, raw)
					} else {
						err = e
					}
				} else {
					err = context.Canceled
				}
			} else {
				err = context.Canceled
			}
		}
		s.mu.Lock()
		// A canceled attempt must not replace a newer login state.
		if s.attempt == attempt {
			s.qrCancel = nil
			s.qrImage = ""
			if err != nil || ctx.Err() != nil {
				if s.client == nil {
					s.qrState = "failed"
					if errors.Is(err, errAccountMismatch) || errors.Is(err, errAccountDuplicate) {
						s.authFailure = err.Error()
					}
				}
			}
		}
		s.mu.Unlock()
	}()
	httpapi.WriteJSON(w, map[string]string{"state": "starting"})
}

func (s *state) activate(ctx context.Context, client zcago.API, raw []byte) error {
	profile, err := client.GetAccountInfo(ctx)
	if err != nil || profile == nil || client.GetOwnID() == "" {
		if err != nil {
			return err
		}
		return context.Canceled
	}
	account := client.GetOwnID()
	s.mu.Lock()
	if s.expectedAccount != "" && account != s.expectedAccount {
		s.mu.Unlock()
		return errAccountMismatch
	}
	if s.excludedAccounts[account] {
		s.mu.Unlock()
		return errAccountDuplicate
	}
	if ctx.Err() != nil || s.client != nil {
		s.mu.Unlock()
		return context.Canceled
	}
	s.mu.Unlock()
	if _, err = s.db.ExecContext(ctx, "INSERT OR REPLACE INTO zalo_session(id,credentials,account) VALUES(1,?,?)", string(raw), account); err != nil {
		return err
	}
	s.mu.Lock()
	if ctx.Err() != nil || s.client != nil {
		s.mu.Unlock()
		return context.Canceled
	}
	sessionCtx, cancel := context.WithCancel(s.ctx)
	s.client = client
	s.account = account
	s.name = profile.Profile.DisplayName
	s.avatar = profile.Profile.Avatar
	s.cancel = cancel
	wake := make(chan struct{}, 1)
	s.preloadWake = wake
	cloudWake := make(chan struct{}, 1)
	s.cloudWake = cloudWake
	s.diagnostics = syncDiagnostics{}
	s.listenerErrors.Store(0)
	s.syncStatus = "loading"
	s.qrState = "connected"
	s.qrImage = ""
	s.mu.Unlock()
	s.revision.Add(1)
	go s.preloadConversations(sessionCtx, client, account, wake)
	go s.listen(sessionCtx, client, account)
	go s.syncContacts(sessionCtx, client, account)
	if !s.monitorOnly {
		go s.repairStoredMedia(sessionCtx, account)
		go s.syncGroupCloud(sessionCtx, client, account, cloudWake)
		go s.runScheduler(sessionCtx, account)
	}
	return nil
}

func (s *state) restore(w http.ResponseWriter, r *http.Request) {
	s.authMu.Lock()
	defer s.authMu.Unlock()
	s.mu.RLock()
	active := s.client != nil || s.qrCancel != nil
	s.mu.RUnlock()
	if active {
		http.Error(w, "Login already active", 409)
		return
	}
	var raw, savedAccount string
	if err := s.db.QueryRowContext(r.Context(), "SELECT credentials,account FROM zalo_session WHERE id=1").Scan(&raw, &savedAccount); err != nil {
		http.Error(w, "No saved Zalo session", 401)
		return
	}
	savedAccount = strings.TrimSpace(savedAccount)
	s.mu.RLock()
	expected := s.expectedAccount
	excluded := savedAccount != "" && s.excludedAccounts[savedAccount]
	s.mu.RUnlock()
	if savedAccount != "" && expected != "" && savedAccount != expected {
		http.Error(w, errAccountMismatch.Error(), http.StatusConflict)
		return
	}
	if excluded {
		http.Error(w, errAccountDuplicate.Error(), http.StatusConflict)
		return
	}
	var cred zcago.Credentials
	if json.Unmarshal([]byte(raw), &cred) != nil || !cred.IsValid() {
		http.Error(w, "Invalid saved session", 401)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 60*time.Second)
	defer cancel()
	zaloSDK, jar := newSDK()
	if cred.Cookie != nil {
		jar.Restore(cred.Cookie.GetCookies())
	}
	// Pass Cookie=nil because trackingCookieJar is already seeded with exact
	// per-domain cookies; zcago.loginCookie would otherwise overwrite them under DefaultURL.
	loginCred := zcago.Credentials{
		IMEI:      cred.IMEI,
		UserAgent: cred.UserAgent,
		Language:  cred.Language,
	}
	client, err := zaloSDK.Login(ctx, loginCred)
	if err != nil {
		log.Printf("zalo restore login failed: %v", err)
		if isTransientRestoreError(err) {
			http.Error(w, "Temporary network error restoring Zalo session", http.StatusServiceUnavailable)
			return
		}
		http.Error(w, "Could not restore Zalo session", http.StatusUnauthorized)
		return
	}
	freshRaw := []byte(raw)
	if refreshed := jar.Snapshot(); len(refreshed) > 0 {
		freshCred := zcago.NewCredentials(cred.IMEI, zcago.NewCookieArray(refreshed), cred.UserAgent, cred.Language)
		if encoded, marshalErr := json.Marshal(freshCred); marshalErr == nil {
			freshRaw = encoded
		}
	}
	if err := s.activate(ctx, client, freshRaw); err != nil {
		log.Printf("zalo restore activate failed: %v", err)
		if errors.Is(err, errAccountMismatch) || errors.Is(err, errAccountDuplicate) {
			http.Error(w, err.Error(), http.StatusConflict)
			return
		}
		if isTransientRestoreError(err) {
			http.Error(w, "Temporary network error activating Zalo session", http.StatusServiceUnavailable)
			return
		}
		http.Error(w, "Could not restore Zalo session", http.StatusUnauthorized)
		return
	}
	s.loginResult(w)
}
func (s *state) loginResult(w http.ResponseWriter) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	httpapi.WriteJSON(w, map[string]string{"state": s.qrState, "userID": s.account, "name": s.name, "avatarURL": s.avatar, "image": s.qrImage, "error": s.authFailure})
}
