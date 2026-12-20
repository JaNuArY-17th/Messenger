package messages

import (
	"context"
	"database/sql"
)

func QueryPage(ctx context.Context, db *sql.DB, threadID string, before int64, beforeID string, limit int) (*sql.Rows, error) {
	baseQuery := `SELECT m.id, m.thread_id, m.sender_id,
		COALESCE(NULLIF(tp.nickname, ''), NULLIF(c.name, ''), m.sender_id),
		COALESCE(c.avatar_url, ''),
		m.body, m.timestamp, m.outgoing, m.send_status, m.is_edited,
		m.reply_to_id,
		COALESCE(NULLIF(otp.nickname, ''), NULLIF(oc.name, ''), NULLIF(original.sender_id, ''), NULLIF(rtp.nickname, ''), NULLIF(rc.name, ''), m.reply_to_sender_id),
		CASE WHEN original.unsent=1 THEN '[Message unsent]' ELSE COALESCE(NULLIF(original.body, ''), m.reply_to_snippet) END,
		COALESCE(m.mentions, '')
		FROM messages m
		LEFT JOIN contacts c ON c.id = m.sender_id
		LEFT JOIN thread_participants tp ON tp.thread_id = m.thread_id AND tp.contact_id = m.sender_id
		LEFT JOIN contacts rc ON rc.id = m.reply_to_sender_id
		LEFT JOIN thread_participants rtp ON rtp.thread_id = m.thread_id AND rtp.contact_id = m.reply_to_sender_id
		LEFT JOIN messages original ON original.id = m.reply_to_id AND original.thread_id = m.thread_id AND original.id != m.id
		LEFT JOIN contacts oc ON oc.id = original.sender_id
		LEFT JOIN thread_participants otp ON otp.thread_id = m.thread_id AND otp.contact_id = original.sender_id`
	if beforeID != "" {
		return db.QueryContext(ctx, baseQuery+` WHERE m.thread_id = ? AND m.unsent = 0 AND (m.timestamp < ? OR (m.timestamp = ? AND m.id < ?)) ORDER BY m.timestamp DESC, m.id DESC LIMIT ?`, threadID, before, before, beforeID, limit)
	}
	return db.QueryContext(ctx, baseQuery+` WHERE m.thread_id = ? AND m.unsent = 0 AND m.timestamp < ? ORDER BY m.timestamp DESC, m.id DESC LIMIT ?`, threadID, before, limit)
}
