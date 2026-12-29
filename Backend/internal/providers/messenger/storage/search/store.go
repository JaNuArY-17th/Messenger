package search

import (
	"context"
	"database/sql"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"strings"
)

type Store struct {
	DB            *sql.DB
	currentSchema bool
}

// NewStore runs after migrations. Older databases and failed version reads
// retain the per-query checks for optional tables and columns.
func NewStore(db *sql.DB) Store {
	var version int
	err := db.QueryRow("PRAGMA user_version").Scan(&version)
	return Store{DB: db, currentSchema: err == nil && version == schema.CurrentDatabaseSchemaVersion}
}

var likeEscaper = strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`)

func escapeLikePattern(query string) string {
	return "%" + likeEscaper.Replace(query) + "%"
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
	hasHybrid := s.currentSchema
	if !hasHybrid {
		hasHybrid, _ = schema.TableExists(ctx, db, "hybrid_thread_mappings")
	}
	const filter = ` FROM threads t LEFT JOIN contacts c ON c.id = t.id
        WHERE t.title LIKE ?1 ESCAPE '\' COLLATE NOCASE
        OR c.name LIKE ?1 ESCAPE '\' COLLATE NOCASE
        OR t.snippet LIKE ?1 ESCAPE '\' COLLATE NOCASE`
	const order = ` ORDER BY t.updated_at DESC, t.id DESC LIMIT 30`
	const plain = `SELECT t.id, COALESCE(NULLIF(t.title, ''), c.name, ''), t.snippet,
        COALESCE(NULLIF(t.avatar_url, ''), c.avatar_url, '')` + filter
	// Search all aliases, but limit by unique thread before looking up a
	// display contact. Prefer matching names, then the newest mapping.
	const hybrid = `SELECT hit.id, COALESCE(NULLIF(hit.title, ''), hc.name, ''), hit.snippet,
        COALESCE(NULLIF(hit.avatar, ''), hc.avatar_url, '') FROM (
            SELECT t.id, COALESCE(NULLIF(t.title, ''), c.name, '') AS title, t.snippet,
            COALESCE(NULLIF(t.avatar_url, ''), c.avatar_url, '') AS avatar, t.updated_at` +
		filter + ` OR t.id IN (
            SELECT hm.wa_thread_jid FROM hybrid_thread_mappings hm
            JOIN contacts alias ON alias.id = hm.fb_thread_key
            WHERE alias.name LIKE ?1 ESCAPE '\' COLLATE NOCASE
        )`
	const displayContact = `) hit LEFT JOIN contacts hc ON hc.id = (
        SELECT hm.fb_thread_key FROM hybrid_thread_mappings hm
        JOIN contacts alias ON alias.id = hm.fb_thread_key
        WHERE hm.wa_thread_jid = hit.id
        ORDER BY (alias.name LIKE ?1 ESCAPE '\' COLLATE NOCASE) DESC,
            hm.updated_at DESC, hm.fb_thread_key LIMIT 1
    ) ORDER BY hit.updated_at DESC, hit.id DESC`
	args := []any{pattern}
	messageFilter := ""
	if indexedSearch {
		unsentFilter := ""
		if s.currentSchema || schema.TableColumnExists(ctx, db, "messages", "unsent") {
			unsentFilter = "m.unsent=0 AND "
		}
		match := `"` + strings.ReplaceAll(query, `"`, `""`) + `"*`
		args = append(args, match)
		messageFilter = ` OR t.id IN (SELECT m.thread_id FROM message_search JOIN messages m ON m.rowid=message_search.rowid WHERE ` + unsentFilter + `message_search MATCH ?2)`
	}
	var statement string
	if hasHybrid {
		statement = hybrid + messageFilter + order + displayContact
	} else {
		statement = plain + messageFilter + order
	}
	rows, err := db.QueryContext(ctx, statement, args...)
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
