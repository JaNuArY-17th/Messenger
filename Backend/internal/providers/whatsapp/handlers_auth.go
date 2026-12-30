package whatsapp

import (
	"context"
	"net/http"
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

func (s *runtimeState) handleAuthQRStart(w http.ResponseWriter, r *http.Request) {
	s.authMu.Lock()
	defer s.authMu.Unlock()
	client := s.requireClient(w)
	if client == nil {
		return
	}
	st, err := client.StartQRLogin(r.Context())
	if err != nil {
		s.mu.Lock()
		s.lastError = "Failed to start QR login"
		s.qrCode = ""
		s.expiresAt = 0
		if s.accountID == "" {
			s.authStep = "idle"
		}
		s.mu.Unlock()
		writeClientError(w, err)
		return
	}
	s.mu.Lock()
	s.qrCode = st.QRCode
	s.pairCode = ""
	s.expiresAt = st.ExpiresAt
	if st.Status != "" {
		s.authStep = st.Status
	} else {
		s.authStep = "awaiting_qr"
	}
	s.lastError = st.Error
	s.mu.Unlock()
	s.revision.Add(1)
	httpapi.WriteJSON(w, QRStartResponse{
		QRCode:    st.QRCode,
		ExpiresAt: st.ExpiresAt,
		Status:    st.Status,
	})
}

func (s *runtimeState) handleAuthQRPoll(w http.ResponseWriter, r *http.Request) {
	s.authMu.Lock()
	defer s.authMu.Unlock()
	client := s.activeClient()
	if client == nil {
		httpapi.WriteJSON(w, s.statusSnapshot())
		return
	}
	st, user, err := client.PollQRLogin(r.Context())
	if err != nil {
		s.mu.Lock()
		s.lastError = "QR login poll failed"
		s.mu.Unlock()
		writeClientError(w, err)
		return
	}
	if user != nil && user.AccountID != "" {
		s.applyAuthenticatedUser(*user)
	} else {
		s.mu.Lock()
		if s.authStep != "awaiting_pair_code" || st.Status != "awaiting_pair_code" {
			// A terminal QR state must never leave the previous code visible.
			s.qrCode = st.QRCode
			s.expiresAt = st.ExpiresAt
		}
		if st.Status != "" && s.accountID == "" {
			s.authStep = st.Status
		}
		s.lastError = st.Error
		s.mu.Unlock()
	}
	httpapi.WriteJSON(w, s.statusSnapshot())
}

func (s *runtimeState) handleAuthPairPhone(w http.ResponseWriter, r *http.Request) {
	var req PairPhoneRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	req.Phone = strings.TrimSpace(req.Phone)
	if req.Phone == "" {
		http.Error(w, "phone is required", http.StatusBadRequest)
		return
	}
	showPush := true
	if req.ShowPushNotification != nil {
		showPush = *req.ShowPushNotification
	}

	s.authMu.Lock()
	defer s.authMu.Unlock()
	client := s.requireClient(w)
	if client == nil {
		return
	}
	code, expiresAt, err := client.PairPhone(r.Context(), req.Phone, showPush)
	if err != nil {
		s.mu.Lock()
		s.lastError = err.Error()
		s.mu.Unlock()
		writeClientError(w, err)
		return
	}
	s.mu.Lock()
	s.phone = req.Phone
	s.pairCode = code
	s.qrCode = ""
	s.expiresAt = expiresAt
	s.authStep = "awaiting_pair_code"
	s.lastError = ""
	s.mu.Unlock()
	s.revision.Add(1)
	httpapi.WriteJSON(w, PairPhoneResponse{
		PairCode:  code,
		ExpiresAt: expiresAt,
		Status:    "awaiting_pair_code",
	})
}

func (s *runtimeState) handleAuthCancel(w http.ResponseWriter, _ *http.Request) {
	s.authMu.Lock()
	defer s.authMu.Unlock()
	if client := s.activeClient(); client != nil {
		client.CancelAuth()
	}
	s.mu.Lock()
	if s.accountID == "" {
		s.authStep = "idle"
	}
	s.qrCode = ""
	s.pairCode = ""
	s.expiresAt = 0
	s.lastError = ""
	s.mu.Unlock()
	s.revision.Add(1)
	httpapi.WriteJSON(w, AuthCancelResponse{Status: "idle"})
}

func (s *runtimeState) handleLogout(w http.ResponseWriter, r *http.Request) {
	s.authMu.Lock()
	defer s.authMu.Unlock()
	s.mu.RLock()
	startGen := s.sessionGen
	s.mu.RUnlock()
	client := s.activeClient()
	if client != nil {
		client.CancelAuth()
		ctx, cancel := context.WithTimeout(r.Context(), 10*time.Second)
		_ = client.LogOut(ctx)
		cancel()
	}
	s.mu.RLock()
	unchanged := s.sessionGen == startGen
	s.mu.RUnlock()
	if unchanged {
		s.clearSession(true)
	}
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}
