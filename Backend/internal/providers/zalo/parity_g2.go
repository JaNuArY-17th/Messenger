package zalo

import (
	"encoding/json"
	"net/http"
	"strings"

	"github.com/amrakk/zcago/api"
	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

func (s *state) setThreadUnread(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	id, typ, ok := parseThread(key)
	var in struct {
		Unread bool `json:"unread"`
	}
	if !decode(w, r, &in) || !ok {
		http.Error(w, "Invalid request", 400)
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
	if in.Unread {
		_, err = c.AddUnreadMark(r.Context(), id, typ)
	} else {
		_, err = c.RemoveUnreadMark(r.Context(), id, typ)
	}
	if err != nil {
		http.Error(w, "Failed to update unread mark", 502)
		return
	}
	if s.db != nil {
		u := 0
		if in.Unread {
			u = 1
		}
		_, _ = s.db.ExecContext(r.Context(), "UPDATE zalo_threads SET unread=? WHERE account=? AND id=?", u, account, key)
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{"state": "ok", "unread": in.Unread})
}

func (s *state) deleteThread(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	id, typ, ok := parseThread(key)
	if !ok {
		http.Error(w, "Invalid thread", 400)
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
	var lastMsgID, senderID string
	if s.db != nil {
		_ = s.db.QueryRowContext(r.Context(), "SELECT id, sender FROM zalo_messages WHERE account=? AND thread=? ORDER BY ts DESC, id DESC LIMIT 1", account, key).Scan(&lastMsgID, &senderID)
	}
	anchor := api.DeleteChatLastMessage{OwnerID: senderID, GlobalMsgID: lastMsgID, CliMsgID: lastMsgID}
	if lastMsgID != "" {
		if ref, err := s.messageWireRef(r.Context(), account, key, lastMsgID); err == nil {
			if ref.MsgID != "" {
				anchor.GlobalMsgID = ref.MsgID
			}
			if ref.CliMsgID != "" {
				anchor.CliMsgID = ref.CliMsgID
			}
		}
	}
	if _, err := c.DeleteChat(r.Context(), id, typ, anchor); err != nil {
		http.Error(w, "Failed to delete conversation", 502)
		return
	}
	if s.db != nil {
		if tx, txErr := s.db.BeginTx(r.Context(), nil); txErr == nil {
			for _, q := range []string{
				"DELETE FROM zalo_messages WHERE account=? AND thread=?",
				"DELETE FROM zalo_message_media WHERE account=? AND thread=?",
				"DELETE FROM zalo_messages_fts WHERE account=? AND thread=?",
				"DELETE FROM zalo_message_meta WHERE account=? AND thread=?",
				"DELETE FROM zalo_message_replies WHERE account=? AND thread=?",
				"DELETE FROM zalo_message_reactions WHERE account=? AND thread=?",
				"DELETE FROM zalo_message_flags WHERE account=? AND thread=?",
				"DELETE FROM zalo_read_receipts WHERE account=? AND thread=?",
				"DELETE FROM zalo_rich_source WHERE account=? AND thread=?",
				"DELETE FROM zalo_thread_categories WHERE account=? AND thread=?",
			} {
				_, _ = tx.ExecContext(r.Context(), q, account, key)
			}
			for _, q := range []string{
				"DELETE FROM zalo_flags WHERE account=? AND id=?",
				"DELETE FROM zalo_thread_prefs WHERE account=? AND id=?",
				"DELETE FROM zalo_threads WHERE account=? AND id=?",
			} {
				_, _ = tx.ExecContext(r.Context(), q, account, key)
			}
			_ = tx.Commit()
		}
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "deleted"})
}

func (s *state) friendOnlineStatus(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	resp, err := c.GetFriendOnlineStatus(r.Context())
	if err != nil {
		http.Error(w, "Failed to load online status", 502)
		return
	}
	httpapi.WriteJSON(w, resp)
}

func (s *state) groupLink(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	id, typ, ok := parseThread(key)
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
	switch r.Method {
	case http.MethodGet:
		resp, err := c.GetGroupLinkDetail(r.Context(), id)
		if err != nil {
			http.Error(w, "Failed to load group link", 502)
			return
		}
		httpapi.WriteJSON(w, resp)
	case http.MethodPost:
		resp, err := c.EnableGroupLink(r.Context(), id)
		if err != nil {
			http.Error(w, "Failed to enable group link", 502)
			return
		}
		httpapi.WriteJSON(w, resp)
	case http.MethodDelete:
		resp, err := c.DisableGroupLink(r.Context(), id)
		if err != nil {
			http.Error(w, "Failed to disable group link", 502)
			return
		}
		httpapi.WriteJSON(w, resp)
	}
}

func (s *state) groupPendingMembers(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	id, typ, ok := parseThread(key)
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
	resp, err := c.GetGroupPendingJoinRequests(r.Context(), id)
	if err != nil {
		http.Error(w, "Failed to load pending requests", 502)
		return
	}
	httpapi.WriteJSON(w, resp)
}

func (s *state) createGroupNote(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	id, typ, ok := parseThread(key)
	if !ok || typ != model.ThreadTypeGroup {
		http.Error(w, "Invalid group", 400)
		return
	}
	var in struct {
		Title  string `json:"title"`
		PinAct bool   `json:"pin"`
	}
	if !decode(w, r, &in) || strings.TrimSpace(in.Title) == "" {
		http.Error(w, "Invalid note", 400)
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
	resp, err := c.CreateNote(r.Context(), id, api.CreateNoteOptions{Title: strings.TrimSpace(in.Title), PinAct: in.PinAct})
	if err != nil {
		http.Error(w, "Failed to create note", 502)
		return
	}
	httpapi.WriteJSON(w, resp)
}

func (s *state) writeCachedMembersFallback(w http.ResponseWriter, r *http.Request, account, key string) {
	type memberOut struct {
		CanEdit   bool   `json:"canEditNickname"`
		Partial   bool   `json:"partial"`
		ContactID string `json:"contactID"`
		Name      string `json:"name"`
		Nickname  string `json:"nickname"`
		AvatarURL string `json:"avatarURL"`
		IsAdmin   *bool  `json:"isAdmin,omitempty"`
		IsSelf    bool   `json:"isSelf"`
	}
	byID := make(map[string]memberOut)
	if s.db != nil {
		var raw string
		if s.db.QueryRowContext(r.Context(), "SELECT members FROM zalo_group_avatars WHERE account=? AND id=?", account, key).Scan(&raw) == nil && raw != "" {
			var cached []avatarMember
			if json.Unmarshal([]byte(raw), &cached) == nil {
				for _, m := range cached {
					if m.ID == "" {
						continue
					}
					name := m.Name
					if name == "" {
						name = m.ID
					}
					byID[m.ID] = memberOut{
						ContactID: m.ID,
						Name:      name,
						AvatarURL: m.AvatarURL,
						IsSelf:    m.ID == account,
					}
				}
			}
		}
		if rows, err := s.db.QueryContext(r.Context(), `SELECT DISTINCT m.sender, COALESCE(NULLIF(c.title,''), NULLIF(m.name,''), m.sender), COALESCE(c.avatar,'')
			FROM zalo_messages m LEFT JOIN zalo_contacts c ON c.account=m.account AND c.id=m.sender
			WHERE m.account=? AND m.thread=? AND m.sender<>'' AND m.sender<>'0' LIMIT 60`, account, key); err == nil {
			defer rows.Close()
			for rows.Next() {
				var sid, name, av string
				if rows.Scan(&sid, &name, &av) == nil && sid != "" {
					if _, exists := byID[sid]; !exists {
						byID[sid] = memberOut{
							ContactID: sid,
							Name:      name,
							AvatarURL: av,
							IsSelf:    sid == account,
						}
					}
				}
			}
		}
	}
	out := make([]memberOut, 0, len(byID))
	for _, m := range byID {
		out = append(out, m)
	}
	httpapi.WriteJSON(w, out)
}
