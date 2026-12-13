package main

import (
	"context"
	"database/sql"
	"net/url"
	"strings"
)

type messageMetadata struct {
	Reactions   []map[string]any
	Attachments []map[string]any
}

func loadMessageMetadata(ctx context.Context, db *sql.DB, messageIDs []string) (map[string]messageMetadata, error) {
	metadata := make(map[string]messageMetadata, len(messageIDs))
	for _, id := range messageIDs {
		metadata[id] = messageMetadata{
			Reactions:   make([]map[string]any, 0),
			Attachments: make([]map[string]any, 0),
		}
	}
	if len(messageIDs) == 0 {
		return metadata, nil
	}
	placeholders := strings.TrimSuffix(strings.Repeat("?,", len(messageIDs)), ",")
	arguments := make([]any, len(messageIDs))
	for i, id := range messageIDs {
		arguments[i] = id
	}

	reactionRows, err := db.QueryContext(ctx, `SELECT message_id, emoji, SUM(count) FROM reactions WHERE message_id IN (`+placeholders+`) GROUP BY message_id, emoji ORDER BY message_id, emoji`, arguments...)
	if err != nil {
		return nil, err
	}
	for reactionRows.Next() {
		var messageID, emoji string
		var count int
		if err := reactionRows.Scan(&messageID, &emoji, &count); err != nil {
			_ = reactionRows.Close()
			return nil, err
		}
		item := metadata[messageID]
		item.Reactions = append(item.Reactions, map[string]any{"emoji": emoji, "count": count})
		metadata[messageID] = item
	}
	if err := reactionRows.Err(); err != nil {
		_ = reactionRows.Close()
		return nil, err
	}
	if err := reactionRows.Close(); err != nil {
		return nil, err
	}

	attachmentRows, err := db.QueryContext(ctx, `SELECT message_id, attachment_id, filename, mime_type, playable_url, preview_url FROM message_attachments WHERE message_id IN (`+placeholders+`) ORDER BY message_id, attachment_id`, arguments...)
	if err != nil {
		return nil, err
	}
	for attachmentRows.Next() {
		var messageID, attachmentID, filename, mimeType, playableURL, previewURL string
		if err := attachmentRows.Scan(&messageID, &attachmentID, &filename, &mimeType, &playableURL, &previewURL); err != nil {
			_ = attachmentRows.Close()
			return nil, err
		}
		kind := "file"
		switch {
		case strings.HasPrefix(mimeType, "image/"):
			kind = "image"
		case strings.HasPrefix(mimeType, "video/"):
			kind = "video"
		case strings.HasPrefix(mimeType, "audio/"):
			kind = "audio"
		}
		urlValue := playableURL
		if urlValue == "" {
			urlValue = previewURL
		}
		if urlValue != "" {
			urlValue = "messengernative-media://media/" + url.PathEscape(attachmentID)
		}
		item := metadata[messageID]
		item.Attachments = append(item.Attachments, map[string]any{"id": attachmentID, "kind": kind, "url": urlValue, "title": filename})
		metadata[messageID] = item
	}
	if err := attachmentRows.Err(); err != nil {
		_ = attachmentRows.Close()
		return nil, err
	}
	if err := attachmentRows.Close(); err != nil {
		return nil, err
	}
	return metadata, nil
}
