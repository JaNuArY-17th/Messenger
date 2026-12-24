package zalo

import (
	"encoding/json"
	"net/http"
	"strings"
	"time"

	"github.com/amrakk/zcago/api"
	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

func (s *state) listGroups(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	adminMap := map[string]bool{}
	if c != nil && c.GetOwnID() == account && r.URL.Query().Get("refresh") == "1" {
		if groups, err := c.GetAllGroups(r.Context()); err == nil && groups != nil {
			ids := make([]string, 0, len(groups.GridVerMap))
			for id := range groups.GridVerMap {
				ids = append(ids, id)
			}
			for len(ids) > 0 && r.Context().Err() == nil {
				n := min(len(ids), 50)
				info, err := c.GetGroupInfo(r.Context(), ids[:n]...)
				ids = ids[n:]
				if err != nil || info == nil {
					continue
				}
				for id, g := range info.GridInfoMap {
					avatar := g.FullAvatar
					if avatar == "" {
						avatar = g.Avatar
					}
					s.reconcileGroupThread(r.Context(), account, id)
					_, _ = s.db.ExecContext(r.Context(), `INSERT INTO zalo_threads(account,id,title,avatar,is_group) VALUES(?,?,?,?,1)
						ON CONFLICT(account,id) DO UPDATE SET title=excluded.title,avatar=excluded.avatar,is_group=1`,
						account, threadKey(id, true), g.Name, avatar)
					if g.CreatorID == account {
						adminMap[id] = true
					} else {
						for _, aid := range g.AdminIDs {
							if aid == account {
								adminMap[id] = true
								break
							}
						}
					}
				}
				s.syncGroupAvatars(r.Context(), c, account, info.GridInfoMap)
			}
		}
	}
	rows, err := s.db.QueryContext(r.Context(), `SELECT t.id, t.title, t.avatar, t.updated, COALESCE(a.members, '[]'), COALESCE(a.member_count, 0)
		FROM zalo_threads t
		LEFT JOIN zalo_group_avatars a ON a.account=t.account AND a.id=t.id
		WHERE t.account=? AND t.is_group=1
		ORDER BY t.updated DESC, lower(t.title), t.id`, account)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	type groupMember struct {
		ID        string `json:"id"`
		Name      string `json:"name"`
		AvatarURL string `json:"avatarURL"`
	}
	type groupItem struct {
		GroupID          string         `json:"groupID"`
		Name             string         `json:"name"`
		AvatarURL        string         `json:"avatarURL"`
		MemberCount      int            `json:"memberCount"`
		UpdatedAt        int64          `json:"updatedAt"`
		IsAdminOrCreator bool           `json:"isAdminOrCreator"`
		Members          []groupMember  `json:"members,omitempty"`
		Categories       []zaloCategory `json:"categories,omitempty"`
	}
	out := []groupItem{}
	for rows.Next() {
		var threadID, title, avatar, membersJSON string
		var updatedAt int64
		var memberCount int
		if rows.Scan(&threadID, &title, &avatar, &updatedAt, &membersJSON, &memberCount) == nil {
			gid := strings.TrimPrefix(threadID, "g-")
			var members []groupMember
			_ = json.Unmarshal([]byte(membersJSON), &members)
			out = append(out, groupItem{
				GroupID:          gid,
				Name:             title,
				AvatarURL:        avatar,
				MemberCount:      memberCount,
				UpdatedAt:        updatedAt,
				IsAdminOrCreator: adminMap[gid],
				Members:          members,
			})
		}
	}
	_ = rows.Close()
	if len(out) > 0 {
		catRows, catErr := s.db.QueryContext(r.Context(),
			`SELECT tc.thread, c.id, c.name, c.color, c.position FROM zalo_thread_categories tc JOIN zalo_categories c ON c.account=tc.account AND c.id=tc.category_id WHERE tc.account=? ORDER BY c.position, c.name`, account)
		if catErr == nil {
			index := make(map[string]int, len(out))
			for i := range out {
				index[threadKey(out[i].GroupID, true)] = i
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
	httpapi.WriteJSON(w, out)
}

func (s *state) createGroup(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Name    string   `json:"name"`
		Members []string `json:"members"`
	}
	if !decode(w, r, &in) {
		return
	}
	if len(in.Members) == 0 {
		http.Error(w, "At least one member required", 400)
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
	filtered := make([]string, 0, len(in.Members))
	for _, m := range in.Members {
		m = strings.TrimSpace(m)
		if m != "" && m != account {
			filtered = append(filtered, m)
		}
	}
	if len(filtered) == 0 {
		http.Error(w, "At least one other member required", 400)
		return
	}
	resp, err := c.CreateGroup(r.Context(), api.CreateGroupOptions{Name: strings.TrimSpace(in.Name), Members: filtered})
	if err != nil || resp == nil {
		http.Error(w, "Create group failed", 502)
		return
	}
	if resp.GroupID != "" {
		gTitle := strings.TrimSpace(in.Name)
		if gTitle == "" {
			gTitle = "New Group"
		}
		now := time.Now().UnixMilli()
		_, _ = s.db.ExecContext(r.Context(), `INSERT INTO zalo_threads(account,id,title,updated,is_group) VALUES(?,?,?,?,1) ON CONFLICT(account,id) DO UPDATE SET title=excluded.title, updated=MAX(zalo_threads.updated,excluded.updated), is_group=1`, account, threadKey(resp.GroupID, true), gTitle, now)
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{"groupId": resp.GroupID, "threadID": threadKey(resp.GroupID, true)})
}

func (s *state) manageGroupMembers(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	groupID, typ, ok := parseThread(key)
	if !ok || typ != model.ThreadTypeGroup {
		http.Error(w, "Invalid group", 400)
		return
	}
	var in struct {
		Action  string   `json:"action"` // add | remove | add_deputy | remove_deputy
		Members []string `json:"members"`
	}
	if !decode(w, r, &in) {
		return
	}
	if len(in.Members) == 0 {
		http.Error(w, "No members provided", 400)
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
	switch in.Action {
	case "add":
		_, err = c.AddUserToGroup(r.Context(), groupID, in.Members...)
	case "remove":
		_, err = c.RemoveUserFromGroup(r.Context(), groupID, in.Members...)
	case "add_deputy":
		_, err = c.AddGroupDeputy(r.Context(), groupID, in.Members...)
	case "remove_deputy":
		_, err = c.RemoveGroupDeputy(r.Context(), groupID, in.Members...)
	default:
		http.Error(w, "Unsupported member action", 400)
		return
	}
	if err != nil {
		http.Error(w, "Group member update failed", 502)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "ok"})
}

func (s *state) renameGroup(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	groupID, typ, ok := parseThread(key)
	var in struct {
		Name string `json:"name"`
	}
	if !decode(w, r, &in) {
		return
	}
	name := strings.TrimSpace(in.Name)
	if !ok || typ != model.ThreadTypeGroup || name == "" {
		http.Error(w, "Invalid group name", 400)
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
	if _, err := c.UpdateGroupName(r.Context(), groupID, name); err != nil {
		http.Error(w, "Rename group failed", 502)
		return
	}
	_, _ = s.db.ExecContext(r.Context(), "UPDATE zalo_threads SET title=? WHERE account=? AND id=?", name, account, key)
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "ok", "name": name})
}

func (s *state) leaveOrDisbandGroup(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	groupID, typ, ok := parseThread(key)
	if !ok || typ != model.ThreadTypeGroup {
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
	var err error
	if r.Method == http.MethodDelete {
		_, err = c.DeleteGroup(r.Context(), groupID)
	} else {
		_, err = c.LeaveGroup(r.Context(), groupID, false)
	}
	if err != nil {
		http.Error(w, "Group operation failed", 502)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "ok"})
}

func (s *state) groupInvites(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	res, err := c.GetGroupInviteBoxList(r.Context(), api.GetGroupInviteBoxListOptions{MPage: 1, Page: 0, InvPerPage: 20, MCount: 10})
	if err != nil {
		http.Error(w, "Invites unavailable", 502)
		return
	}
	httpapi.WriteJSON(w, res)
}

func (s *state) joinGroupInvite(w http.ResponseWriter, r *http.Request) {
	groupID := strings.TrimSpace(r.PathValue("id"))
	if groupID == "" {
		http.Error(w, "Invalid group ID", 400)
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
	if _, err := c.JoinGroupInviteBox(r.Context(), groupID); err != nil {
		http.Error(w, "Join invite failed", 502)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "joined"})
}

func (s *state) groupBoard(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	groupID, typ, ok := parseThread(key)
	if !ok || typ != model.ThreadTypeGroup {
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
	res, err := c.GetGroupBoardList(r.Context(), groupID, model.OffsetPaginationOptions{Page: 1, Count: 20})
	if err != nil {
		http.Error(w, "Board unavailable", 502)
		return
	}
	httpapi.WriteJSON(w, res)
}
