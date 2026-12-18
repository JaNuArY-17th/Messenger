package instagram

import (
	"net/http"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func (s *runtimeState) getTyping(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !validID(id) {
		http.Error(w, "Invalid thread", 400)
		return
	}
	now := time.Now()
	s.mu.Lock()
	longID := s.threadIDs[id]
	for thread, senders := range s.typingUntil {
		for sender, expiry := range senders {
			if !now.Before(expiry) {
				delete(senders, sender)
			}
		}
		if len(senders) == 0 {
			delete(s.typingUntil, thread)
		}
	}
	active := len(s.typingUntil[longID]) > 0
	s.mu.Unlock()
	httpapi.WriteJSON(w, map[string]bool{"typing": active})
}

func (s *runtimeState) setTyping(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var input struct {
		Typing bool `json:"typing"`
	}
	if !decode(w, r, &input) {
		return
	}
	if !validID(id) {
		http.Error(w, "Invalid thread", 400)
		return
	}
	client, _, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	if err := client.SetTyping(r.Context(), id, input.Typing); err != nil {
		fail(w)
		return
	}
	httpapi.WriteJSON(w, map[string]bool{"typing": input.Typing})
}
