package zalo

import (
	"encoding/json"
	"net/http"
	"strings"
	"unicode/utf8"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

type libraryItem struct {
	MessageID  string     `json:"messageID"`
	Timestamp  int64      `json:"timestamp"`
	SenderName string     `json:"senderName"`
	Attachment attachment `json:"attachment"`
}

// threadLibrary returns up to 300 photos/videos, 300 files and 300 links
// extracted from the locally stored history of one conversation
// (zalolite re-notes/59).
func (s *state) threadLibrary(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	if _, _, ok := parseThread(key); !ok {
		http.Error(w, "Invalid thread", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	rows, err := s.db.QueryContext(r.Context(), `SELECT m.id, m.ts, m.name, v.attachments FROM zalo_messages m JOIN zalo_message_media v ON v.account=m.account AND v.thread=m.thread AND v.message=m.id WHERE m.account=? AND m.thread=? AND m.recalled=0 ORDER BY m.ts DESC, m.id DESC LIMIT 2000`, account, key)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	media := []libraryItem{}
	files := []libraryItem{}
	links := []libraryItem{}
	for rows.Next() {
		var msgID, name, raw string
		var ts int64
		if rows.Scan(&msgID, &ts, &name, &raw) != nil {
			continue
		}
		var atts []attachment
		if json.Unmarshal([]byte(raw), &atts) != nil {
			continue
		}
		for _, a := range atts {
			item := libraryItem{MessageID: msgID, Timestamp: ts, SenderName: name, Attachment: a}
			switch a.Kind {
			case "image", "video":
				if len(media) < 300 {
					media = append(media, item)
				}
			case "file":
				if len(files) < 300 {
					files = append(files, item)
				}
			case "link":
				if len(links) < 300 {
					links = append(links, item)
				}
			}
		}
		if len(media) >= 300 && len(files) >= 300 && len(links) >= 300 {
			break
		}
	}
	httpapi.WriteJSON(w, map[string]any{"media": media, "files": files, "links": links})
}

// searchMessages searches stored chat history via FTS5 with a LIKE fallback
// if the FTS5 table is unavailable (zalolite CHAT-03).
func (s *state) searchMessages(w http.ResponseWriter, r *http.Request) {
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	threadFilter := strings.TrimSpace(r.URL.Query().Get("thread"))
	runes := utf8.RuneCountInString(q)
	if runes < 1 || len(q) > 200 {
		httpapi.WriteJSON(w, []any{})
		return
	}
	account := httpapi.AccountID(r.Context())
	type hit struct {
		ThreadID        string `json:"threadID"`
		MessageID       string `json:"messageID"`
		SenderID        string `json:"senderID"`
		SenderName      string `json:"senderName"`
		SenderAvatarURL string `json:"senderAvatarURL,omitempty"`
		Body            string `json:"body"`
		Timestamp       int64  `json:"timestamp"`
		Outgoing        bool   `json:"outgoing"`
	}
	results := []hit{}
	var err error
	if runes >= 2 {
		queryFTS := `SELECT m.thread, m.id, m.sender, COALESCE(NULLIF(c.title,''), NULLIF(m.name,''), m.sender), COALESCE(c.avatar,''), m.body, m.ts, m.outgoing FROM zalo_messages_fts f JOIN zalo_messages m ON m.account=f.account AND m.thread=f.thread AND m.id=f.id LEFT JOIN zalo_contacts c ON c.account=m.account AND c.id=m.sender WHERE f.account=? AND zalo_messages_fts MATCH ? AND m.recalled=0`
		args := []any{account, `"` + strings.ReplaceAll(q, `"`, `""`) + `"`}
		if threadFilter != "" {
			queryFTS += " AND m.thread=?"
			args = append(args, threadFilter)
		}
		queryFTS += " ORDER BY m.ts DESC LIMIT 300"
		if rows, qErr := s.db.QueryContext(r.Context(), queryFTS, args...); qErr == nil {
			defer rows.Close()
			for rows.Next() {
				var h hit
				var outgoing int
				if rows.Scan(&h.ThreadID, &h.MessageID, &h.SenderID, &h.SenderName, &h.SenderAvatarURL, &h.Body, &h.Timestamp, &outgoing) == nil {
					h.Outgoing = outgoing != 0
					results = append(results, h)
				}
			}
			err = rows.Err()
		}
	}
	if err == nil && len(results) == 0 {
		queryLike := `SELECT m.thread, m.id, m.sender, COALESCE(NULLIF(c.title,''), NULLIF(m.name,''), m.sender), COALESCE(c.avatar,''), m.body, m.ts, m.outgoing FROM zalo_messages m LEFT JOIN zalo_contacts c ON c.account=m.account AND c.id=m.sender WHERE m.account=? AND m.recalled=0 AND instr(lower(m.body), lower(?))>0`
		likeArgs := []any{account, q}
		if threadFilter != "" {
			queryLike += " AND m.thread=?"
			likeArgs = append(likeArgs, threadFilter)
		}
		queryLike += " ORDER BY m.ts DESC LIMIT 300"
		rows, lErr := s.db.QueryContext(r.Context(), queryLike, likeArgs...)
		if lErr != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
		defer rows.Close()
		for rows.Next() {
			var h hit
			var outgoing int
			if rows.Scan(&h.ThreadID, &h.MessageID, &h.SenderID, &h.SenderName, &h.SenderAvatarURL, &h.Body, &h.Timestamp, &outgoing) == nil {
				h.Outgoing = outgoing != 0
				results = append(results, h)
			}
		}
		err = rows.Err()
	}
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	httpapi.WriteJSON(w, results)
}

func (s *state) getThreadPrefs(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	if _, _, ok := parseThread(key); !ok {
		http.Error(w, "Invalid thread", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	var category, wallpaper, draft string
	var priority int
	var hidden bool
	_ = s.db.QueryRowContext(r.Context(), "SELECT category, priority, wallpaper_json, hidden_local, draft FROM zalo_thread_prefs WHERE account=? AND id=?", account, key).Scan(&category, &priority, &wallpaper, &hidden, &draft)
	httpapi.WriteJSON(w, map[string]any{
		"id":          key,
		"category":    category,
		"priority":    priority,
		"wallpaper":   wallpaper,
		"hiddenLocal": hidden,
		"draft":       draft,
	})
}

func (s *state) updateThreadPrefs(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	if _, _, ok := parseThread(key); !ok {
		http.Error(w, "Invalid thread", 400)
		return
	}
	var in struct {
		Category    *string `json:"category"`
		Priority    *int    `json:"priority"`
		Wallpaper   *string `json:"wallpaper"`
		HiddenLocal *bool   `json:"hiddenLocal"`
		Draft       *string `json:"draft"`
	}
	if !decode(w, r, &in) {
		return
	}
	account := httpapi.AccountID(r.Context())
	var category, wallpaper, draft string
	var priority int
	var hidden bool
	_ = s.db.QueryRowContext(r.Context(), "SELECT category, priority, wallpaper_json, hidden_local, draft FROM zalo_thread_prefs WHERE account=? AND id=?", account, key).Scan(&category, &priority, &wallpaper, &hidden, &draft)
	if in.Category != nil {
		category = strings.TrimSpace(*in.Category)
	}
	if in.Priority != nil {
		priority = *in.Priority
	}
	if in.Wallpaper != nil {
		wallpaper = *in.Wallpaper
	}
	if in.HiddenLocal != nil {
		hidden = *in.HiddenLocal
	}
	if in.Draft != nil {
		draft = *in.Draft
	}
	_, err := s.db.ExecContext(r.Context(), `INSERT INTO zalo_thread_prefs(account,id,category,priority,wallpaper_json,hidden_local,draft) VALUES(?,?,?,?,?,?,?)
 ON CONFLICT(account,id) DO UPDATE SET category=excluded.category, priority=excluded.priority, wallpaper_json=excluded.wallpaper_json, hidden_local=excluded.hidden_local, draft=excluded.draft`,
		account, key, category, priority, wallpaper, hidden, draft)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "updated"})
}

func (s *state) toggleMessageFlag(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	if _, _, ok := parseThread(key); !ok {
		http.Error(w, "Invalid thread", 400)
		return
	}
	var in struct {
		MessageID   string `json:"messageID"`
		Starred     *bool  `json:"starred"`
		LocalPinned *bool  `json:"localPinned"`
	}
	if !decode(w, r, &in) {
		return
	}
	if in.MessageID == "" {
		http.Error(w, "Invalid request", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	// Update only the supplied flags in a single statement so concurrent save
	// and pin actions cannot overwrite each other.
	_, err := s.db.ExecContext(r.Context(), `INSERT INTO zalo_message_flags(account,thread,message,starred,local_pinned)
		VALUES(?,?,?,coalesce(?,0),coalesce(?,0))
		ON CONFLICT(account,thread,message) DO UPDATE SET
		starred=coalesce(?,zalo_message_flags.starred),
		local_pinned=coalesce(?,zalo_message_flags.local_pinned)`,
		account, key, in.MessageID, in.Starred, in.LocalPinned, in.Starred, in.LocalPinned)
	var starred, pinned bool

	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	_ = s.db.QueryRowContext(r.Context(), "SELECT starred,local_pinned FROM zalo_message_flags WHERE account=? AND thread=? AND message=?", account, key, in.MessageID).Scan(&starred, &pinned)
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{"state": "updated", "starred": starred, "localPinned": pinned})
}

func (s *state) savedMessages(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	if _, _, ok := parseThread(key); !ok {
		http.Error(w, "Invalid thread", 400)
		return
	}
	rows, err := s.db.QueryContext(r.Context(), `SELECT m.id,m.body,m.ts,f.starred,f.local_pinned
		FROM zalo_message_flags f JOIN zalo_messages m ON m.account=f.account AND m.thread=f.thread AND m.id=f.message
		WHERE f.account=? AND f.thread=? AND (f.starred=1 OR f.local_pinned=1) AND m.recalled=0 ORDER BY m.ts DESC`,
		httpapi.AccountID(r.Context()), key)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	type saved struct {
		ID        string `json:"id"`
		Body      string `json:"body"`
		Timestamp int64  `json:"timestamp"`
		Starred   bool   `json:"starred"`
		Pinned    bool   `json:"pinned"`
	}
	out := []saved{}
	for rows.Next() {
		var item saved
		if rows.Scan(&item.ID, &item.Body, &item.Timestamp, &item.Starred, &item.Pinned) != nil {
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
