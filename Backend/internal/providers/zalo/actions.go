package zalo

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/amrakk/zcago/api"
	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/domain"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

const recalledMessageText = "Tin nhắn đã được thu hồi"

func (s *state) markMessageRecalled(ctx context.Context, account, key, msgID string) error {
	if msgID == "" {
		return nil
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	res, err := tx.ExecContext(ctx, "UPDATE zalo_messages SET body=?, recalled=1 WHERE account=? AND thread=? AND id=?", recalledMessageText, account, key, msgID)
	if err != nil {
		return err
	}
	n, _ := res.RowsAffected()
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_rich_source WHERE account=? AND thread=? AND id=?", account, key, msgID)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_messages_fts WHERE account=? AND thread=? AND id=?", account, key, msgID)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_message_media WHERE account=? AND thread=? AND message=?", account, key, msgID)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_message_replies WHERE account=? AND thread=? AND message=?", account, key, msgID)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_message_reactions WHERE account=? AND thread=? AND message=?", account, key, msgID)
	// Update thread snippet if the recalled message is the latest one.
	var latestID string
	if tx.QueryRowContext(ctx, "SELECT id FROM zalo_messages WHERE account=? AND thread=? ORDER BY ts DESC, id DESC LIMIT 1", account, key).Scan(&latestID) == nil && latestID == msgID {
		_, _ = tx.ExecContext(ctx, "UPDATE zalo_threads SET snippet=? WHERE account=? AND id=?", recalledMessageText, account, key)
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	if n > 0 {
		s.revision.Add(1)
	}
	return nil
}

func (s *state) unsendMessage(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	threadID, typ, ok := parseThread(key)
	var in struct {
		MessageID string `json:"messageID"`
	}
	if !decode(w, r, &in) {
		return
	}
	if !ok || in.MessageID == "" || len(in.MessageID) > 128 {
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
	ref, err := s.messageWireRef(r.Context(), account, key, in.MessageID)
	if err != nil {
		http.Error(w, "Message metadata unavailable", 409)
		return
	}
	cliID := ref.CliMsgID
	if cliID == "" {
		cliID = ref.MsgID
	}
	if _, err := c.UndoMessage(r.Context(), threadID, typ, api.UndoMessageData{MsgID: ref.MsgID, CliMsgID: cliID}); err != nil {
		http.Error(w, "Recall failed", 502)
		return
	}
	if err := s.markMessageRecalled(r.Context(), account, key, in.MessageID); err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	httpapi.WriteJSON(w, map[string]string{"state": "recalled"})
}

func (s *state) deleteMessageForMe(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	threadID, typ, ok := parseThread(key)
	var in struct {
		MessageID string `json:"messageID"`
	}
	if !decode(w, r, &in) {
		return
	}
	if !ok || in.MessageID == "" || len(in.MessageID) > 128 {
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
	ref, err := s.messageWireRef(r.Context(), account, key, in.MessageID)
	if err != nil {
		http.Error(w, "Message metadata unavailable", 409)
		return
	}
	cliID := ref.CliMsgID
	if cliID == "" {
		cliID = ref.MsgID
	}
	uidFrom := ref.UIDFrom
	if uidFrom == "" {
		uidFrom = account
	}
	dest := api.DeleteMessageDestination{
		ThreadID: threadID,
		Type:     typ,
		Data:     api.DeleteMessageData{MsgID: ref.MsgID, CliMsgID: cliID, UIDFrom: uidFrom},
	}
	if _, err := c.DeleteMessage(r.Context(), dest, true); err != nil {
		http.Error(w, "Delete failed", 502)
		return
	}
	dbCtx, dbCancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer dbCancel()
	tx, err := s.db.BeginTx(dbCtx, nil)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer tx.Rollback()
	for _, stmt := range []struct {
		query string
		args  []any
	}{
		{"DELETE FROM zalo_messages WHERE account=? AND thread=? AND id=?", []any{account, key, in.MessageID}},
		{"DELETE FROM zalo_rich_source WHERE account=? AND thread=? AND id=?", []any{account, key, in.MessageID}},
		{"DELETE FROM zalo_messages_fts WHERE account=? AND thread=? AND id=?", []any{account, key, in.MessageID}},
		{"DELETE FROM zalo_message_meta WHERE account=? AND thread=? AND message=?", []any{account, key, in.MessageID}},
		{"DELETE FROM zalo_message_media WHERE account=? AND thread=? AND message=?", []any{account, key, in.MessageID}},
		{"DELETE FROM zalo_message_replies WHERE account=? AND thread=? AND message=?", []any{account, key, in.MessageID}},
		{"DELETE FROM zalo_message_reactions WHERE account=? AND thread=? AND message=?", []any{account, key, in.MessageID}},
	} {
		if _, err := tx.ExecContext(dbCtx, stmt.query, stmt.args...); err != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
	}
	var body, media string
	var ts int64
	if err := tx.QueryRowContext(dbCtx, "SELECT m.body, m.ts, COALESCE(v.attachments,'') FROM zalo_messages m LEFT JOIN zalo_message_media v ON v.account=m.account AND v.thread=m.thread AND v.message=m.id WHERE m.account=? AND m.thread=? ORDER BY m.ts DESC, m.id DESC LIMIT 1", account, key).Scan(&body, &ts, &media); err == nil {
		attKind, attName := "", ""
		if media != "" && media != "[]" {
			var atts []attachment
			if json.Unmarshal([]byte(media), &atts) == nil && len(atts) > 0 {
				attKind, attName = atts[0].Kind, atts[0].Title
			}
		}
		if preview, _, _ := domain.InferMessagePreview(body, attKind, attName); preview != "" {
			body = preview
		} else if body == "" {
			body = "Attachment"
		}
		if _, err := tx.ExecContext(dbCtx, "UPDATE zalo_threads SET snippet=?, updated=? WHERE account=? AND id=?", body, ts, account, key); err != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
	} else if errors.Is(err, sql.ErrNoRows) {
		if _, err := tx.ExecContext(dbCtx, "UPDATE zalo_threads SET snippet='' WHERE account=? AND id=?", account, key); err != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
	}
	if err := tx.Commit(); err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "deleted"})
}

func (s *state) sendTyping(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	threadID, typ, ok := parseThread(key)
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
	_, err := c.SendTypingEvent(r.Context(), threadID, typ, model.DestTypeUser)
	if err != nil {
		http.Error(w, "Typing event failed", 502)
		return
	}
	httpapi.WriteJSON(w, map[string]string{"state": "sent"})
}

const typingTTL = 6 * time.Second

func (s *state) recordTyping(threadKey, uid string) {
	if threadKey == "" || uid == "" {
		return
	}
	now := time.Now()
	s.mu.Lock()
	if s.typing == nil {
		s.typing = make(map[string]map[string]time.Time)
	}
	if s.typing[threadKey] == nil {
		s.typing[threadKey] = make(map[string]time.Time)
	}
	s.typing[threadKey][uid] = now.Add(typingTTL)
	s.mu.Unlock()
	s.revision.Add(1)
}

func (s *state) clearTyping(threadKey, uid string) {
	s.mu.Lock()
	if m, ok := s.typing[threadKey]; ok {
		delete(m, uid)
		if len(m) == 0 {
			delete(s.typing, threadKey)
		}
	}
	s.mu.Unlock()
}

func (s *state) activeTyping(threadKey string) []string {
	now := time.Now()
	s.mu.Lock()
	defer s.mu.Unlock()
	m := s.typing[threadKey]
	if len(m) == 0 {
		return nil
	}
	out := make([]string, 0, len(m))
	for uid, exp := range m {
		if now.After(exp) {
			delete(m, uid)
			continue
		}
		out = append(out, uid)
	}
	if len(m) == 0 {
		delete(s.typing, threadKey)
	}
	sort.Strings(out)
	return out
}

func (s *state) handleTypingEvent(account string, t model.Typing) {
	if t == nil || t.IsSelf() {
		return
	}
	switch v := t.(type) {
	case model.UserTyping:
		if v.Data.UID == "" || v.Data.UID == account {
			return
		}
		s.recordTyping(threadKey(v.Data.UID, false), v.Data.UID)
	case model.GroupTyping:
		if v.Data.GID == "" || v.Data.UID == "" || v.Data.UID == account {
			return
		}
		s.recordTyping(threadKey(strings.TrimPrefix(strings.TrimPrefix(v.Data.GID, "g-"), "g"), true), v.Data.UID)
	}
}

func (s *state) handleUndoEvent(account string, u model.Undo) {
	key := threadKey(strings.TrimPrefix(strings.TrimPrefix(u.ThreadID, "g-"), "g"), u.IsGroup)
	if _, _, ok := parseThread(key); !ok {
		return
	}
	msgID := u.Data.MsgID
	if u.Data.Content.GlobalMsgID > 0 {
		msgID = strconv.FormatInt(u.Data.Content.GlobalMsgID, 10)
	}
	if msgID == "" {
		return
	}
	_ = s.markMessageRecalled(s.ctx, account, key, msgID)
}
