package zalo

import (
	"database/sql"
	"net/http"
	"strconv"
	"strings"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func (s *state) assistantSettings(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	if account == "" {
		http.Error(w, "Account required", 401)
		return
	}
	if r.Method == "PUT" {
		var in struct {
			Enabled bool     `json:"enabled"`
			Threads []string `json:"threads"`
		}
		if !decode(w, r, &in) {
			return
		}
		if len(in.Threads) > 500 {
			http.Error(w, "Too many threads", 400)
			return
		}
		for _, id := range in.Threads {
			if _, _, ok := parseThread(id); !ok {
				http.Error(w, "Invalid thread", 400)
				return
			}
		}
		tx, err := s.db.BeginTx(r.Context(), nil)
		if err != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
		defer tx.Rollback()
		if _, err = tx.ExecContext(r.Context(), "INSERT OR REPLACE INTO zalo_assistant_settings VALUES(?,?)", account, in.Enabled); err == nil {
			_, err = tx.ExecContext(r.Context(), "DELETE FROM zalo_assistant_threads WHERE account=?", account)
		}
		for _, id := range in.Threads {
			if err != nil {
				break
			}
			_, err = tx.ExecContext(r.Context(), "INSERT OR IGNORE INTO zalo_assistant_threads VALUES(?,?)", account, id)
		}
		if err != nil || tx.Commit() != nil {
			http.Error(w, "Could not save settings", 500)
			return
		}
	}
	enabled := false
	err := s.db.QueryRowContext(r.Context(), "SELECT enabled FROM zalo_assistant_settings WHERE account=?", account).Scan(&enabled)
	if err != nil && err != sql.ErrNoRows {
		http.Error(w, "Database unavailable", 500)
		return
	}
	rows, err := s.db.QueryContext(r.Context(), "SELECT thread FROM zalo_assistant_threads WHERE account=? ORDER BY thread", account)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	ids := []string{}
	for rows.Next() {
		var id string
		if rows.Scan(&id) == nil {
			ids = append(ids, id)
		}
	}
	httpapi.WriteJSON(w, map[string]any{"enabled": enabled, "threads": ids})
}

// The assistant never receives session credentials or access to write routes.
func (s *state) assistantRead(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	var enabled bool
	if account == "" || s.db.QueryRowContext(r.Context(), "SELECT enabled FROM zalo_assistant_settings WHERE account=?", account).Scan(&enabled) != nil || !enabled {
		http.Error(w, "Assistant sharing disabled", 403)
		return
	}
	thread := r.URL.Query().Get("thread")
	if thread == "" {
		rows, err := s.db.QueryContext(r.Context(), `SELECT t.id,t.title FROM zalo_threads t JOIN zalo_assistant_threads a ON a.account=t.account AND a.thread=t.id WHERE t.account=? ORDER BY t.updated DESC`, account)
		if err != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
		defer rows.Close()
		items := []map[string]string{}
		for rows.Next() {
			var id, title string
			if rows.Scan(&id, &title) == nil {
				items = append(items, map[string]string{"id": id, "title": title})
			}
		}
		httpapi.WriteJSON(w, map[string]any{"threads": items})
		return
	}
	var allowed bool
	if s.db.QueryRowContext(r.Context(), "SELECT EXISTS(SELECT 1 FROM zalo_assistant_threads WHERE account=? AND thread=?)", account, thread).Scan(&allowed) != nil || !allowed {
		http.Error(w, "Thread not shared", 403)
		return
	}
	q := strings.TrimSpace(r.URL.Query().Get("query"))
	start, _ := strconv.ParseInt(r.URL.Query().Get("start"), 10, 64)
	end, _ := strconv.ParseInt(r.URL.Query().Get("end"), 10, 64)
	rows, err := s.db.QueryContext(r.Context(), `SELECT id,name,body,ts FROM zalo_messages WHERE account=? AND thread=?
		AND coalesce(recalled,0)=0 AND body<>'' AND (?='' OR instr(lower(body),lower(?))>0)
		AND (?=0 OR ts>=?) AND (?=0 OR ts<=?) ORDER BY ts DESC LIMIT 200`, account, thread, q, q, start, start, end, end)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	items := []map[string]any{}
	for rows.Next() {
		var id, name, body string
		var ts int64
		if rows.Scan(&id, &name, &body, &ts) == nil {
			items = append(items, map[string]any{"id": id, "sender": name, "body": body, "timestamp": ts})
		}
	}
	httpapi.WriteJSON(w, map[string]any{"messages": items})
}
