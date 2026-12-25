package search

import (
	"context"
	"database/sql"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"strings"
)

type Store struct{ DB *sql.DB }

func escapeLikePattern(query string) string {
	r := strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`)
	return "%" + r.Replace(query) + "%"
}

func (s Store) SearchThreads(ctx context.Context, query string) ([]map[string]any, error) {
	db := s.DB
	pattern := escapeLikePattern(query)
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
		unsentFilter := ""
		if schema.TableColumnExists(ctx, db, "messages", "unsent") {
			unsentFilter = "m.unsent=0 AND "
		}
		match := `"` + strings.ReplaceAll(query, `"`, `""`) + `"*`
		rows, err = db.QueryContext(ctx, `SELECT t.id, COALESCE(NULLIF(t.title, ''), NULLIF(c.name, ''), ''), t.snippet, COALESCE(NULLIF(t.avatar_url, ''), NULLIF(c.avatar_url, ''), '') FROM threads t LEFT JOIN contacts c ON c.id = t.id WHERE t.title LIKE ? ESCAPE '\' COLLATE NOCASE OR c.name LIKE ? ESCAPE '\' COLLATE NOCASE OR t.snippet LIKE ? ESCAPE '\' COLLATE NOCASE OR t.id IN (SELECT m.thread_id FROM message_search JOIN messages m ON m.rowid=message_search.rowid WHERE `+unsentFilter+`message_search MATCH ?) ORDER BY t.updated_at DESC LIMIT 30`, pattern, pattern, pattern, match)
	} else {
		rows, err = db.QueryContext(ctx, `SELECT t.id, COALESCE(NULLIF(t.title, ''), NULLIF(c.name, ''), ''), t.snippet, COALESCE(NULLIF(t.avatar_url, ''), NULLIF(c.avatar_url, ''), '') FROM threads t LEFT JOIN contacts c ON c.id = t.id WHERE t.title LIKE ? ESCAPE '\' COLLATE NOCASE OR c.name LIKE ? ESCAPE '\' COLLATE NOCASE OR t.snippet LIKE ? ESCAPE '\' COLLATE NOCASE ORDER BY t.updated_at DESC LIMIT 30`, pattern, pattern, pattern)
	}
	if err == nil {
		err = collect(rows)
	}
	return results, err
}

func (s Store) SearchMessagesInThread(ctx context.Context, threadID, query string, limit int) ([]map[string]any, error) {
	results := make([]map[string]any, 0)
	if s.DB == nil || threadID == "" || query == "" {
		return results, nil
	}
	if limit <= 0 {
		limit = 50
	} else if limit > 100 {
		limit = 100
	}
	indexedSearch := len([]rune(query)) >= 3 && !strings.ContainsRune(query, '\x00')
	var rows *sql.Rows
	var err error
	const selectCols = `SELECT m.id, m.thread_id, m.sender_id,
		COALESCE(NULLIF(tp.nickname, ''), NULLIF(c.name, ''), m.sender_id),
		COALESCE(c.avatar_url, ''),
		m.body, m.timestamp, m.outgoing`
	if indexedSearch {
		match := `"` + strings.ReplaceAll(query, `"`, `""`) + `"*`
		rows, err = s.DB.QueryContext(ctx, selectCols+`
			FROM message_search
			JOIN messages m ON m.rowid = message_search.rowid
			LEFT JOIN contacts c ON c.id = m.sender_id
			LEFT JOIN thread_participants tp ON tp.thread_id = m.thread_id AND tp.contact_id = m.sender_id
			WHERE m.thread_id = ? AND m.unsent = 0 AND message_search MATCH ?
			ORDER BY m.timestamp DESC, m.id DESC
			LIMIT ?`, threadID, match, limit)
	} else {
		pattern := escapeLikePattern(query)
		rows, err = s.DB.QueryContext(ctx, selectCols+`
			FROM messages m
			LEFT JOIN contacts c ON c.id = m.sender_id
			LEFT JOIN thread_participants tp ON tp.thread_id = m.thread_id AND tp.contact_id = m.sender_id
			WHERE m.thread_id = ? AND m.unsent = 0 AND m.body LIKE ? ESCAPE '\' COLLATE NOCASE
			ORDER BY m.timestamp DESC, m.id DESC
			LIMIT ?`, threadID, pattern, limit)
	}
	if err != nil {
		return results, err
	}
	defer rows.Close()
	for rows.Next() {
		var id, tid, senderID, senderName, senderAvatarURL, body string
		var timestamp int64
		var outgoing bool
		if err := rows.Scan(&id, &tid, &senderID, &senderName, &senderAvatarURL, &body, &timestamp, &outgoing); err != nil {
			return results, err
		}
		item := map[string]any{
			"id":         id,
			"threadID":   tid,
			"senderID":   senderID,
			"senderName": senderName,
			"body":       body,
			"timestamp":  timestamp,
			"outgoing":   outgoing,
		}
		if senderAvatarURL != "" {
			item["senderAvatarURL"] = senderAvatarURL
		}
		results = append(results, item)
	}
	return results, rows.Err()
}
