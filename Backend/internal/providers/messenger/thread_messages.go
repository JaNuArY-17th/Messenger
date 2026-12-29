package messenger

import (
	"context"
	"database/sql"
	messengermessages "messenger-native/backend/internal/providers/messenger/storage/messages"
	msgstore "messenger-native/backend/internal/providers/messenger/storage/messages"
	syncdata "messenger-native/backend/internal/providers/messenger/syncdata"
	"net/http"
	"strconv"
	"strings"
	"time"
)

// registerThreadMessagesRoute serves the cached message page for a thread.
// The handler body is extracted verbatim from main() (only the db reference
// now goes through state.db) so route-level integration tests can cover the
// unsent filter, the isEdited flag and the poll payload attachment.
func registerThreadMessagesRoute(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/threads/{threadID}/messages", func(w http.ResponseWriter, r *http.Request) {
		limit := 50
		if value := r.URL.Query().Get("limit"); value != "" {
			parsed, err := strconv.Atoi(value)
			if err != nil || parsed < 1 || parsed > 100 {
				http.Error(w, "limit must be between 1 and 100", http.StatusBadRequest)
				return
			}
			limit = parsed
		}
		before := int64(^uint64(0) >> 1)
		beforeID := r.URL.Query().Get("beforeID")
		if value := r.URL.Query().Get("before"); value != "" {
			parsed, err := strconv.ParseInt(value, 10, 64)
			if err != nil {
				http.Error(w, "before must be a timestamp in milliseconds", http.StatusBadRequest)
				return
			}
			before = parsed
		}
		if beforeID != "" && r.URL.Query().Get("before") == "" {
			http.Error(w, "before timestamp is required with beforeID", http.StatusBadRequest)
			return
		}
		threadID := r.PathValue("threadID")
		var around int64
		aroundID := r.URL.Query().Get("aroundID")
		hasAround := false
		if value := r.URL.Query().Get("around"); value != "" {
			parsed, err := strconv.ParseInt(value, 10, 64)
			if err != nil {
				http.Error(w, "around must be a timestamp in milliseconds", http.StatusBadRequest)
				return
			}
			around = parsed
			hasAround = true
		}
		if aroundID != "" && !hasAround {
			http.Error(w, "around timestamp is required with aroundID", http.StatusBadRequest)
			return
		}
		isOlderPage := !hasAround && (beforeID != "" || r.URL.Query().Get("before") != "")
		fetchRemote := r.URL.Query().Get("fetchRemote") == "1"

		type messageRow struct {
			id, threadID, senderID, senderName, senderAvatarURL, body     string
			timestamp, sendStatus, deliveredAt, isEdited, isAdmin, unsent int64
			outgoing                                                      bool
			replyToID, replyToSenderName, replyToSnippet, mentions        string
		}
		scanRows := func(rows *sql.Rows, maxRows int) ([]messageRow, bool, error) {
			out := make([]messageRow, 0, maxRows)
			more := false
			for rows.Next() {
				var message messageRow
				if err := rows.Scan(&message.id, &message.threadID, &message.senderID, &message.senderName, &message.senderAvatarURL, &message.body, &message.timestamp, &message.outgoing, &message.sendStatus, &message.deliveredAt, &message.isEdited, &message.isAdmin, &message.replyToID, &message.replyToSenderName, &message.replyToSnippet, &message.mentions, &message.unsent); err != nil {
					rows.Close()
					return nil, false, err
				}
				out = append(out, message)
				if len(out) > maxRows {
					more = true
					out = out[:maxRows]
					break
				}
			}
			if err := rows.Err(); err != nil {
				rows.Close()
				return nil, false, err
			}
			if err := rows.Close(); err != nil {
				return nil, false, err
			}
			return out, more, nil
		}
		queryCachedPage := func() ([]messageRow, bool, bool, error) {
			if hasAround {
				afterCap := limit / 2
				afterRowsRaw, err := messengermessages.QueryAfter(r.Context(), state.db, threadID, around, aroundID, afterCap+1)
				if err != nil {
					return nil, false, false, err
				}
				afterRows, moreAfter, err := scanRows(afterRowsRaw, afterCap)
				if err != nil {
					return nil, false, false, err
				}
				for i, j := 0, len(afterRows)-1; i < j; i, j = i+1, j-1 {
					afterRows[i], afterRows[j] = afterRows[j], afterRows[i]
				}
				beforeCap := limit - len(afterRows)
				if beforeCap < 1 {
					beforeCap = 1
				}
				beforeRowsRaw, err := messengermessages.QueryAtOrBefore(r.Context(), state.db, threadID, around, aroundID, beforeCap+1)
				if err != nil {
					return nil, false, false, err
				}
				beforeRows, moreBefore, err := scanRows(beforeRowsRaw, beforeCap)
				if err != nil {
					return nil, false, false, err
				}
				combined := make([]messageRow, 0, len(afterRows)+len(beforeRows))
				combined = append(combined, afterRows...)
				combined = append(combined, beforeRows...)
				return combined, moreBefore, moreAfter, nil
			}
			rows, err := messengermessages.QueryPage(r.Context(), state.db, threadID, before, beforeID, limit+1)
			if err != nil {
				return nil, false, false, err
			}
			out, more, err := scanRows(rows, limit)
			return out, more, false, err
		}

		baseMessages, hasMoreCached, hasMoreAfter, err := queryCachedPage()
		if err != nil {
			http.Error(w, "database unavailable", http.StatusInternalServerError)
			return
		}

		state.mu.RLock()
		connectionStatus := state.status
		selfUserID := state.userID
		hasFetchOverride := state.historyFetchOverride != nil
		state.mu.RUnlock()
		if connectionStatus == "" {
			connectionStatus = "disconnected"
		}

		restoreRequired := false
		if isOlderPage && fetchRemote && len(baseMessages) == 0 && (connectionStatus == "connected" || hasFetchOverride) {
			avail, availErr := msgstore.ReadMessageHistoryAvailability(r.Context(), state.db, threadID)
			if availErr == nil && (avail.HasMoreBefore == nil || *avail.HasMoreBefore) {
				fetchCtx, cancel := context.WithTimeout(r.Context(), 35*time.Second)
				res := ensureThreadHistoryFetch(fetchCtx, state, state.db, threadID, beforeID, before)
				cancel()
				if res.err != nil {
					http.Error(w, "Messenger history fetch failed", http.StatusBadGateway)
					return
				}
				if res.restoreRequired {
					restoreRequired = true
				} else {
					baseMessages, hasMoreCached, hasMoreAfter, err = queryCachedPage()
					if err != nil {
						http.Error(w, "database unavailable", http.StatusInternalServerError)
						return
					}
				}
			}
		}
		messageIDs := make([]string, len(baseMessages))
		for i, message := range baseMessages {
			messageIDs[i] = message.id
		}
		metadata, err := loadMessageMetadata(r.Context(), state.db, messageIDs)
		if err != nil {
			http.Error(w, "message metadata read failed", http.StatusInternalServerError)
			return
		}
		if beforeID == "" && r.URL.Query().Get("before") == "" && len(baseMessages) > 0 {
			latest := baseMessages[0]
			needsPreview := strings.TrimSpace(latest.body) == "..." || strings.TrimSpace(latest.body) == "…"
			if strings.TrimSpace(latest.body) == "" && len(metadata[latest.id].Attachments) == 0 {
				needsPreview = true
			}
			if incompleteLinkPreview(metadata[latest.id].Attachments) {
				needsPreview = true
			}
			if needsPreview {
				scheduleLinkPreviewRecovery(state, r.PathValue("threadID"))
			}
		}
		// Resolve old replies whose quote was never persisted. Restrict lookup to
		// this conversation, including when the original is outside this page.
		replyTargets := make([]string, 0)
		allReplyTargets := make([]string, 0)
		for _, message := range baseMessages {
			if message.replyToID != "" {
				allReplyTargets = append(allReplyTargets, message.replyToID)
			}
			if message.replyToID != "" && (message.replyToSnippet == "" || message.replyToSnippet == "[Attachment]") {
				replyTargets = append(replyTargets, message.replyToID)
			}
		}
		mediaLabels, err := loadReplyMediaLabels(r.Context(), state.db, r.PathValue("threadID"), replyTargets)
		if err != nil {
			http.Error(w, "reply data read failed", http.StatusInternalServerError)
			return
		}
		for i := range baseMessages {
			if label := mediaLabels[baseMessages[i].replyToID]; label != "" &&
				(baseMessages[i].replyToSnippet == "" || baseMessages[i].replyToSnippet == "[Attachment]") {
				baseMessages[i].replyToSnippet = label
			}
		}

		quoteAttachments, err := loadReplyAttachments(r.Context(), state, threadID, allReplyTargets, selfUserID, metadata)
		if err != nil {
			http.Error(w, "reply attachments unavailable", http.StatusInternalServerError)
			return
		}

		messageRefs := make([]pageMessageRef, len(baseMessages))
		for i, message := range baseMessages {
			messageRefs[i] = pageMessageRef{id: message.id, timestamp: message.timestamp}
		}
		readReceiptsByMessage := loadReadReceiptsForPage(r.Context(), state.db, threadID, messageRefs)
		if selfUserID == 0 {
			if row := state.db.QueryRowContext(r.Context(), `SELECT value FROM backend_meta WHERE key='messenger_user_id'`); row != nil {
				var stored string
				if err := row.Scan(&stored); err == nil {
					selfUserID, _ = strconv.ParseInt(stored, 10, 64)
				}
			}
		}
		maxDeliveredWatermark := loadMaxDeliveredWatermark(r.Context(), state.db, threadID, selfUserID)
		pollsByMessage, err := loadPollsForMessages(r.Context(), state.db, messageIDs, selfUserID)
		if err != nil {
			http.Error(w, "poll data read failed", http.StatusInternalServerError)
			return
		}
		pinned := make(map[string]bool)
		if len(messageIDs) > 0 {
			pinArgs := make([]any, 0, len(messageIDs)+1)
			pinArgs = append(pinArgs, threadID)
			for _, id := range messageIDs {
				pinArgs = append(pinArgs, id)
			}
			placeholders := strings.TrimSuffix(strings.Repeat("?,", len(messageIDs)), ",")
			pinRows, err := state.db.QueryContext(r.Context(), `SELECT message_id FROM pinned_messages WHERE thread_id=? AND message_id IN (`+placeholders+`)`, pinArgs...)
			if err != nil {
				http.Error(w, "pin data unavailable", http.StatusInternalServerError)
				return
			}
			for pinRows.Next() {
				var id string
				if err := pinRows.Scan(&id); err != nil {
					pinRows.Close()
					http.Error(w, "pin data unavailable", http.StatusInternalServerError)
					return
				}
				pinned[id] = true
			}
			if err := pinRows.Err(); err != nil {
				pinRows.Close()
				http.Error(w, "pin data unavailable", http.StatusInternalServerError)
				return
			}
			pinRows.Close()
		}
		_, encrypted, routingErr := loadThreadRoutingFlags(r.Context(), state.db, r.PathValue("threadID"))
		messages := make([]map[string]any, 0, len(baseMessages))
		for _, message := range baseMessages {
			if message.unsent != 0 {
				entry := map[string]any{
					"id":          message.id,
					"threadID":    message.threadID,
					"senderID":    message.senderID,
					"senderName":  message.senderName,
					"body":        "",
					"timestamp":   message.timestamp,
					"outgoing":    message.outgoing,
					"reactions":   []any{},
					"attachments": []any{},
					"isUnsent":    true,
				}
				if message.senderAvatarURL != "" {
					entry["senderAvatarURL"] = message.senderAvatarURL
				}
				messages = append(messages, entry)
				continue
			}
			item := metadata[message.id]
			entry := map[string]any{
				"id":          message.id,
				"threadID":    message.threadID,
				"senderID":    message.senderID,
				"senderName":  message.senderName,
				"body":        message.body,
				"timestamp":   message.timestamp,
				"outgoing":    message.outgoing,
				"reactions":   item.Reactions,
				"attachments": item.Attachments,
			}
			if pinned[message.id] {
				entry["isPinned"] = true
			}
			if routingErr == nil && !encrypted && message.sendStatus != 1 && pollsByMessage[message.id].PollID == 0 && message.isAdmin == 0 {
				entry["canForward"] = true
			}
			if message.isAdmin != 0 {
				entry["isAdmin"] = true
			}
			if message.isEdited != 0 {
				entry["isEdited"] = true
			}
			if message.senderAvatarURL != "" {
				entry["senderAvatarURL"] = message.senderAvatarURL
			}
			if len(item.ReactionDetails) > 0 {
				entry["reactionDetails"] = item.ReactionDetails
			}
			if message.replyToID != "" || message.replyToSnippet != "" {
				if selfUserID > 0 && message.replyToSenderName == strconv.FormatInt(selfUserID, 10) {
					message.replyToSenderName = "You"
				}
				reply := map[string]any{
					"senderName": message.replyToSenderName,
					"snippet":    message.replyToSnippet,
				}
				if a := quoteAttachments[message.replyToID]; a != nil {
					if a["kind"] == "link" {
						reply["snippet"] = a["url"]
					} else {
						reply["attachment"] = a
					}
				}
				if message.replyToID != "" {
					reply["targetID"] = message.replyToID
				}
				entry["replyTo"] = reply
			}
			if message.outgoing && message.sendStatus > 0 {
				if message.sendStatus == 1 {
					entry["deliveryStatus"] = "sending"
				} else if message.deliveredAt > 0 || (maxDeliveredWatermark > 0 && message.timestamp <= maxDeliveredWatermark) {
					entry["deliveryStatus"] = "delivered"
				} else {
					entry["deliveryStatus"] = "sent"
				}
			}
			if receipts := readReceiptsByMessage[message.id]; len(receipts) > 0 {
				entry["readReceipts"] = receipts
			}
			if poll, ok := pollsByMessage[message.id]; ok {
				entry["poll"] = poll
			}
			if parsedMentions := deserializeMentions(message.mentions); len(parsedMentions) > 0 {
				entry["mentions"] = parsedMentions
			}
			messages = append(messages, entry)
		}
		availability, err := msgstore.ReadMessageHistoryAvailability(r.Context(), state.db, threadID)
		if err != nil {
			http.Error(w, "message history status unavailable", http.StatusInternalServerError)
			return
		}
		if restoreRequired {
			availability.State = "restore_required"
			availability.HasMoreBefore = nil
		}
		// Proactively prefetch the next upstream batch when local SQLite cache is exhausted.
		if !hasMoreCached && len(baseMessages) > 0 && !restoreRequired &&
			(availability.HasMoreBefore == nil || *availability.HasMoreBefore) {
			oldest := baseMessages[len(baseMessages)-1]
			scheduleThreadHistoryPrefetch(state, state.db, threadID, oldest.id, oldest.timestamp)
		}
		if !isOlderPage && !hasAround && routingErr == nil && !encrypted {
			setActiveNonE2EEThread(state, threadID)
			scheduleHeadGapRecovery(state, threadID, false)
		}
		response := map[string]any{
			"messages":         messages,
			"hasMoreCached":    hasMoreCached,
			"hasMoreAfter":     hasMoreAfter,
			"historyState":     availability.State,
			"hasMoreBefore":    availability.HasMoreBefore,
			"connectionStatus": connectionStatus,
		}
		if !isOlderPage {
			response["theme"] = readThemeResponse(r.Context(), state.db, threadID)
			response["threadEmoji"] = readThreadEmoji(r.Context(), state.db, threadID)
		}
		writeJSON(w, response)
	})
}

// loadReplyMediaLabels resolves media-only originals without exposing messages
// from another thread or the contents of revoked messages.
func loadReplyMediaLabels(ctx context.Context, db *sql.DB, threadID string, ids []string) (map[string]string, error) {
	labels := make(map[string]string)
	if len(ids) == 0 {
		return labels, nil
	}
	args := []any{threadID}
	for _, id := range ids {
		args = append(args, id)
	}
	placeholders := strings.TrimSuffix(strings.Repeat("?,", len(ids)), ",")
	rows, err := db.QueryContext(ctx, `SELECT m.id, m.sticker_id, COALESCE(a.attachment_kind,''), COALESCE(a.mime_type,'')
		FROM messages m LEFT JOIN message_attachments a ON a.message_id=m.id
		WHERE m.thread_id=? AND m.unsent=0 AND m.id IN (`+placeholders+`)`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var id, kind, mimeType string
		var stickerID int64
		if err := rows.Scan(&id, &stickerID, &kind, &mimeType); err != nil {
			return nil, err
		}
		if stickerID != 0 {
			labels[id] = "[Sticker]"
			continue
		}
		if kind == "" && mimeType != "" {
			kind = syncdata.InferAttachmentKind(mimeType, "file")
		}
		if kind != "" && labels[id] == "" {
			labels[id] = replyMediaLabel(kind)
		}
	}
	return labels, rows.Err()
}

// Resolve quote media only from this thread, including originals outside the page.
// Pre-fetched page metadata is reused to avoid querying the same rows twice.
func loadReplyAttachments(ctx context.Context, state *messengerRuntime, thread string, ids []string, owner int64, cachedMetadata map[string]messageMetadata) (map[string]map[string]any, error) {
	result := make(map[string]map[string]any)
	if len(ids) == 0 {
		return result, nil
	}
	args := []any{thread}
	seen := make(map[string]bool)
	for _, id := range ids {
		if !seen[id] {
			seen[id] = true
			args = append(args, id)
		}
	}
	placeholders := strings.TrimSuffix(strings.Repeat("?,", len(args)-1), ",")
	rows, err := state.db.QueryContext(ctx, `SELECT id,sticker_id FROM messages WHERE thread_id=? AND unsent=0 AND id IN (`+placeholders+`)`, args...)
	if err != nil {
		return nil, err
	}
	originals := make([]string, 0)
	missingMetadata := make([]string, 0)
	stickers := make(map[string]int64)
	for rows.Next() {
		var id string
		var sticker int64
		if err := rows.Scan(&id, &sticker); err != nil {
			rows.Close()
			return nil, err
		}
		originals = append(originals, id)
		stickers[id] = sticker
		if _, ok := cachedMetadata[id]; !ok {
			missingMetadata = append(missingMetadata, id)
		}
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	metadata := cachedMetadata
	if len(missingMetadata) > 0 {
		fetched, fetchErr := loadMessageMetadata(ctx, state.db, missingMetadata)
		if fetchErr != nil {
			return nil, fetchErr
		}
		metadata = make(map[string]messageMetadata, len(cachedMetadata)+len(fetched))
		for k, v := range cachedMetadata {
			metadata[k] = v
		}
		for k, v := range fetched {
			metadata[k] = v
		}
	}
	for _, id := range originals {
		for _, a := range metadata[id].Attachments {
			kind, _ := a["kind"].(string)
			url, _ := a["url"].(string)
			if (kind == "image" || kind == "sticker" || kind == "link") && url != "" {
				result[id] = a
				break
			}
		}
		if result[id] == nil && stickers[id] > 0 {
			if sticker, ok := state.cachedPackSticker(owner, strconv.FormatInt(stickers[id], 10)); ok && sticker.URL != "" {
				result[id] = map[string]any{"id": strconv.FormatInt(stickers[id], 10), "kind": "sticker", "url": sticker.URL}
			}
		}
	}
	return result, nil
}
