package zalo

import (
	"net/http"
	"strings"
	"time"

	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

func (s *state) sendContactCard(w http.ResponseWriter, r *http.Request) {
	thread, kind, ok := parseThread(r.PathValue("id"))
	var in struct {
		ContactID string `json:"contactID"`
	}
	if !ok {
		http.Error(w, "Invalid thread", 400)
		return
	}
	if !decode(w, r, &in) {
		return
	}
	id := strings.TrimSpace(in.ContactID)
	if id == "" || len(id) > 32 || strings.Trim(id, "0123456789") != "" {
		http.Error(w, "Invalid contact", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	sc, err := c.GetContext()
	if err != nil {
		http.Error(w, "Session unavailable", 409)
		return
	}
	service, path := "chat", "/api/message/contact"
	params := map[string]any{"toId": thread, "clientId": time.Now().UnixMilli(), "contactId": id}
	if kind == model.ThreadTypeGroup {
		service, path = "group", "/api/group/contact"
		delete(params, "toId")
		params["grid"], params["visibility"] = thread, 0
	}
	if _, err = servicePostRequest(r.Context(), sc, service, path, params); err != nil {
		http.Error(w, "Contact could not be sent", 502)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "sent"})
}
