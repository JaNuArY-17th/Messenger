package telegram

import (
	"context"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func (s *runtimeState) handleHealth(w http.ResponseWriter, _ *http.Request) {
	httpapi.WriteJSON(w, HealthResponse{
		Status:           "ready",
		ConnectionStatus: "ready",
		ProtocolVersion:  1,
	})
}

func (s *runtimeState) handleStatus(w http.ResponseWriter, _ *http.Request) {
	httpapi.WriteJSON(w, s.statusSnapshot())
}

func (s *runtimeState) handleRevision(w http.ResponseWriter, _ *http.Request) {
	httpapi.WriteJSON(w, RevisionResponse{Revision: s.revision.Load()})
}

func (s *runtimeState) handleAuthConfig(w http.ResponseWriter, r *http.Request) {
	var req AuthConfigRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	req.APIHash = strings.TrimSpace(req.APIHash)
	if req.APIID <= 0 || req.APIHash == "" {
		http.Error(w, "apiId and apiHash are required", http.StatusBadRequest)
		return
	}
	if err := s.configureCredentials(req.APIID, req.APIHash); err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, s.statusSnapshot())
}

func (s *runtimeState) configureCredentials(apiID int, apiHash string) error {
	s.mu.Lock()
	s.apiID = apiID
	s.apiHash = apiHash
	c := s.client
	s.mu.Unlock()
	if c != nil {
		if err := c.Configure(apiID, apiHash); err != nil {
			return err
		}
	}
	if s.db != nil {
		if err := saveConfig(s.db, configKeyAPIID, strconv.Itoa(apiID)); err != nil {
			return err
		}
		if err := saveConfig(s.db, configKeyAPIHash, apiHash); err != nil {
			return err
		}
	}
	return nil
}

func (s *runtimeState) handleAuthPhone(w http.ResponseWriter, r *http.Request) {
	var req AuthPhoneRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	req.Phone = strings.TrimSpace(req.Phone)
	if req.Phone == "" {
		http.Error(w, "phone is required", http.StatusBadRequest)
		return
	}
	if req.APIID > 0 && strings.TrimSpace(req.APIHash) != "" {
		if err := s.configureCredentials(req.APIID, strings.TrimSpace(req.APIHash)); err != nil {
			writeClientError(w, err)
			return
		}
	}
	if !s.hasCredentials() {
		http.Error(w, "telegram API credentials are required", http.StatusBadRequest)
		return
	}

	s.authMu.Lock()
	defer s.authMu.Unlock()
	client := s.activeClient()
	if client == nil {
		http.Error(w, "telegram client unavailable", http.StatusServiceUnavailable)
		return
	}
	hash, err := client.SendCode(r.Context(), req.Phone)
	if err != nil {
		s.mu.Lock()
		s.lastError = sanitizeClientError(err)
		s.mu.Unlock()
		writeClientError(w, err)
		return
	}
	s.mu.Lock()
	s.pendingPhone = req.Phone
	s.phoneCodeHash = hash
	s.authStep = "awaiting_code"
	s.qrURL = ""
	s.qrExpiresAt = 0
	s.lastError = ""
	s.mu.Unlock()
	httpapi.WriteJSON(w, s.statusSnapshot())
}

func (s *runtimeState) handleAuthCode(w http.ResponseWriter, r *http.Request) {
	var req AuthCodeRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	req.Code = strings.TrimSpace(req.Code)
	if req.Code == "" {
		http.Error(w, "code is required", http.StatusBadRequest)
		return
	}

	s.authMu.Lock()
	defer s.authMu.Unlock()
	s.mu.RLock()
	phone := s.pendingPhone
	hash := s.phoneCodeHash
	client := s.client
	s.mu.RUnlock()
	if client == nil {
		http.Error(w, "telegram client unavailable", http.StatusServiceUnavailable)
		return
	}
	if phone == "" || hash == "" {
		http.Error(w, "phone login has not been started", http.StatusBadRequest)
		return
	}

	user, err := client.SignIn(r.Context(), phone, req.Code, hash)
	if errors.Is(err, ErrPasswordRequired) {
		s.mu.Lock()
		s.authStep = "awaiting_password"
		s.lastError = ""
		s.mu.Unlock()
		httpapi.WriteJSON(w, s.statusSnapshot())
		return
	}
	if err != nil {
		s.mu.Lock()
		s.lastError = sanitizeClientError(err)
		s.mu.Unlock()
		writeClientError(w, err)
		return
	}
	s.applyAuthenticatedUser(user)
	httpapi.WriteJSON(w, s.statusSnapshot())
}

func (s *runtimeState) handleAuthPassword(w http.ResponseWriter, r *http.Request) {
	var req AuthPasswordRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if req.Password == "" {
		http.Error(w, "password is required", http.StatusBadRequest)
		return
	}

	s.authMu.Lock()
	defer s.authMu.Unlock()
	s.mu.RLock()
	step := s.authStep
	s.mu.RUnlock()
	if step != "awaiting_password" {
		http.Error(w, "2FA password is not currently expected", http.StatusBadRequest)
		return
	}
	client := s.activeClient()
	if client == nil {
		http.Error(w, "telegram client unavailable", http.StatusServiceUnavailable)
		return
	}
	user, err := client.CheckPassword(r.Context(), req.Password)
	if err != nil {
		s.mu.Lock()
		s.lastError = sanitizeClientError(err)
		s.mu.Unlock()
		writeClientError(w, err)
		return
	}
	s.applyAuthenticatedUser(user)
	httpapi.WriteJSON(w, s.statusSnapshot())
}

func (s *runtimeState) handleAuthQRStart(w http.ResponseWriter, r *http.Request) {
	if !s.hasCredentials() {
		http.Error(w, "telegram API credentials are required", http.StatusBadRequest)
		return
	}

	s.authMu.Lock()
	defer s.authMu.Unlock()
	client := s.activeClient()
	if client == nil {
		http.Error(w, "telegram client unavailable", http.StatusServiceUnavailable)
		return
	}
	qrURL, expiresAt, err := client.StartQRLogin(r.Context())
	if err != nil {
		s.mu.Lock()
		s.lastError = sanitizeClientError(err)
		s.mu.Unlock()
		writeClientError(w, err)
		return
	}
	s.mu.Lock()
	s.authStep = "awaiting_qr"
	s.qrURL = qrURL
	s.qrExpiresAt = expiresAt
	s.lastError = ""
	s.mu.Unlock()
	httpapi.WriteJSON(w, QRLoginResponse{
		QRURL:     qrURL,
		ExpiresAt: expiresAt,
		Status:    "awaiting_qr",
	})
}

func (s *runtimeState) handleAuthQRPoll(w http.ResponseWriter, r *http.Request) {
	s.authMu.Lock()
	defer s.authMu.Unlock()
	client := s.requireClient(w)
	if client == nil {
		return
	}
	status, user, qrURL, expiresAt, err := client.PollQRLogin(r.Context())
	if errors.Is(err, ErrPasswordRequired) {
		s.mu.Lock()
		s.authStep = "awaiting_password"
		s.qrURL = ""
		s.lastError = ""
		s.mu.Unlock()
		httpapi.WriteJSON(w, s.statusSnapshot())
		return
	}
	if err != nil {
		s.mu.Lock()
		s.lastError = sanitizeClientError(err)
		s.mu.Unlock()
		writeClientError(w, err)
		return
	}
	if status == "connected" && user != nil {
		s.applyAuthenticatedUser(*user)
		httpapi.WriteJSON(w, s.statusSnapshot())
		return
	}
	s.mu.Lock()
	if status != "" {
		s.authStep = status
	}
	if qrURL != "" {
		s.qrURL = qrURL
		s.qrExpiresAt = expiresAt
	}
	s.mu.Unlock()
	httpapi.WriteJSON(w, s.statusSnapshot())
}

func (s *runtimeState) handleAuthCancel(w http.ResponseWriter, _ *http.Request) {
	s.authMu.Lock()
	defer s.authMu.Unlock()
	if c := s.activeClient(); c != nil {
		c.CancelAuth()
	}
	s.mu.Lock()
	if s.accountID == "" {
		s.authStep = "idle"
	}
	s.pendingPhone = ""
	s.phoneCodeHash = ""
	s.qrURL = ""
	s.qrExpiresAt = 0
	s.lastError = ""
	s.mu.Unlock()
	httpapi.WriteJSON(w, s.statusSnapshot())
}

func (s *runtimeState) handleLogout(w http.ResponseWriter, _ *http.Request) {
	s.authMu.Lock()
	defer s.authMu.Unlock()
	if c := s.activeClient(); c != nil {
		logoutCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = c.LogOut(logoutCtx)
	}
	s.clearSession()
	httpapi.WriteJSON(w, s.statusSnapshot())
}
