package zalo

import (
	"context"
	"net/http"
	"strings"
	"unicode/utf8"
	"time"

	"github.com/amrakk/zcago/api"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

type keywordRule struct {
	ID        string `json:"id"`
	Pattern   string `json:"pattern"`
	MatchMode string `json:"matchMode"` // contains | exact | prefix
	ReplyText string `json:"replyText"`
	Scope     string `json:"scope"` // all | direct | group
	Enabled   bool   `json:"enabled"`
}

func (s *state) listKeywordRules(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	rows, err := s.db.QueryContext(r.Context(), "SELECT id, pattern, match_mode, reply_text, scope, enabled FROM zalo_keyword_rules WHERE account=? ORDER BY id", account)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	out := []keywordRule{}
	for rows.Next() {
		var rule keywordRule
		if rows.Scan(&rule.ID, &rule.Pattern, &rule.MatchMode, &rule.ReplyText, &rule.Scope, &rule.Enabled) == nil {
			out = append(out, rule)
		}
	}
	httpapi.WriteJSON(w, out)
}

func (s *state) saveKeywordRule(w http.ResponseWriter, r *http.Request) {
	var in keywordRule
	if !decode(w, r, &in) {
		return
	}
	in.Pattern = strings.TrimSpace(in.Pattern)
	in.ReplyText = strings.TrimSpace(in.ReplyText)
	if in.Pattern == "" || utf8.RuneCountInString(in.Pattern) > 200 || in.ReplyText == "" || utf8.RuneCountInString(in.ReplyText) > 2000 {
		http.Error(w, "Pattern and reply text required", 400)
		return
	}
	if in.ID == "" {
		in.ID = randomID()
	} else if !validQuickReplyID(in.ID) {
		http.Error(w, "Invalid rule ID", 400)
		return
	}
	if in.MatchMode == "" {
		in.MatchMode = "contains"
	} else if in.MatchMode != "contains" && in.MatchMode != "exact" && in.MatchMode != "prefix" {
		http.Error(w, "Invalid match mode", 400)
		return
	}
	if in.Scope == "" {
		in.Scope = "direct"
	} else if in.Scope != "all" && in.Scope != "direct" && in.Scope != "group" {
		http.Error(w, "Invalid scope", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	var count int
	if err := s.db.QueryRowContext(r.Context(), "SELECT count(*) FROM zalo_keyword_rules WHERE account=? AND id<>?", account, in.ID).Scan(&count); err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	if count >= 50 {
		http.Error(w, "Too many keyword rules", 400)
		return
	}
	_, err := s.db.ExecContext(r.Context(), `INSERT INTO zalo_keyword_rules(account,id,pattern,match_mode,reply_text,scope,enabled) VALUES(?,?,?,?,?,?,?)
 ON CONFLICT(account,id) DO UPDATE SET pattern=excluded.pattern, match_mode=excluded.match_mode, reply_text=excluded.reply_text, scope=excluded.scope, enabled=excluded.enabled`,
		account, in.ID, in.Pattern, in.MatchMode, in.ReplyText, in.Scope, in.Enabled)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	httpapi.WriteJSON(w, in)
}

func (s *state) deleteKeywordRule(w http.ResponseWriter, r *http.Request) {
	id := strings.TrimSpace(r.PathValue("ruleID"))
	if id == "" {
		http.Error(w, "Invalid rule ID", 400)
		return
	}
	_, err := s.db.ExecContext(r.Context(), "DELETE FROM zalo_keyword_rules WHERE account=? AND id=?", httpapi.AccountID(r.Context()), id)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	httpapi.WriteJSON(w, map[string]string{"state": "deleted"})
}

// --- Local Scheduled Messages ---

type scheduledMsg struct {
	ID     string `json:"id"`
	Thread string `json:"threadID"`
	Body   string `json:"body"`
	SendAt int64  `json:"sendAt"`
	State  string `json:"state"`
	Error  string `json:"error,omitempty"`
}

func (s *state) listScheduledMessages(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	rows, err := s.db.QueryContext(r.Context(), "SELECT id, thread, body, send_at, state, error FROM zalo_scheduled_messages WHERE account=? ORDER BY send_at ASC", account)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	out := []scheduledMsg{}
	for rows.Next() {
		var m scheduledMsg
		if rows.Scan(&m.ID, &m.Thread, &m.Body, &m.SendAt, &m.State, &m.Error) == nil {
			out = append(out, m)
		}
	}
	httpapi.WriteJSON(w, out)
}

func (s *state) createScheduledMessage(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Thread string `json:"threadID"`
		Body   string `json:"body"`
		SendAt int64  `json:"sendAt"`
	}
	if !decode(w, r, &in) {
		return
	}
	if _, _, ok := parseThread(in.Thread); !ok || strings.TrimSpace(in.Body) == "" || in.SendAt <= time.Now().UnixMilli() {
		http.Error(w, "Invalid scheduled message", 400)
		return
	}
	id := randomID()
	account := httpapi.AccountID(r.Context())
	_, err := s.db.ExecContext(r.Context(), "INSERT INTO zalo_scheduled_messages(account,id,thread,body,send_at,state) VALUES(?,?,?,?,?,'pending')", account, id, in.Thread, in.Body, in.SendAt)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	httpapi.WriteJSON(w, scheduledMsg{ID: id, Thread: in.Thread, Body: in.Body, SendAt: in.SendAt, State: "pending"})
}

func (s *state) deleteScheduledMessage(w http.ResponseWriter, r *http.Request) {
	id := strings.TrimSpace(r.PathValue("schedID"))
	if id == "" {
		http.Error(w, "Invalid ID", 400)
		return
	}
	_, err := s.db.ExecContext(r.Context(), "DELETE FROM zalo_scheduled_messages WHERE account=? AND id=? AND state='pending'", httpapi.AccountID(r.Context()), id)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	httpapi.WriteJSON(w, map[string]string{"state": "deleted"})
}

// runScheduler delivers due scheduled messages when the session is online.
func (s *state) runScheduler(ctx context.Context, account string) {
	ticker := time.NewTicker(15 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			s.deliverDueScheduled(ctx, account)
		}
	}
}

func (s *state) deliverDueScheduled(ctx context.Context, account string) {
	s.mu.RLock()
	c := s.client
	online := s.connection == "online"
	s.mu.RUnlock()
	if c == nil || !online || c.GetOwnID() != account {
		return
	}
	now := time.Now().UnixMilli()
	rows, err := s.db.QueryContext(ctx, "SELECT id, thread, body FROM zalo_scheduled_messages WHERE account=? AND state='pending' AND send_at<=? LIMIT 10", account, now)
	if err != nil {
		return
	}
	var due []scheduledMsg
	for rows.Next() {
		var m scheduledMsg
		if rows.Scan(&m.ID, &m.Thread, &m.Body) == nil {
			due = append(due, m)
		}
	}
	rows.Close()
	for _, m := range due {
		threadID, typ, ok := parseThread(m.Thread)
		if !ok {
			_, _ = s.db.ExecContext(ctx, "UPDATE zalo_scheduled_messages SET state='failed', error='invalid thread' WHERE account=? AND id=?", account, m.ID)
			continue
		}
		_, sendErr := c.SendMessage(ctx, threadID, typ, api.MessageContent{Msg: m.Body})
		if sendErr != nil {
			_, _ = s.db.ExecContext(ctx, "UPDATE zalo_scheduled_messages SET state='failed', error='send failed' WHERE account=? AND id=?", account, m.ID)
		} else {
			_, _ = s.db.ExecContext(ctx, "UPDATE zalo_scheduled_messages SET state='sent', error='' WHERE account=? AND id=?", account, m.ID)
			s.revision.Add(1)
		}
	}
}
