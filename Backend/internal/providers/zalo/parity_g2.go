package zalo

import (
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
		_, _ = s.db.ExecContext(r.Context(), "DELETE FROM zalo_messages WHERE account=? AND thread=?", account, key)
		_, _ = s.db.ExecContext(r.Context(), "DELETE FROM zalo_message_media WHERE account=? AND thread=?", account, key)
		_, _ = s.db.ExecContext(r.Context(), "DELETE FROM zalo_threads WHERE account=? AND id=?", account, key)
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
