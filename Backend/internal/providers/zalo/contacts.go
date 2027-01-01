package zalo

import (
	"encoding/json"
	"net/http"
	"sort"
	"strconv"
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
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if r.URL.Query().Get("refresh") == "1" && c != nil && c.GetOwnID() == account {
		s.syncContacts(r.Context(), c, account)
	}
	// Prefer synced friend IDs when available; fall back to all cached contacts if friend sync hasn't run yet.
	var friendCount int
	_ = s.db.QueryRowContext(r.Context(), "SELECT count(*) FROM zalo_friend_ids WHERE account=?", account).Scan(&friendCount)
	query := "SELECT c.id, c.title, c.avatar FROM zalo_contacts c WHERE c.account=? ORDER BY lower(c.title), c.id"
	if friendCount > 0 {
		query = "SELECT f.user_id, COALESCE(c.title, f.user_id), COALESCE(c.avatar, '') FROM zalo_friend_ids f LEFT JOIN zalo_contacts c ON c.account=f.account AND c.id=f.user_id WHERE f.account=? ORDER BY lower(COALESCE(c.title, f.user_id)), f.user_id"
	}
	rows, err := s.db.QueryContext(r.Context(), query, account)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	type friend struct {
		UserID      string         `json:"userID"`
		Title       string         `json:"title"`
		AvatarURL   string         `json:"avatarURL"`
		PhoneNumber string         `json:"phoneNumber,omitempty"`
		Categories  []zaloCategory `json:"categories,omitempty"`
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
	// Hydrate categories assigned to each u-<userID> thread.
	if len(out) > 0 {
		catRows, catErr := s.db.QueryContext(r.Context(),
			`SELECT tc.thread, c.id, c.name, c.color, c.position FROM zalo_thread_categories tc JOIN zalo_categories c ON c.account=tc.account AND c.id=tc.category_id WHERE tc.account=? ORDER BY c.position, c.name`, account)
		if catErr == nil {
			index := make(map[string]int, len(out))
			for i := range out {
				index[threadKey(out[i].UserID, false)] = i
			}
			for catRows.Next() {
				var threadID string
				var cat zaloCategory
				if catRows.Scan(&threadID, &cat.ID, &cat.Name, &cat.Color, &cat.Position) == nil {
					if i, ok := index[threadID]; ok {
						out[i].Categories = append(out[i].Categories, cat)
					}
				}
			}
			_ = catRows.Close()
		}
	}
	// The local contact cache stores Zalo user IDs, which are not phone numbers.
	// Ask Zalo profiles for the real phone number when privacy settings expose it.
	refresh := r.URL.Query().Get("refresh") == "1"
	s.friendPhoneMu.Lock()
	cachedReady := s.friendPhoneAcct == account && s.friendPhoneReady
	var cachedPhones map[string]string
	if cachedReady && !refresh {
		cachedPhones = make(map[string]string, len(s.friendPhones))
		for k, v := range s.friendPhones {
			cachedPhones[k] = v
		}
	}
	s.friendPhoneMu.Unlock()

	if cachedPhones != nil {
		for i := range out {
			out[i].PhoneNumber = cachedPhones[out[i].UserID]
		}
	} else if c != nil && c.GetOwnID() == account {
		byID := make(map[string]int, len(out))
		for i := range out {
			byID[out[i].UserID] = i
		}
		fetched := make(map[string]string, len(out))
		for len(ids) > 0 {
			if r.Context().Err() != nil {
				break
			}
			n := min(50, len(ids))
			batch := ids[:n]
			ids = ids[n:]
			profiles, e := c.GetUserInfo(r.Context(), batch...)
			if e != nil || profiles == nil {
				continue
			}
			for id, profile := range profiles.ChangedProfiles {
				phone := strings.TrimSpace(profile.PhoneNumber)
				if phone != "" {
					fetched[id] = phone
				}
				if i, ok := byID[id]; ok {
					out[i].PhoneNumber = phone
				}
			}
		}
		if r.Context().Err() == nil {
			s.friendPhoneMu.Lock()
			if s.activeAccount() == account {
				s.friendPhoneAcct = account
				s.friendPhones = fetched
				s.friendPhoneReady = true
			}
			s.friendPhoneMu.Unlock()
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
	var received []map[string]any
	var recommendations []map[string]any
	receivedOK := false
	if sc, err := c.GetContext(); err == nil {
		if raw, e := serviceRequest(r.Context(), sc, "friend", "/api/friend/recommendsv2/list", map[string]any{"imei": sc.IMEI()}); e == nil {
			received, recommendations, receivedOK = parseFriendRecommendations(raw)
		}
	}
	sentRows := []map[string]any{}
	if sent != nil {
		for _, item := range *sent {
			if item.UserID != "" {
				sentRows = append(sentRows, map[string]any{
					"userId":      item.UserID,
					"displayName": item.DisplayName,
					"zaloName":    item.ZaloName,
					"avatar":      item.Avatar,
					"message":     item.FReqInfo.Message,
					"time":        int64(item.FReqInfo.Time),
				})
			}
		}
	}
	sort.Slice(sentRows, func(i, j int) bool {
		ti, _ := sentRows[i]["time"].(int64)
		tj, _ := sentRows[j]["time"].(int64)
		if ti != tj {
			return ti > tj
		}
		ui, _ := sentRows[i]["userId"].(string)
		uj, _ := sentRows[j]["userId"].(string)
		return ui < uj
	})
	out := map[string]any{
		"sent":            sentRows,
		"received":        received,
		"recommendations": recommendations,
		"partial":         sentErr != nil || !receivedOK,
	}
	httpapi.WriteJSON(w, out)
}

// The recommendations endpoint returns both incoming friend requests (type 2) and
// friend suggestions (type 1).
func parseFriendRecommendations(raw json.RawMessage) ([]map[string]any, []map[string]any, bool) {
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
				RecommInfo  struct {
					Message string `json:"message"`
				} `json:"recommInfo"`
			} `json:"dataInfo"`
		} `json:"recommItems"`
	}
	if json.Unmarshal(raw, &data) != nil || data.Items == nil {
		return nil, nil, false
	}
	type row struct {
		value map[string]any
		time  int64
	}
	var reqRows, recRows []row
	for _, item := range data.Items {
		info := item.Info
		if info.Type != 1 && info.Type != 2 {
			continue
		}
		id := strings.Trim(string(info.UserID), `" `)
		if id == "" || id == "null" {
			id = strings.Trim(string(info.UID), `" `)
		}
		if id == "" || id == "null" {
			continue
		}
		entry := map[string]any{
			"userId":      id,
			"displayName": info.DisplayName,
			"zaloName":    info.ZaloName,
			"avatar":      info.Avatar,
			"message":     info.RecommInfo.Message,
			"time":        info.Time,
		}
		if info.Type == 2 {
			reqRows = append(reqRows, row{entry, info.Time})
		} else {
			recRows = append(recRows, row{entry, info.Time})
		}
	}
	sort.SliceStable(reqRows, func(i, j int) bool { return reqRows[i].time > reqRows[j].time })
	sort.SliceStable(recRows, func(i, j int) bool { return recRows[i].time > recRows[j].time })
	received := make([]map[string]any, 0, len(reqRows))
	for _, item := range reqRows {
		received = append(received, item.value)
	}
	recommendations := make([]map[string]any, 0, len(recRows))
	for _, item := range recRows {
		recommendations = append(recommendations, item.value)
	}
	return received, recommendations, true
}

// The recommendations endpoint also includes suggestions. Only type 2 is an
// incoming friend request. requested/list contains outgoing requests.
func receivedFriendRequests(raw json.RawMessage) ([]map[string]string, bool) {
	rows, _, ok := parseFriendRecommendations(raw)
	if !ok {
		return nil, false
	}
	out := make([]map[string]string, 0, len(rows))
	for _, r := range rows {
		m := map[string]string{
			"userId":      stringField(r["userId"]),
			"displayName": stringField(r["displayName"]),
			"zaloName":    stringField(r["zaloName"]),
			"avatar":      stringField(r["avatar"]),
		}
		if t, ok := r["time"].(int64); ok && t > 0 {
			m["time"] = strconv.FormatInt(t, 10)
		}
		out = append(out, m)
	}
	return out, true
}

func stringField(v any) string {
	s, _ := v.(string)
	return s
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
		r.Body = http.MaxBytesReader(w, r.Body, 64<<10)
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
