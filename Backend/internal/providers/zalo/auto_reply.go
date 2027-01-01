package zalo

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/amrakk/zcago/api"
	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

type autoReplyKeywordRule struct {
	ID        string `json:"id"`
	Keyword   string `json:"keyword"`
	MatchMode string `json:"matchMode"`
	ReplyText string `json:"replyText"`
	Enabled   bool   `json:"enabled"`
	Scope     string `json:"scope"`
}
type keywordSettings struct {
	Enabled         bool                   `json:"enabled"`
	IncludeGroups   bool                   `json:"includeGroups"`
	CooldownMinutes int                    `json:"cooldownMinutes"`
	Rules           []autoReplyKeywordRule `json:"rules"`
}

func validateKeywords(v *keywordSettings) bool {
	if v.CooldownMinutes < 5 || v.CooldownMinutes > 1440 || len(v.Rules) > 50 {
		return false
	}
	seen := map[string]bool{}
	for i := range v.Rules {
		r := &v.Rules[i]
		r.Keyword = strings.TrimSpace(r.Keyword)
		r.ReplyText = strings.TrimSpace(r.ReplyText)
		if !validQuickReplyID(r.ID) || seen[r.ID] || r.Keyword == "" || utf8.RuneCountInString(r.Keyword) > 200 || r.ReplyText == "" || utf8.RuneCountInString(r.ReplyText) > 2000 ||
			(r.MatchMode != "contains" && r.MatchMode != "exact" && r.MatchMode != "prefix") || (r.Scope != "all" && r.Scope != "direct" && r.Scope != "group") {
			return false
		}
		seen[r.ID] = true
	}
	return true
}
func keywordMatch(v keywordSettings, group bool, text string) string {
	if !v.Enabled || group && !v.IncludeGroups {
		return ""
	}
	text = strings.ToLower(strings.TrimSpace(text))
	if text == "" {
		return ""
	}
	for _, r := range v.Rules {
		if !r.Enabled || group && r.Scope == "direct" || !group && r.Scope == "group" {
			continue
		}
		kw := strings.ToLower(strings.TrimSpace(r.Keyword))
		if kw == "" {
			continue
		}
		matched := r.MatchMode == "exact" && text == kw || r.MatchMode == "prefix" && strings.HasPrefix(text, kw) || r.MatchMode == "contains" && strings.Contains(text, kw)
		if matched {
			return r.ReplyText
		}
	}
	return ""
}
func (s *state) getKeywordReplies(w http.ResponseWriter, r *http.Request) {
	v, err := loadKeywordSettings(r.Context(), s.db, httpapi.AccountID(r.Context()))
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	httpapi.WriteJSON(w, v)
}

type keywordQuery interface {
	QueryContext(context.Context, string, ...any) (*sql.Rows, error)
	QueryRowContext(context.Context, string, ...any) *sql.Row
}

func loadKeywordSettings(ctx context.Context, db keywordQuery, account string) (keywordSettings, error) {
	v := keywordSettings{CooldownMinutes: 180, Rules: []autoReplyKeywordRule{}}
	var raw string
	err := db.QueryRowContext(ctx, "SELECT settings FROM zalo_keyword_settings WHERE account=?", account).Scan(&raw)
	if err == nil {
		if err = json.Unmarshal([]byte(raw), &v); err != nil {
			return v, err
		}
	} else if !errors.Is(err, sql.ErrNoRows) {
		return v, err
	}
	rows, err := db.QueryContext(ctx, "SELECT id,pattern,match_mode,reply_text,scope,enabled FROM zalo_keyword_rules WHERE account=? ORDER BY id", account)
	if err != nil {
		return v, err
	}
	defer rows.Close()
	v.Rules = []autoReplyKeywordRule{}
	for rows.Next() {
		var rule autoReplyKeywordRule
		if err = rows.Scan(&rule.ID, &rule.Keyword, &rule.MatchMode, &rule.ReplyText, &rule.Scope, &rule.Enabled); err != nil {
			return v, err
		}
		v.Rules = append(v.Rules, rule)
	}
	return v, rows.Err()
}
func (s *state) saveKeywordReplies(w http.ResponseWriter, r *http.Request) {
	var v keywordSettings
	if !decode(w, r, &v) {
		return
	}
	if !validateKeywords(&v) {
		http.Error(w, "Invalid keyword settings", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	tx, err := s.db.BeginTx(r.Context(), nil)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer tx.Rollback()
	raw, _ := json.Marshal(keywordSettings{Enabled: v.Enabled, IncludeGroups: v.IncludeGroups, CooldownMinutes: v.CooldownMinutes})
	_, err = tx.ExecContext(r.Context(), "INSERT INTO zalo_keyword_settings(account,settings) VALUES(?,?) ON CONFLICT(account) DO UPDATE SET settings=excluded.settings", account, string(raw))
	if err == nil {
		_, err = tx.ExecContext(r.Context(), "DELETE FROM zalo_keyword_rules WHERE account=?", account)
	}
	for _, rule := range v.Rules {
		if err != nil {
			break
		}
		_, err = tx.ExecContext(r.Context(), "INSERT INTO zalo_keyword_rules(account,id,pattern,match_mode,reply_text,scope,enabled) VALUES(?,?,?,?,?,?,?)", account, rule.ID, rule.Keyword, rule.MatchMode, rule.ReplyText, rule.Scope, rule.Enabled)
	}
	if err != nil || tx.Commit() != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	httpapi.WriteJSON(w, v)
}

// Reserve before sending. Failed or uncertain sends retain the cooldown and are never retried.
func (s *state) reserveKeywordReply(ctx context.Context, account, thread string, group bool, text string, now int64) string {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return ""
	}
	defer tx.Rollback()
	v, err := loadKeywordSettings(ctx, tx, account)
	if err != nil || v.CooldownMinutes < 5 || v.CooldownMinutes > 1440 {
		return ""
	}
	// Filter to valid rules so a single legacy invalid row cannot disable all auto-replies.
	validRules := make([]autoReplyKeywordRule, 0, len(v.Rules))
	for _, r := range v.Rules {
		r.Keyword = strings.TrimSpace(r.Keyword)
		r.ReplyText = strings.TrimSpace(r.ReplyText)
		if validQuickReplyID(r.ID) && r.Keyword != "" && utf8.RuneCountInString(r.Keyword) <= 200 && r.ReplyText != "" && utf8.RuneCountInString(r.ReplyText) <= 2000 &&
			(r.MatchMode == "contains" || r.MatchMode == "exact" || r.MatchMode == "prefix") && (r.Scope == "all" || r.Scope == "direct" || r.Scope == "group") {
			validRules = append(validRules, r)
		}
	}
	v.Rules = validRules
	reply := keywordMatch(v, group, text)
	if reply == "" {
		return ""
	}
	var last int64
	if tx.QueryRowContext(ctx, "SELECT coalesce((SELECT sent_at FROM zalo_keyword_cooldowns WHERE account=? AND thread=?),0)", account, thread).Scan(&last) != nil || last > 0 && now-last < int64(v.CooldownMinutes)*60000 {
		return ""
	}
	if _, err = tx.ExecContext(ctx, "INSERT INTO zalo_keyword_cooldowns(account,thread,sent_at) VALUES(?,?,?) ON CONFLICT(account,thread) DO UPDATE SET sent_at=excluded.sent_at", account, thread, now); err != nil {
		return ""
	}
	if tx.Commit() != nil {
		return ""
	}
	return reply
}
func (s *state) maybeKeywordReply(account string, m model.Message, group bool) {
	key, v, ok := mapMessage(m, group, account)
	now := time.Now().UnixMilli()
	if !ok || v.Outgoing || v.Recalled || v.Timestamp <= 0 || now-v.Timestamp > 120000 || v.Timestamp-now > 10000 {
		return
	}
	data, ok := messageData(m)
	if !ok || (data.MsgType != "webchat" && data.MsgType != "chat.text" && data.MsgType != "") || data.Content.String == nil || len(v.Attachments) != 0 {
		return
	}
	id, typ, ok := parseThread(key)
	if !ok {
		return
	}
	s.mu.RLock()
	c := s.client
	active := s.account
	s.mu.RUnlock()
	if c == nil || active != account || c.GetOwnID() != account || s.monitorOnly {
		return
	}
	reply := s.reserveKeywordReply(s.ctx, account, key, group, *data.Content.String, now)
	if reply == "" {
		return
	}
	go func() {
		ctx, cancel := context.WithTimeout(s.ctx, 10*time.Second)
		defer cancel()
		s.mu.RLock()
		current := s.client
		s.mu.RUnlock()
		if current == nil || current.GetOwnID() != account {
			return
		}
		result, err := current.SendMessage(ctx, id, typ, api.MessageContent{Msg: reply})
		state := "uncertain"
		if err == nil && result != nil && result.Message != nil && result.Message.MsgID != "" {
			state = "sent"
		}
		_, _ = s.db.ExecContext(ctx, "INSERT INTO zalo_keyword_status(account,attempt_at,state) VALUES(?,?,?) ON CONFLICT(account) DO UPDATE SET attempt_at=excluded.attempt_at,state=excluded.state WHERE excluded.attempt_at>=attempt_at", account, now, state)
	}()
}

func (s *state) keywordReplyStatus(w http.ResponseWriter, r *http.Request) {
	var at int64
	var state string
	err := s.db.QueryRowContext(r.Context(), "SELECT attempt_at,state FROM zalo_keyword_status WHERE account=?", httpapi.AccountID(r.Context())).Scan(&at, &state)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		http.Error(w, "Database unavailable", 500)
		return
	}
	httpapi.WriteJSON(w, map[string]any{"attemptAt": at, "state": state})
}

// Business auto-reply is handled by Zalo even when this app is closed.
type businessReply struct {
	ID         json.RawMessage `json:"id,omitempty"`
	Enable     bool            `json:"enable"`
	Content    string          `json:"content"`
	StartTime  int64           `json:"startTime"`
	EndTime    int64           `json:"endTime"`
	Recurrence []string        `json:"recurrence"`
	Scope      int             `json:"scope"`
	UIDs       []string        `json:"uids"`
}

func validBusinessReply(v businessReply) bool {
	if strings.TrimSpace(v.Content) == "" || utf8.RuneCountInString(v.Content) > 2000 || v.StartTime <= 0 || v.EndTime <= v.StartTime || v.Scope < 0 || v.Scope > 3 || len(v.UIDs) > 50 || v.Scope >= 2 && len(v.UIDs) == 0 || len(v.Recurrence) > 8 {
		return false
	}
	for _, id := range v.UIDs {
		if id == "" || len(id) > 32 || strings.Trim(id, "0123456789") != "" {
			return false
		}
	}
	for _, rule := range v.Recurrence {
		if !strings.HasPrefix(rule, "RRULE:") || len(rule) > 200 {
			return false
		}
	}
	return len(v.ID) == 0 || validBusinessID(v.ID)
}
func validBusinessID(id json.RawMessage) bool {
	var str string
	if json.Unmarshal(id, &str) == nil {
		return str != "" && len(str) < 64 && strings.Trim(str, "0123456789") == ""
	}
	var n int64
	return json.Unmarshal(id, &n) == nil && n > 0
}
func (s *state) businessAutoReply(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	sc, sessionErr := c.GetContext()
	if sessionErr != nil {
		http.Error(w, "Session unavailable", 503)
		return
	}
	var raw json.RawMessage
	var err error
	switch r.Method {
	case "GET":
		raw, err = serviceQueryPostParams(r.Context(), sc, "auto_reply", "/api/autoreply/list", map[string]any{"version": 0, "cliLang": "vi"}, false)
	case "PUT":
		var v businessReply
		if !decode(w, r, &v) {
			return
		}
		if !validBusinessReply(v) {
			http.Error(w, "Invalid auto reply", 400)
			return
		}
		if len(v.Recurrence) == 0 {
			v.Recurrence = []string{"RRULE:FREQ=DAILY;"}
		}
		if v.Scope < 2 {
			v.UIDs = []string{}
		}
		body := map[string]any{"cliLang": "vi", "enable": v.Enable, "content": strings.TrimSpace(v.Content), "startTime": v.StartTime, "endTime": v.EndTime, "recurrence": v.Recurrence, "scope": v.Scope, "uids": v.UIDs}
		path := "/api/autoreply/create"
		if len(v.ID) > 0 {
			body["id"] = v.ID
			path = "/api/autoreply/update"
		}
		_, err = serviceQueryPostParams(r.Context(), sc, "auto_reply", path, body, true)
	case "DELETE":
		id := json.RawMessage(r.PathValue("id"))
		if !validBusinessID(id) {
			b, _ := json.Marshal(r.PathValue("id"))
			id = b
		}
		if !validBusinessID(id) {
			http.Error(w, "Invalid ID", 400)
			return
		}
		_, err = serviceQueryPostParams(r.Context(), sc, "auto_reply", "/api/autoreply/delete", map[string]any{"cliLang": "vi", "id": id}, true)
	default:
		http.Error(w, "Method not allowed", 405)
		return
	}
	if err != nil {
		http.Error(w, "Zalo auto reply unavailable; requires Zalo Business", 502)
		return
	}
	if r.Method != "GET" {
		raw, err = serviceQueryPostParams(r.Context(), sc, "auto_reply", "/api/autoreply/list", map[string]any{"version": 0, "cliLang": "vi"}, false)
	}
	if err != nil || !json.Valid(raw) {
		http.Error(w, "Could not refresh auto replies", 502)
		return
	}
	httpapi.WriteJSON(w, raw)
}
