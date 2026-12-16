package main

import (
	"database/sql"
	"net/http"
	"strconv"
)

type threadPageCursor struct {
	UpdatedAt int64  `json:"updatedAt"`
	ThreadID  string `json:"threadID"`
}

type backendThreadPageItem struct {
	ID        string `json:"id"`
	Title     string `json:"title"`
	Snippet   string `json:"snippet"`
	AvatarURL string `json:"avatarURL,omitempty"`
	UpdatedAt int64  `json:"updatedAt"`
	Unread    bool   `json:"unread"`
	Muted     bool   `json:"muted"`
	IsGroup   bool   `json:"isGroup"`
	IsE2EE    bool   `json:"isE2EE"`
}

type backendThreadPage struct {
	Threads     []backendThreadPageItem `json:"threads"`
	NextCursor  *threadPageCursor       `json:"nextCursor"`
	HasMore     bool                    `json:"hasMore"`
	UnreadCount int                     `json:"unreadCount"`
}

func registerThreadPageRoute(mux *http.ServeMux, db *sql.DB) {
	mux.HandleFunc("GET /v1/threads/page", func(w http.ResponseWriter, r *http.Request) {
		folderName := map[string]string{"chats": "inbox", "marketplace": "marketplace", "requests": "pending", "archive": "archived"}[r.URL.Query().Get("folder")]
		if folderName == "" {
			folderName = "inbox"
		}
		limit := 50
		if rawLimit := r.URL.Query().Get("limit"); rawLimit != "" {
			parsed, err := strconv.Atoi(rawLimit)
			if err != nil || parsed < 1 || parsed > 200 {
				http.Error(w, "limit must be between 1 and 200", http.StatusBadRequest)
				return
			}
			limit = parsed
		}
		var before *threadPageCursor
		rawBeforeTime, rawBeforeID := r.URL.Query().Get("beforeUpdatedAt"), r.URL.Query().Get("beforeID")
		if (rawBeforeTime == "") != (rawBeforeID == "") {
			http.Error(w, "both cursor fields are required", http.StatusBadRequest)
			return
		}
		if rawBeforeTime != "" {
			updatedAt, err := strconv.ParseInt(rawBeforeTime, 10, 64)
			if err != nil || updatedAt < 0 || rawBeforeID == "" {
				http.Error(w, "invalid thread cursor", http.StatusBadRequest)
				return
			}
			before = &threadPageCursor{UpdatedAt: updatedAt, ThreadID: rawBeforeID}
		}
		unreadOnly := r.URL.Query().Get("unreadOnly") == "true"
		var unreadCount int
		if err := db.QueryRowContext(r.Context(), `SELECT COUNT(*) FROM threads WHERE unread=1`).Scan(&unreadCount); err != nil {
			http.Error(w, "unread count unavailable", http.StatusInternalServerError)
			return
		}
		var selfID string
		_ = db.QueryRowContext(r.Context(), `SELECT value FROM backend_meta WHERE key='messenger_user_id'`).Scan(&selfID)
		page := backendThreadPage{Threads: make([]backendThreadPageItem, 0, limit), UnreadCount: unreadCount}
		hybrid, _ := tableExists(r.Context(), db, "hybrid_thread_mappings")
		rows, err := db.QueryContext(r.Context(), `SELECT t.id,
			COALESCE(
				NULLIF(t.title, ''),
				NULLIF(c.name, ''),
				NULLIF((SELECT GROUP_CONCAT(COALESCE(NULLIF(p.nickname, ''), NULLIF(pc.name, '')), ', ')
					FROM thread_participants p
					LEFT JOIN contacts pc ON pc.id = p.contact_id
					WHERE p.thread_id = t.id
					AND (? = '' OR p.contact_id != ?)
					AND COALESCE(NULLIF(p.nickname, ''), NULLIF(pc.name, '')) != ''), ''),
				''
			) AS resolved_title,
			t.snippet,
			`+resolvedAvatarSQL(hybrid)+` AS resolved_avatar,
			t.updated_at, t.unread, COALESCE(m.muted, 0), t.is_group, t.is_e2ee
			FROM threads t
			LEFT JOIN thread_mutes m ON m.thread_id=t.id
			LEFT JOIN contacts c ON c.id=t.id
			WHERE t.folder=? AND (?=0 OR t.unread=1)
			AND (? IS NULL OR t.updated_at < ? OR (t.updated_at = ? AND t.id < ?))
			ORDER BY t.updated_at DESC, t.id DESC LIMIT ?`,
			selfID, selfID, selfID, selfID,
			folderName, unreadOnly, nullableThreadCursor(before), cursorTime(before), cursorTime(before), cursorID(before), limit+1)
		if err != nil {
			http.Error(w, "database unavailable", http.StatusInternalServerError)
			return
		}
		defer rows.Close()
		for rows.Next() {
			var item backendThreadPageItem
			if err := rows.Scan(&item.ID, &item.Title, &item.Snippet, &item.AvatarURL, &item.UpdatedAt, &item.Unread, &item.Muted, &item.IsGroup, &item.IsE2EE); err != nil {
				http.Error(w, "database read failed", http.StatusInternalServerError)
				return
			}
			if len(page.Threads) == limit {
				page.HasMore = true
				break
			}
			page.Threads = append(page.Threads, item)
		}
		if err := rows.Err(); err != nil {
			http.Error(w, "database read failed", http.StatusInternalServerError)
			return
		}
		if page.HasMore && len(page.Threads) > 0 {
			last := page.Threads[len(page.Threads)-1]
			page.NextCursor = &threadPageCursor{UpdatedAt: last.UpdatedAt, ThreadID: last.ID}
		}
		writeJSON(w, page)
	})
}

func nullableThreadCursor(cursor *threadPageCursor) any {
	if cursor == nil {
		return nil
	}
	return cursor.ThreadID
}

func cursorTime(cursor *threadPageCursor) int64 {
	if cursor == nil {
		return 0
	}
	return cursor.UpdatedAt
}

func cursorID(cursor *threadPageCursor) string {
	if cursor == nil {
		return ""
	}
	return cursor.ThreadID
}
