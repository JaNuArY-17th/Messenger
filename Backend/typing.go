package main

import (
	"database/sql"
	"net/http"
	"time"
)

func registerTypingRoute(mux *http.ServeMux, db *sql.DB) {
	mux.HandleFunc("GET /v1/threads/{threadID}/typing", func(w http.ResponseWriter, r *http.Request) {
		var isTyping bool
		err := db.QueryRowContext(r.Context(), `SELECT EXISTS(SELECT 1 FROM typing_indicators WHERE thread_id=? AND expires_at>?)`, r.PathValue("threadID"), time.Now().UnixMilli()).Scan(&isTyping)
		if err != nil {
			http.Error(w, "typing indicator unavailable", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]bool{"isTyping": isTyping})
	})
}
