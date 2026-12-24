package zalo

import (
	"net/http"
	"strings"
	"time"
	"unicode/utf8"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

type localReminder struct {
	ID        string `json:"id"`
	ThreadID  string `json:"threadID"`
	Title     string `json:"title"`
	RemindAt  int64  `json:"remindAt"`
	Completed bool   `json:"completed"`
}

func (s *state) listLocalReminders(w http.ResponseWriter, r *http.Request) {
	thread := r.PathValue("id")
	if _, _, ok := parseThread(thread); thread != "" && !ok {
		http.Error(w, "Invalid thread", 400)
		return
	}
	query := "SELECT id,thread,title,remind_at,completed FROM zalo_local_reminders WHERE account=?"
	args := []any{httpapi.AccountID(r.Context())}
	if thread != "" {
		query += " AND thread=?"
		args = append(args, thread)
	}
	rows, err := s.db.QueryContext(r.Context(), query+" ORDER BY remind_at,id", args...)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	out := []localReminder{}
	for rows.Next() {
		var item localReminder
		if err = rows.Scan(&item.ID, &item.ThreadID, &item.Title, &item.RemindAt, &item.Completed); err != nil {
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

func (s *state) saveLocalReminder(w http.ResponseWriter, r *http.Request) {
	var item localReminder
	if !decode(w, r, &item) {
		return
	}
	item.Title = strings.TrimSpace(item.Title)
	_, _, validThread := parseThread(item.ThreadID)
	if !validQuickReplyID(item.ID) || !validThread || item.Title == "" || utf8.RuneCountInString(item.Title) > 2000 || item.RemindAt <= 0 {
		http.Error(w, "Invalid reminder", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	tx, err := s.db.BeginTx(r.Context(), nil)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer tx.Rollback()
	var threadExists, exists, count int
	if tx.QueryRowContext(r.Context(), "SELECT count(*) FROM zalo_threads WHERE account=? AND id=?", account, item.ThreadID).Scan(&threadExists) != nil ||
		tx.QueryRowContext(r.Context(), "SELECT count(*) FROM zalo_local_reminders WHERE account=? AND id=? AND thread=?", account, item.ID, item.ThreadID).Scan(&exists) != nil ||
		tx.QueryRowContext(r.Context(), "SELECT count(*) FROM zalo_local_reminders WHERE account=?", account).Scan(&count) != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	if threadExists == 0 {
		http.Error(w, "Thread not found", 404)
		return
	}
	if exists == 0 && !item.Completed && item.RemindAt <= time.Now().UnixMilli() {
		http.Error(w, "Reminder must be in the future", 400)
		return
	}
	if exists == 0 && count >= 1000 {
		http.Error(w, "Reminder limit reached", 409)
		return
	}
	_, err = tx.ExecContext(r.Context(), `INSERT INTO zalo_local_reminders(account,id,thread,title,remind_at,completed) VALUES(?,?,?,?,?,?)
        ON CONFLICT(account,id) DO UPDATE SET title=excluded.title,remind_at=excluded.remind_at,completed=excluded.completed
        WHERE thread=excluded.thread`, account, item.ID, item.ThreadID, item.Title, item.RemindAt, item.Completed)
	if err != nil || tx.Commit() != nil {
		http.Error(w, "Could not save reminder", 500)
		return
	}
	// Confirm the ID was not already assigned to another conversation.
	var owner string
	if s.db.QueryRowContext(r.Context(), "SELECT thread FROM zalo_local_reminders WHERE account=? AND id=?", account, item.ID).Scan(&owner) != nil || owner != item.ThreadID {
		http.Error(w, "Reminder belongs to another thread", 409)
		return
	}
	httpapi.WriteJSON(w, item)
}

func (s *state) deleteLocalReminder(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("reminderID")
	thread := r.PathValue("id")
	if !validQuickReplyID(id) {
		http.Error(w, "Invalid reminder", 400)
		return
	}
	res, err := s.db.ExecContext(r.Context(), "DELETE FROM zalo_local_reminders WHERE account=? AND thread=? AND id=?", httpapi.AccountID(r.Context()), thread, id)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	if n, _ := res.RowsAffected(); n == 0 {
		http.Error(w, "Reminder not found", 404)
		return
	}
	httpapi.WriteJSON(w, map[string]string{"state": "deleted"})
}
