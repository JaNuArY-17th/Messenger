package zalo

import (
	"bytes"
	"encoding/json"
	"net/http"
	"sort"
	"strconv"
	"strings"

	"github.com/amrakk/zcago/session"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

type zaloDirectoryItem struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Avatar string `json:"avatar"`
}

func directoryID(s string) bool {
	return s != "" && len(s) <= 32 && strings.Trim(s, "0123456789") == ""
}

// Zalo returns both nested profiles and, for blocked contacts, bare IDs.
func parseDirectoryItems(raw json.RawMessage, groups bool) ([]zaloDirectoryItem, bool) {
	var root any
	decoder := json.NewDecoder(bytes.NewReader(raw))
	decoder.UseNumber()
	if decoder.Decode(&root) != nil {
		return nil, false
	}
	if root == nil {
		return []zaloDirectoryItem{}, true
	}
	switch root.(type) {
	case map[string]any, []any:
	default:
		return nil, false
	}
	idKeys, nameKeys := []string{"userId", "uid", "user_id", "fid"}, []string{"displayName", "zaloName", "name", "dName"}
	if groups {
		idKeys, nameKeys = []string{"groupId", "grid", "grId", "group_id"}, []string{"name", "groupName", "gname"}
	}
	pick := func(obj map[string]any, keys []string) string {
		for _, k := range keys {
			switch value := obj[k].(type) {
			case string:
				if value != "" {
					return value
				}
			case json.Number:
				return value.String()
			}
		}
		return ""
	}
	rows := map[string]zaloDirectoryItem{}
	add := func(id, name, avatar string) {
		if !directoryID(id) {
			return
		}
		old, exists := rows[id]
		if !exists || (old.Name == "" && name != "") {
			rows[id] = zaloDirectoryItem{ID: id, Name: name, Avatar: avatar}
		}
	}
	queue := []any{root}
	for visited := 0; len(queue) > 0 && visited < 8000 && len(rows) < 1000; visited++ {
		value := queue[0]
		queue = queue[1:]
		switch v := value.(type) {
		case map[string]any:
			id := pick(v, idKeys)
			name := pick(v, nameKeys)
			add(id, name, pick(v, []string{"avatar", "avt", "groupAvatar"}))
			for key, child := range v {
				if !groups && directoryID(key) {
					add(key, "", "")
				}
				switch child.(type) {
				case map[string]any, []any:
					queue = append(queue, child)
				}
			}
		case []any:
			for _, child := range v {
				switch item := child.(type) {
				case map[string]any, []any:
					queue = append(queue, item)
				case string:
					if !groups {
						add(item, "", "")
					}
				case json.Number:
					if !groups {
						add(item.String(), "", "")
					}
				}
			}
		}
	}
	out := make([]zaloDirectoryItem, 0, len(rows))
	for _, row := range rows {
		out = append(out, row)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ID < out[j].ID })
	// Empty arrays and counters are valid. Unknown nonempty containers are not.
	if len(out) == 0 {
		if obj, ok := root.(map[string]any); ok {
			for _, value := range obj {
				switch v := value.(type) {
				case map[string]any:
					if len(v) > 0 {
						return out, false
					}
				case []any:
					if len(v) > 0 {
						return out, false
					}
				}
			}
		} else if a, ok := root.([]any); ok && len(a) > 0 {
			return out, false
		}
	}
	return out, true
}

func (s *state) directorySession(r *http.Request) (session.Context, bool) {
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		return nil, false
	}
	sc, err := c.GetContext()
	return sc, err == nil
}

func (s *state) groupInvitations(w http.ResponseWriter, r *http.Request) {
	sc, ok := s.directorySession(r)
	if !ok {
		http.Error(w, "Not signed in", 401)
		return
	}
	raw, err := serviceRequest(r.Context(), sc, "group", "/api/group/inv-box/list",
		map[string]any{"mpage": 1, "page": 0, "invPerPage": 10, "mcount": 10, "lastGroupId": nil, "avatar_size": 160, "member_avatar_size": 160})
	if err != nil {
		http.Error(w, "Invitations unavailable", 502)
		return
	}
	items, valid := parseDirectoryItems(raw, true)
	if !valid {
		http.Error(w, "Unsupported invitation response", 502)
		return
	}
	httpapi.WriteJSON(w, map[string]any{"items": items, "partial": true})
}

func (s *state) joinGroupInvitation(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !directoryID(id) {
		http.Error(w, "Invalid group", 400)
		return
	}
	sc, ok := s.directorySession(r)
	if !ok {
		http.Error(w, "Not signed in", 401)
		return
	}
	_, err := serviceRequest(r.Context(), sc, "group", "/api/group/inv-box/join", map[string]any{"grid": id, "lang": "vi"})
	if err != nil {
		http.Error(w, "Could not join group", 502)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "ok"})
}

func (s *state) rejectGroupInvitation(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !directoryID(id) {
		http.Error(w, "Invalid group", 400)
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
	blockFuture := r.URL.Query().Get("block") == "1"
	if _, err := c.RemoveGroupInviteBox(r.Context(), blockFuture, id); err != nil {
		http.Error(w, "Could not reject invitation", 502)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "ok"})
}

func (s *state) blockedDirectory(w http.ResponseWriter, r *http.Request) {
	sc, ok := s.directorySession(r)
	if !ok {
		http.Error(w, "Not signed in", 401)
		return
	}
	page, err := strconv.Atoi(r.URL.Query().Get("page"))
	if err != nil || page < 1 || page > 1000 {
		http.Error(w, "Invalid page", 400)
		return
	}
	raw, err := serviceRequest(r.Context(), sc, "friend", "/api/friend/blocklistv2", map[string]any{"page": page, "count": 50, "avatar": 75})
	if err != nil {
		http.Error(w, "Blocklist unavailable", 502)
		return
	}
	items, valid := parseDirectoryItems(raw, false)
	if !valid {
		http.Error(w, "Unsupported blocklist response", 502)
		return
	}
	httpapi.WriteJSON(w, map[string]any{"items": items, "partial": true})
}
