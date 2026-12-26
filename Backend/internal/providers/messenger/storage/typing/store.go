package typing

import (
	"context"
	"database/sql"
	"messenger-native/backend/internal/features/typing"
	"messenger-native/backend/internal/providers/messenger/mapping"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"strings"
	"time"
)

type Store struct{ DB *sql.DB }

func (s Store) IsTyping(ctx context.Context, thread string) (bool, error) {
	var active bool
	err := s.DB.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM typing_indicators WHERE thread_id=? AND expires_at>?)`, thread, time.Now().UnixMilli()).Scan(&active)
	return active, err
}

func (s Store) TypingSenders(ctx context.Context, thread string) ([]typing.Sender, error) {
	now := time.Now().UnixMilli()
	hasContacts, err := schema.TableExists(ctx, s.DB, "contacts")
	if err != nil {
		return nil, err
	}
	hasParticipants, err := schema.TableExists(ctx, s.DB, "thread_participants")
	if err != nil {
		return nil, err
	}
	query := `SELECT ti.sender_id, ti.sender_id, '' FROM typing_indicators ti WHERE ti.thread_id=? AND ti.expires_at>? ORDER BY ti.expires_at DESC, ti.sender_id ASC`
	switch {
	case hasContacts && hasParticipants:
		query = `SELECT ti.sender_id,
			COALESCE(NULLIF(tp.nickname, ''), NULLIF(c.name, ''), ti.sender_id),
			COALESCE(c.avatar_url, '')
			FROM typing_indicators ti
			LEFT JOIN contacts c ON c.id = ti.sender_id
			LEFT JOIN thread_participants tp ON tp.thread_id = ti.thread_id AND tp.contact_id = ti.sender_id
			WHERE ti.thread_id=? AND ti.expires_at>?
			ORDER BY ti.expires_at DESC, ti.sender_id ASC`
	case hasContacts:
		query = `SELECT ti.sender_id,
			COALESCE(NULLIF(c.name, ''), ti.sender_id),
			COALESCE(c.avatar_url, '')
			FROM typing_indicators ti
			LEFT JOIN contacts c ON c.id = ti.sender_id
			WHERE ti.thread_id=? AND ti.expires_at>?
			ORDER BY ti.expires_at DESC, ti.sender_id ASC`
	case hasParticipants:
		query = `SELECT ti.sender_id,
			COALESCE(NULLIF(tp.nickname, ''), ti.sender_id),
			''
			FROM typing_indicators ti
			LEFT JOIN thread_participants tp ON tp.thread_id = ti.thread_id AND tp.contact_id = ti.sender_id
			WHERE ti.thread_id=? AND ti.expires_at>?
			ORDER BY ti.expires_at DESC, ti.sender_id ASC`
	}
	rows, err := s.DB.QueryContext(ctx, query, thread, now)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	senders := []typing.Sender{}
	for rows.Next() {
		var sender typing.Sender
		var rawAvatar string
		if err := rows.Scan(&sender.ID, &sender.Name, &rawAvatar); err != nil {
			return nil, err
		}
		sender.Name = strings.TrimSpace(sender.Name)
		if sender.Name == "" {
			sender.Name = sender.ID
		}
		sender.AvatarURL = mapping.AvatarURLForDisplay(strings.TrimSpace(rawAvatar))
		senders = append(senders, sender)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return senders, nil
}
