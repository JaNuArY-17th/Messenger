package zalo

import (
	"encoding/json"
	"net/http"
	"sort"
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
	type friend struct {
		UserID      string `json:"userID"`
		Title       string `json:"title"`
		AvatarURL   string `json:"avatarURL"`
		PhoneNumber string `json:"phoneNumber,omitempty"`
	}
	out := []friend{}
	ids := []string{}
	for rows.Next() {
		var id, title, avatar string
		if rows.Scan(&id, &title, &avatar) == nil {
			out = append(out, friend{UserID: id, Title: title, AvatarURL: avatar})
			ids = append(ids, id)
		}
	}
	_ = rows.Close()
	// The local contact cache stores Zalo user IDs, which are not phone numbers.
	// Ask Zalo profiles for the real phone number when privacy settings expose it.
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c != nil && c.GetOwnID() == account {
		byID := make(map[string]int, len(out))
		for i := range out {
			byID[out[i].UserID] = i
		}
		for len(ids) > 0 {
			n := min(50, len(ids))
			batch := ids[:n]
			ids = ids[n:]
			profiles, e := c.GetUserInfo(r.Context(), batch...)
			if e != nil || profiles == nil {
				continue
			}
			for id, profile := range profiles.ChangedProfiles {
				if i, ok := byID[id]; ok {
					out[i].PhoneNumber = strings.TrimSpace(profile.PhoneNumber)
				}
			}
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
	var received []map[string]string
	receivedOK := false
	if sc, err := c.GetContext(); err == nil {
		if raw, e := serviceRequest(r.Context(), sc, "friend", "/api/friend/recommendsv2/list", map[string]any{"imei": sc.IMEI()}); e == nil {
			received, receivedOK = receivedFriendRequests(raw)
		}
	}
	sentRows := []map[string]string{}
	if sent != nil {
		for _, item := range *sent {
			if item.UserID != "" {
				sentRows = append(sentRows, map[string]string{"userId": item.UserID, "displayName": item.DisplayName, "zaloName": item.ZaloName, "avatar": item.Avatar})
			}
		}
	}
	sort.Slice(sentRows, func(i, j int) bool { return sentRows[i]["userId"] < sentRows[j]["userId"] })
	out := map[string]any{
		"sent":     sentRows,
		"received": received,
		"partial":  sentErr != nil || !receivedOK,
	}
	httpapi.WriteJSON(w, out)
}

// The recommendations endpoint also includes suggestions. Only type 2 is an
// incoming friend request. requested/list contains outgoing requests.
func receivedFriendRequests(raw json.RawMessage) ([]map[string]string, bool) {
	var data struct {
		Items []struct {
			Info struct {
				UserID      json.RawMessage `json:"userId"`
				UID         json.RawMessage `json:"uid"`
				Type        int             `json:"recommType"`
				DisplayName string          `json:"displayName"`
				ZaloName    string          `json:"zaloName"`
				Avatar      string          `json:"avatar"`
				Time        int64           `json:"recommTime"`
			} `json:"dataInfo"`
		} `json:"recommItems"`
	}
	if json.Unmarshal(raw, &data) != nil || data.Items == nil {
		return nil, false
	}
	type row struct {
		value map[string]string
		time  int64
	}
	rows := []row{}
	for _, item := range data.Items {
		info := item.Info
		if info.Type != 2 {
			continue
		}
		id := strings.Trim(string(info.UserID), `" `)
		if id == "" || id == "null" {
			id = strings.Trim(string(info.UID), `" `)
		}
		if id == "" || id == "null" {
			continue
		}
		rows = append(rows, row{map[string]string{"userId": id, "displayName": info.DisplayName, "zaloName": info.ZaloName, "avatar": info.Avatar}, info.Time})
	}
	sort.SliceStable(rows, func(i, j int) bool { return rows[i].time > rows[j].time })
	out := make([]map[string]string, 0, len(rows))
	for _, item := range rows {
		out = append(out, item.value)
	}
	return out, true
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
