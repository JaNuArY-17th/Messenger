package mapping

import (
	"context"
	"database/sql"
	"net/url"
	"strings"
)

func AvatarURLForDisplay(candidates ...string) string {
	for _, v := range candidates {
		v = strings.TrimSpace(v)
		u, err := url.Parse(v)
		if err == nil && u.Hostname() != "" && (u.Scheme == "https" || u.Scheme == "http" || u.Scheme == "messengernative-media") {
			return v
		}
	}
	return ""
}

// Both page reads and hydration use t for the thread, c for its direct contact.
// A group must never inherit an arbitrary participant's profile picture.
func ResolvedAvatarSQL(hybrid bool) string {
	valid := func(col string) string {
		return "(" + col + " LIKE 'https://_%' OR " + col + " LIKE 'http://_%' OR " + col + " LIKE 'messengernative-media://_%')"
	}
	mapped := ""
	if hybrid {
		mapped = `(SELECT hc.avatar_url FROM hybrid_thread_mappings hm JOIN contacts hc ON hc.id=hm.fb_thread_key WHERE hm.wa_thread_jid=t.id AND ` + valid("hc.avatar_url") + ` ORDER BY hm.updated_at DESC LIMIT 1),`
	}
	thread := "CASE WHEN " + valid("t.avatar_url") + " THEN t.avatar_url END"
	return `CASE WHEN t.is_group=1 THEN COALESCE(` + thread + `,'') ELSE COALESCE(
 CASE WHEN ` + valid("c.avatar_url") + ` THEN c.avatar_url END,` + mapped + `
 (SELECT pc.avatar_url FROM thread_participants p JOIN contacts pc ON pc.id=p.contact_id
 WHERE p.thread_id=t.id AND (?='' OR p.contact_id!=?) AND ` + valid("pc.avatar_url") + ` ORDER BY p.contact_id LIMIT 1),
 ` + thread + `,'') END`
}

func RepairAvatarURLs(ctx context.Context, db *sql.DB) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.ExecContext(ctx, `UPDATE contacts SET avatar_url='' WHERE avatar_url LIKE '/messaging/lightspeed/media_fallback/%'`); err != nil {
		return err
	}
	var self string
	if err = tx.QueryRowContext(ctx, `SELECT COALESCE((SELECT value FROM backend_meta WHERE key='messenger_user_id'),'')`).Scan(&self); err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, `UPDATE threads AS t SET avatar_url=(SELECT `+ResolvedAvatarSQL(true)+` FROM (SELECT 1) LEFT JOIN contacts c ON c.id=t.id) WHERE t.avatar_url LIKE '/messaging/lightspeed/media_fallback/%'`, self, self); err != nil {
		return err
	}
	return tx.Commit()
}
