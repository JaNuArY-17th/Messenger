package zalo

import (
	"encoding/json"
	"net/http"
	"strings"
	"unicode"

	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

// isValidZaloPhone validates a complete Vietnamese phone number (0 + 9 digits
// or 84 + 9 digits) so partial typing never spams Zalo lookup errors
// (zalolite re-notes/68).
func isValidZaloPhone(raw string) bool {
	var digits strings.Builder
	for _, r := range raw {
		if unicode.IsDigit(r) {
			digits.WriteRune(r)
		}
	}
	s := digits.String()
	return (len(s) == 10 && strings.HasPrefix(s, "0")) || (len(s) == 11 && strings.HasPrefix(s, "84"))
}

func (s *state) listFriends(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	rows, err := s.db.QueryContext(r.Context(), "SELECT id, title, avatar FROM zalo_contacts WHERE account=? ORDER BY lower(title), id", account)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	out := []map[string]string{}
	for rows.Next() {
		var id, title, avatar string
		if rows.Scan(&id, &title, &avatar) == nil {
			out = append(out, map[string]string{"userID": id, "title": title, "avatarURL": avatar})
		}
	}
	httpapi.WriteJSON(w, out)
}

func (s *state) lookupPhone(w http.ResponseWriter, r *http.Request) {
	phone := strings.TrimSpace(r.URL.Query().Get("phone"))
	if !isValidZaloPhone(phone) {
		http.Error(w, "Enter a full Vietnamese phone number (0xxxxxxxxx or 84xxxxxxxxx)", 400)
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
	res, err := c.FindUser(r.Context(), phone)
	if err != nil || res == nil {
		http.Error(w, "User not found", 404)
		return
	}
	httpapi.WriteJSON(w, res)
}

func (s *state) friendRequests(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	sent, sentErr := c.GetSentFriendRequest(r.Context())
	var received json.RawMessage
	if sc, err := c.GetContext(); err == nil {
		received, _ = serviceRequest(r.Context(), sc, "friend", "/api/friend/requested/list", map[string]any{"imei": sc.IMEI()})
	}
	out := map[string]any{
		"sent":     sent,
		"received": received,
		"partial":  sentErr != nil || len(received) == 0,
	}
	httpapi.WriteJSON(w, out)
}

func (s *state) friendAction(w http.ResponseWriter, r *http.Request) {
	uid := strings.TrimSpace(r.PathValue("id"))
	action := strings.TrimSpace(r.PathValue("action"))
	if uid == "" || len(uid) > 32 {
		http.Error(w, "Invalid user ID", 400)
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
	var err error
	switch action {
	case "send":
		var in struct {
			Message string `json:"message"`
		}
		_ = json.NewDecoder(r.Body).Decode(&in)
		_, err = c.SendFriendRequest(r.Context(), in.Message, uid)
	case "accept":
		_, err = c.AcceptFriendRequest(r.Context(), uid)
	case "reject":
		_, err = c.RejectFriendRequest(r.Context(), uid)
	case "undo":
		_, err = c.UndoFriendRequest(r.Context(), uid)
	case "remove":
		_, err = c.RemoveFriend(r.Context(), uid)
	case "block":
		_, err = c.BlockUser(r.Context(), uid)
	case "unblock":
		_, err = c.UnblockUser(r.Context(), uid)
	default:
		http.Error(w, "Unsupported action", 400)
		return
	}
	if err != nil {
		http.Error(w, "Friend action failed", 502)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "ok", "action": action})
}

func (s *state) blocklist(w http.ResponseWriter, r *http.Request) {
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
	raw, err := serviceRequest(r.Context(), sc, "friend", "/api/friend/blocklistv2", map[string]any{"page": 1, "count": 50, "avatar": 75})
	if err != nil {
		http.Error(w, "Blocklist unavailable", 502)
		return
	}
	httpapi.WriteJSON(w, raw)
}

func (s *state) listAliases(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	res, err := c.GetAliasList(r.Context(), model.OffsetPaginationOptions{Page: 1, Count: 100})
	if err != nil || res == nil {
		http.Error(w, "Aliases unavailable", 502)
		return
	}
	httpapi.WriteJSON(w, res.Items)
}
