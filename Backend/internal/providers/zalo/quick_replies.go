package zalo

import (
	"net/http"
	"strings"
	"unicode"
	"unicode/utf8"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

type localQuickReply struct {
	ID       string `json:"id"`
	Shortcut string `json:"shortcut"`
	Text     string `json:"text"`
}

func validQuickReplyID(id string) bool {
	if id == "" || len(id) > 100 {
		return false
	}
	for _, c := range id {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_') {
			return false
		}
	}
	return true
}

func (s *state) listLocalQuickReplies(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	rows, err := s.db.QueryContext(r.Context(), "SELECT id,shortcut,text FROM zalo_quick_replies WHERE account=? ORDER BY shortcut,id", account)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	out := []localQuickReply{}
	for rows.Next() {
		var item localQuickReply
		if err = rows.Scan(&item.ID, &item.Shortcut, &item.Text); err != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
		out = append(out, item)
	}
	if rows.Err() != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	httpapi.WriteJSON(w, out)
}

func (s *state) saveLocalQuickReply(w http.ResponseWriter, r *http.Request) {
	var item localQuickReply
	if !decode(w, r, &item) {
		return
	}
	item.Shortcut = strings.TrimPrefix(strings.TrimSpace(item.Shortcut), "/")
	item.Text = strings.TrimSpace(item.Text)
	if !validQuickReplyID(item.ID) || item.Shortcut == "" || utf8.RuneCountInString(item.Shortcut) > 64 ||
		strings.ContainsFunc(item.Shortcut, unicode.IsSpace) || strings.Contains(item.Shortcut, "/") ||
		item.Text == "" || utf8.RuneCountInString(item.Text) > 20000 {
		http.Error(w, "Invalid quick reply", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	tx, err := s.db.BeginTx(r.Context(), nil)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer tx.Rollback()
	var exists, duplicate, count int
	if tx.QueryRowContext(r.Context(), "SELECT count(*) FROM zalo_quick_replies WHERE account=? AND id=?", account, item.ID).Scan(&exists) != nil ||
		tx.QueryRowContext(r.Context(), "SELECT count(*) FROM zalo_quick_replies WHERE account=? AND shortcut=? AND id<>?", account, item.Shortcut, item.ID).Scan(&duplicate) != nil ||
		tx.QueryRowContext(r.Context(), "SELECT count(*) FROM zalo_quick_replies WHERE account=?", account).Scan(&count) != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	if duplicate > 0 || exists == 0 && count >= 500 {
		http.Error(w, "Shortcut already exists or limit reached", 409)
		return
	}
	_, err = tx.ExecContext(r.Context(), `INSERT INTO zalo_quick_replies(account,id,shortcut,text) VALUES(?,?,?,?)
        ON CONFLICT(account,id) DO UPDATE SET shortcut=excluded.shortcut,text=excluded.text`, account, item.ID, item.Shortcut, item.Text)
	if err != nil || tx.Commit() != nil {
		http.Error(w, "Could not save quick reply", 500)
		return
	}
	httpapi.WriteJSON(w, item)
}

func (s *state) deleteLocalQuickReply(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !validQuickReplyID(id) {
		http.Error(w, "Invalid quick reply", 400)
		return
	}
	res, err := s.db.ExecContext(r.Context(), "DELETE FROM zalo_quick_replies WHERE account=? AND id=?", httpapi.AccountID(r.Context()), id)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	if n, _ := res.RowsAffected(); n == 0 {
		http.Error(w, "Quick reply not found", 404)
		return
	}
	httpapi.WriteJSON(w, map[string]string{"state": "deleted"})
}
