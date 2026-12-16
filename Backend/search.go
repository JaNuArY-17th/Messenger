package main

import (
	"database/sql"
	"net/http"
	"strings"
)

func registerThreadSearchRoute(mux *http.ServeMux, db *sql.DB) {
	mux.HandleFunc("GET /v1/search/threads", func(w http.ResponseWriter, r *http.Request) {
		query := strings.TrimSpace(r.URL.Query().Get("q"))
		if len(query) > 256 {
			http.Error(w, "search query is too long", http.StatusBadRequest)
			return
		}
		if query == "" {
			writeJSON(w, []any{})
			return
		}
		pattern := "%" + query + "%"
		results := make([]map[string]any, 0)
		collect := func(rows *sql.Rows) error {
			defer rows.Close()
			for rows.Next() {
				var id, title, snippet, avatarURL string
				if err := rows.Scan(&id, &title, &snippet, &avatarURL); err != nil {
					return err
				}
				item := map[string]any{"threadID": id, "title": title, "snippet": snippet}
				if avatarURL != "" {
					item["avatarURL"] = avatarURL
				}
				results = append(results, item)
			}
			return rows.Err()
		}
		indexedSearch := len([]rune(query)) >= 3 && !strings.ContainsRune(query, '\x00')
		var rows *sql.Rows
		var err error
		if indexedSearch {
			match := `"` + strings.ReplaceAll(query, `"`, `""`) + `"*`
			rows, err = db.QueryContext(r.Context(), `SELECT t.id, COALESCE(NULLIF(t.title, ''), NULLIF(c.name, ''), ''), t.snippet, COALESCE(NULLIF(t.avatar_url, ''), NULLIF(c.avatar_url, ''), '') FROM threads t LEFT JOIN contacts c ON c.id = t.id WHERE t.title LIKE ? COLLATE NOCASE OR c.name LIKE ? COLLATE NOCASE OR t.snippet LIKE ? COLLATE NOCASE OR t.id IN (SELECT m.thread_id FROM message_search JOIN messages m ON m.rowid=message_search.rowid WHERE message_search MATCH ?) ORDER BY t.updated_at DESC LIMIT 30`, pattern, pattern, pattern, match)
		} else {
			rows, err = db.QueryContext(r.Context(), `SELECT t.id, COALESCE(NULLIF(t.title, ''), NULLIF(c.name, ''), ''), t.snippet, COALESCE(NULLIF(t.avatar_url, ''), NULLIF(c.avatar_url, ''), '') FROM threads t LEFT JOIN contacts c ON c.id = t.id WHERE t.title LIKE ? COLLATE NOCASE OR c.name LIKE ? COLLATE NOCASE OR t.snippet LIKE ? COLLATE NOCASE ORDER BY t.updated_at DESC LIMIT 30`, pattern, pattern, pattern)
		}
		if err == nil {
			err = collect(rows)
		}
		if err != nil {
			http.Error(w, "database search failed", http.StatusInternalServerError)
			return
		}
		writeJSON(w, results)
	})
}
