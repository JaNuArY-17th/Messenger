package messenger

import (
	"context"
	"database/sql"
	syncdata "messenger-native/backend/internal/providers/messenger/syncdata"
	"net/url"
	"strconv"
	"strings"
)

type messageMetadata struct {
	Reactions       []map[string]any
	ReactionDetails []map[string]any
	Attachments     []map[string]any
}

func loadMessageMetadata(ctx context.Context, db *sql.DB, messageIDs []string) (map[string]messageMetadata, error) {
	metadata := make(map[string]messageMetadata, len(messageIDs))
	for _, id := range messageIDs {
		metadata[id] = messageMetadata{
			Reactions:       make([]map[string]any, 0),
			ReactionDetails: make([]map[string]any, 0),
			Attachments:     make([]map[string]any, 0),
		}
	}
	if len(messageIDs) == 0 {
		return metadata, nil
	}
	var selfID string
	_ = db.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key='messenger_user_id'`).Scan(&selfID)

	placeholders := strings.TrimSuffix(strings.Repeat("?,", len(messageIDs)), ",")
	arguments := make([]any, len(messageIDs))
	for i, id := range messageIDs {
		arguments[i] = id
	}

	// Load reactions with actor details (joining contacts when available).
	reactionRows, err := db.QueryContext(ctx, `SELECT r.message_id, r.actor_id, r.emoji, r.count, COALESCE(c.name, ''), COALESCE(c.avatar_url, '')
		FROM reactions r
		LEFT JOIN contacts c ON c.id = r.actor_id
		WHERE r.message_id IN (`+placeholders+`)
		ORDER BY r.message_id, r.emoji, r.actor_id`, arguments...)
	if err != nil {
		return nil, err
	}
	type emojiAggregate struct {
		emoji    string
		count    int
		actorIDs []string
	}
	aggByMsg := make(map[string]map[string]*emojiAggregate, len(messageIDs))
	aggOrderByMsg := make(map[string][]string, len(messageIDs))
	for reactionRows.Next() {
		var messageID, actorID, emoji, actorName, actorAvatar string
		var count int
		if err := reactionRows.Scan(&messageID, &actorID, &emoji, &count, &actorName, &actorAvatar); err != nil {
			_ = reactionRows.Close()
			return nil, err
		}
		if count <= 0 {
			count = 1
		}
		perMsg := aggByMsg[messageID]
		if perMsg == nil {
			perMsg = make(map[string]*emojiAggregate)
			aggByMsg[messageID] = perMsg
		}
		agg := perMsg[emoji]
		if agg == nil {
			agg = &emojiAggregate{emoji: emoji}
			perMsg[emoji] = agg
			aggOrderByMsg[messageID] = append(aggOrderByMsg[messageID], emoji)
		}
		agg.count += count
		if !strings.HasPrefix(actorID, "v2:") && actorID != "" {
			agg.actorIDs = append(agg.actorIDs, actorID)
			displayName := strings.TrimSpace(actorName)
			if displayName == "" {
				displayName = actorID
			}
			detail := map[string]any{
				"id":          messageID + "_" + actorID + "_" + emoji,
				"reactorName": displayName,
				"emoji":       emoji,
				"canRemove":   selfID != "" && actorID == selfID,
			}
			if actorAvatar != "" {
				detail["avatarURL"] = actorAvatar
			}
			item := metadata[messageID]
			item.ReactionDetails = append(item.ReactionDetails, detail)
			metadata[messageID] = item
		}
	}
	if err := reactionRows.Err(); err != nil {
		_ = reactionRows.Close()
		return nil, err
	}
	if err := reactionRows.Close(); err != nil {
		return nil, err
	}
	for messageID, emojis := range aggOrderByMsg {
		item := metadata[messageID]
		for _, emoji := range emojis {
			agg := aggByMsg[messageID][emoji]
			entry := map[string]any{"emoji": agg.emoji, "count": agg.count}
			if len(agg.actorIDs) > 0 {
				entry["actorIDs"] = agg.actorIDs
			}
			item.Reactions = append(item.Reactions, entry)
		}
		metadata[messageID] = item
	}

	attachmentRows, err := db.QueryContext(ctx, `SELECT message_id, attachment_id, filename, mime_type, attachment_kind, playable_url, preview_url, preview_width, preview_height, file_size, duration_ms, direct_path, is_encrypted, COALESCE(length(local_data), 0), link_description
		FROM message_attachments
		WHERE message_id IN (`+placeholders+`)
		ORDER BY message_id, attachment_id`, arguments...)
	if err != nil {
		return nil, err
	}
	for attachmentRows.Next() {
		var messageID, attachmentID, filename, mimeType, attachmentKind, playableURL, previewURL, directPath, linkDescription string
		var previewWidth, previewHeight, fileSize, durationMs, localDataLen int64
		var isEncrypted int
		if err := attachmentRows.Scan(&messageID, &attachmentID, &filename, &mimeType, &attachmentKind, &playableURL, &previewURL, &previewWidth, &previewHeight, &fileSize, &durationMs, &directPath, &isEncrypted, &localDataLen, &linkDescription); err != nil {
			_ = attachmentRows.Close()
			return nil, err
		}
		kind := strings.TrimSpace(attachmentKind)
		if kind == "" {
			kind = syncdata.InferAttachmentKind(mimeType, "file")
		}
		urlValue := ""
		if kind == "link" {
			urlValue = firstNonEmpty(playableURL, previewURL)
		} else if localDataLen > 0 || playableURL != "" || previewURL != "" || (isEncrypted != 0 && directPath != "") {
			urlValue = "messengernative-media://media/" + url.PathEscape(attachmentID)
		}
		entry := map[string]any{
			"id":    attachmentID,
			"kind":  kind,
			"url":   urlValue,
			"title": filename,
		}
		if kind == "link" {
			if previewURL != "" || (isEncrypted != 0 && directPath != "") || localDataLen > 0 {
				entry["previewURL"] = "messengernative-media://media/" + url.PathEscape(attachmentID)
			}
			if linkDescription != "" {
				entry["previewDescription"] = linkDescription
			}
		} else if kind == "video" && previewURL != "" && previewURL != playableURL {
			entry["previewURL"] = "messengernative-media://media/" + url.PathEscape(attachmentID) + "?variant=preview"
		}
		if previewWidth > 0 && previewHeight > 0 {
			entry["aspectRatio"] = float64(previewWidth) / float64(previewHeight)
		}
		if mimeType != "" {
			entry["mimeType"] = mimeType
		}
		if fileSize > 0 {
			entry["fileSize"] = fileSize
		}
		if durationMs > 0 {
			entry["durationMs"] = durationMs
		}
		item := metadata[messageID]
		item.Attachments = append(item.Attachments, entry)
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

type pageMessageRef struct {
	id        string
	timestamp int64
}

// loadReadReceiptsForPage maps each contact's read watermark onto the newest message
// in the page (which is ordered newest-first) with timestamp <= read_at.
func loadReadReceiptsForPage(ctx context.Context, db *sql.DB, threadID string, newestFirst []pageMessageRef) map[string][]map[string]any {
	result := make(map[string][]map[string]any)
	if len(newestFirst) == 0 || threadID == "" {
		return result
	}
	rows, err := db.QueryContext(ctx, `SELECT r.contact_id, r.read_at, COALESCE(NULLIF(tp.nickname, ''), NULLIF(c.name, ''), ''), COALESCE(c.avatar_url, '')
		FROM thread_read_receipts r
		LEFT JOIN contacts c ON c.id = r.contact_id
		LEFT JOIN thread_participants tp ON tp.thread_id = r.thread_id AND tp.contact_id = r.contact_id
		WHERE r.thread_id = ?
		ORDER BY r.read_at DESC, r.contact_id ASC`, threadID)
	if err != nil {
		return result
	}
	defer rows.Close()
	for rows.Next() {
		var contactID, name, avatarURL string
		var readAt int64
		if err := rows.Scan(&contactID, &readAt, &name, &avatarURL); err != nil {
			continue
		}
		if readAt <= 0 {
			continue
		}
		for _, msg := range newestFirst {
			if msg.timestamp <= readAt {
				entry := map[string]any{
					"userID":          contactID,
					"readTimestampMs": readAt,
				}
				if name != "" {
					entry["name"] = name
				}
				if avatarURL != "" {
					entry["avatarURL"] = avatarURL
				}
				result[msg.id] = append(result[msg.id], entry)
				break
			}
		}
	}
	return result
}

// loadMaxDeliveredWatermark returns the newest delivered_at watermark across
// non-self participants in the thread (Lightspeed thread-level delivery receipt).
func loadMaxDeliveredWatermark(ctx context.Context, db *sql.DB, threadID string, selfUserID int64) int64 {
	if db == nil || threadID == "" {
		return 0
	}
	var watermark int64
	var err error
	if selfUserID > 0 {
		err = db.QueryRowContext(ctx, `SELECT COALESCE(MAX(delivered_at), 0) FROM thread_delivery_receipts WHERE thread_id = ? AND contact_id != ?`, threadID, strconv.FormatInt(selfUserID, 10)).Scan(&watermark)
	} else {
		err = db.QueryRowContext(ctx, `SELECT COALESCE(MAX(delivered_at), 0) FROM thread_delivery_receipts WHERE thread_id = ?`, threadID).Scan(&watermark)
	}
	if err != nil {
		return 0
	}
	return watermark
}
