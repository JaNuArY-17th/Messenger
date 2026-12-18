package zalo

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"time"

	"github.com/amrakk/zcago/listener"
	"github.com/amrakk/zcago/session"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

type phoneStatus struct {
	State    string `json:"state"`
	Imported int    `json:"imported"`
	Skipped  int    `json:"skipped"`
}

type phoneSync struct {
	ctx          context.Context
	cancel       context.CancelFunc
	key          *rsa.PrivateKey
	public       string
	account      string
	history      *historySync
	sc           session.Context
	transferring bool
}

func (s *state) phoneStatus(w http.ResponseWriter, r *http.Request) {
	s.mu.RLock()
	status := s.phoneResult
	s.mu.RUnlock()
	if status.State == "" {
		status.State = "idle"
	}
	httpapi.WriteJSON(w, status)
}

func (s *state) startPhoneSync(w http.ResponseWriter, r *http.Request) {
	s.mu.RLock()
	h, c, account := s.history, s.client, s.account
	online := s.connection == "online"
	busy := s.phone != nil
	s.mu.RUnlock()
	if h == nil || c == nil || !online || busy {
		http.Error(w, "Zalo listener unavailable or sync active", 409)
		return
	}
	select {
	case <-h.keyReady:
	default:
		http.Error(w, "Zalo listener not ready", 409)
		return
	}
	sc, err := c.GetContext()
	if err != nil {
		http.Error(w, "Session unavailable", 409)
		return
	}
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		http.Error(w, "Key generation failed", 500)
		return
	}
	der, err := x509.MarshalPKIXPublicKey(&key.PublicKey)
	if err != nil {
		http.Error(w, "Key generation failed", 500)
		return
	}
	ctx, cancel := context.WithTimeout(h.ctx, 5*time.Minute)
	job := &phoneSync{ctx: ctx, cancel: cancel, key: key, public: base64.StdEncoding.EncodeToString(der), account: account, history: h, sc: sc}
	s.mu.Lock()
	if s.history != h || s.account != account || s.phone != nil || s.connection != "online" {
		s.mu.Unlock()
		cancel()
		http.Error(w, "Session changed", 409)
		return
	}
	s.phone = job
	s.phoneResult = phoneStatus{State: "requesting"}
	s.mu.Unlock()
	// Publish the key before sending the request, since an event may arrive immediately.
	go func() {
		_, err := serviceRequest(ctx, sc, "file", "/api/message/pull_mobile_msg", map[string]any{"pc_name": "Web", "public_key": job.public, "from_seq_id": 0, "is_retry": 0, "min_seq_id": 0, "temp_key": "", "imei": sc.IMEI()})
		if err != nil {
			s.finishPhone(job, "failed", 0, 0)
			return
		}
		s.mu.Lock()
		if s.phone == job && s.phoneResult.State == "requesting" {
			s.phoneResult.State = "awaiting_confirmation"
		}
		s.mu.Unlock()
	}()
	go func() {
		<-ctx.Done()
		if errors.Is(ctx.Err(), context.DeadlineExceeded) && s.finishPhone(job, "expired", 0, 0) {
			go cancelRemotePhone(job)
		}
	}()
	httpapi.WriteJSON(w, phoneStatus{State: "requesting"})
}

func (s *state) finishPhone(job *phoneSync, phase string, imported, skipped int) bool {
	s.mu.Lock()
	if s.phone != job {
		s.mu.Unlock()
		return false
	}
	s.phone = nil
	s.phoneResult = phoneStatus{State: phase, Imported: imported, Skipped: skipped}
	s.mu.Unlock()
	job.cancel()
	s.revision.Add(1)
	return true
}

func (s *state) cancelPhoneSync(w http.ResponseWriter, r *http.Request) {
	s.mu.RLock()
	job := s.phone
	s.mu.RUnlock()
	if job != nil {
		s.finishPhone(job, "canceled", 0, 0)
		go cancelRemotePhone(job)
	}
	httpapi.WriteJSON(w, phoneStatus{State: "canceled"})
}

func cancelRemotePhone(job *phoneSync) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	_, _ = serviceRequest(ctx, job.sc, "file", "/api/message/cancel_pull_mobile_msg", map[string]any{"pc_name": "Web", "public_key": job.public, "imei": job.sc.IMEI()})
}

func (s *state) interruptPhone(h *historySync) {
	s.mu.RLock()
	job := s.phone
	s.mu.RUnlock()
	if job != nil && job.history == h {
		s.finishPhone(job, "interrupted", 0, 0)
	}
}

func (s *state) handlePhoneEvent(account string, event listener.SyncEvent) {
	var data struct {
		Public string `json:"public_key"`
		Action *int   `json:"user_action"`
	}
	if json.Unmarshal(event.Data, &data) != nil || data.Public == "" {
		return
	}
	s.mu.Lock()
	job := s.phone
	if job == nil || job.account != account || job.public != data.Public {
		s.mu.Unlock()
		return
	}
	switch event.Action {
	case "user_confirm":
		if data.Action == nil {
			s.mu.Unlock()
			return
		}
		if *data.Action == 1 {
			s.phoneResult.State = "transferring"
			s.mu.Unlock()
			return
		}
		s.mu.Unlock()
		s.finishPhone(job, "declined", 0, 0)
	case "transfer_error":
		s.mu.Unlock()
		s.finishPhone(job, "failed", 0, 0)
	case "syncmsg_info":
		if job.transferring {
			s.mu.Unlock()
			return
		}
		job.transferring = true
		s.phoneResult.State = "transferring"
		s.mu.Unlock()
		go func() {
			imported, skipped, err := s.importPhoneBackup(job, event.Data)
			if err != nil {
				s.finishPhone(job, "failed", imported, skipped)
				return
			}
			phase := "completed"
			if skipped > 0 {
				phase = "partial"
			}
			s.finishPhone(job, phase, imported, skipped)
		}()
	default:
		s.mu.Unlock()
	}
}

var errPhoneBackup = errors.New("unsupported or invalid phone backup")
