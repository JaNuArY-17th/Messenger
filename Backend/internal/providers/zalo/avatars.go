package zalo

import (
	"context"
	"encoding/json"
	"sort"
	"strings"

	"github.com/amrakk/zcago"
	"github.com/amrakk/zcago/api"
	"github.com/amrakk/zcago/model"
)

func extractGroupMemberIDs(g api.GroupInfo) []string {
	seen := make(map[string]struct{})
	add := func(raw string) {
		id := strings.TrimSpace(raw)
		if idx := strings.IndexByte(id, '_'); idx > 0 {
			id = id[:idx]
		}
		if id != "" && id != "0" {
			seen[id] = struct{}{}
		}
	}
	add(g.CreatorID)
	for _, id := range g.AdminIDs {
		add(id)
	}
	for _, id := range g.MemberIDs {
		add(id)
	}
	for _, m := range g.CurrentMembers {
		add(m.ID)
	}
	for _, entry := range g.MemVerList {
		add(entry)
	}
	out := make([]string, 0, len(seen))
	for id := range seen {
		out = append(out, id)
	}
	sort.Strings(out)
	return out
}

// Keep a stable selection so the group image does not change as views refresh.
func groupAvatarMembers(g api.GroupInfo) []avatarMember {
	members := make(map[string]avatarMember)
	for _, id := range extractGroupMemberIDs(g) {
		members[id] = avatarMember{ID: id}
	}
	for _, m := range g.CurrentMembers {
		if m.ID == "" {
			continue
		}
		name := m.DName
		if name == "" {
			name = m.ZaloName
		}
		avatar := m.Avatar
		if avatar == "" {
			avatar = m.Avatar25
		}
		members[m.ID] = avatarMember{ID: m.ID, Name: name, AvatarURL: avatar}
	}
	ids := make([]string, 0, len(members))
	for id := range members {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	result := make([]avatarMember, 0, min(4, len(ids)))
	for _, id := range ids[:min(4, len(ids))] {
		m := members[id]
		if m.Name == "" {
			m.Name = m.ID
		}
		result = append(result, m)
	}
	return result
}

func groupTotalMemberCount(g api.GroupInfo) int {
	total := g.TotalMember
	if n := len(g.MemberIDs); n > total {
		total = n
	}
	if n := len(g.CurrentMembers); n > total {
		total = n
	}
	if n := len(g.MemVerList); n > total {
		total = n
	}
	return total
}

func (s *state) syncGroupAvatars(ctx context.Context, c zcago.API, account string, groups map[string]api.GroupInfo) {
	selected := make(map[string][]avatarMember)
	counts := make(map[string]int)
	missing := make(map[string]bool)
	for id, group := range groups {
		counts[id] = groupTotalMemberCount(group)
		members := groupAvatarMembers(group)
		selected[id] = members
		for _, m := range members {
			if m.AvatarURL == "" {
				missing[m.ID] = true
			}
		}
	}
	ids := make([]string, 0, len(missing))
	for id := range missing {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	profiles := make(map[string]model.User)
	for len(ids) > 0 && ctx.Err() == nil {
		n := min(50, len(ids))
		result, err := c.GetUserInfo(ctx, ids[:n]...)
		ids = ids[n:]
		if err != nil || result == nil {
			continue
		}
		for id, p := range result.ChangedProfiles {
			profiles[id] = p
			if s.db != nil {
				name := display(p)
				_, _ = s.db.ExecContext(ctx, `INSERT INTO zalo_contacts(account,id,title,avatar) VALUES(?,?,?,?)
					ON CONFLICT(account,id) DO UPDATE SET title=CASE WHEN excluded.title<>'' THEN excluded.title ELSE zalo_contacts.title END, avatar=CASE WHEN excluded.avatar<>'' THEN excluded.avatar ELSE zalo_contacts.avatar END`,
					account, id, name, p.Avatar)
			}
		}
	}
	for groupID, members := range selected {
		for i, m := range members {
			if p, ok := profiles[m.ID]; ok {
				if p.Avatar != "" {
					members[i].AvatarURL = p.Avatar
				}
				if p.DisplayName != "" || p.ZaloName != "" {
					members[i].Name = display(p)
				}
			}
		}
		raw, err := json.Marshal(members)
		if err != nil {
			continue
		}
		_, _ = s.db.ExecContext(ctx, "INSERT OR REPLACE INTO zalo_group_avatars(account,id,members,member_count) VALUES(?,?,?,?)", account, threadKey(groupID, true), string(raw), counts[groupID])
	}
	s.revision.Add(1)
}

func (s *state) hydrateThread(ctx context.Context, c zcago.API, account, key string) {
	id, typ, ok := parseThread(key)
	if !ok || ctx.Err() != nil {
		return
	}
	cacheKey := account + ":" + key
	if _, loaded := s.hydrated.LoadOrStore(cacheKey, true); loaded {
		return
	}
	success := false
	defer func() {
		if !success {
			s.hydrated.Delete(cacheKey)
		}
	}()
	if typ == model.ThreadTypeGroup {
		info, err := c.GetGroupInfo(ctx, id)
		if err != nil || info == nil {
			return
		}
		g, ok := info.GridInfoMap[id]
		if !ok {
			return
		}
		avatar := g.FullAvatar
		if avatar == "" {
			avatar = g.Avatar
		}
		_, err = s.db.ExecContext(ctx, "UPDATE zalo_threads SET title=?,avatar=? WHERE account=? AND id=?", g.Name, avatar, account, key)
		if err != nil {
			return
		}
		s.syncGroupAvatars(ctx, c, account, info.GridInfoMap)
	} else {
		info, err := c.GetUserInfo(ctx, id)
		if err != nil || info == nil {
			return
		}
		p, ok := info.ChangedProfiles[id]
		if !ok {
			return
		}
		if p.UserId == "" {
			p.UserId = id
		}
		_, err = s.db.ExecContext(ctx, "UPDATE zalo_threads SET title=?,avatar=CASE WHEN ?<>'' THEN ? ELSE avatar END WHERE account=? AND id=?", display(p), p.Avatar, p.Avatar, account, key)
		if err != nil {
			return
		}
	}
	success = true
	s.revision.Add(1)
}
