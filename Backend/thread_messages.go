package main

import (
	"net/http"
	"strconv"
)

// registerThreadMessagesRoute serves the cached message page for a thread.
// The handler body is extracted verbatim from main() (only the db reference
// now goes through state.db) so route-level integration tests can cover the
// unsent filter, the isEdited flag and the poll payload attachment.
func registerThreadMessagesRoute(mux *http.ServeMux, state *backendState) {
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
		rows, err := queryMessagePage(r.Context(), state.db, r.PathValue("threadID"), before, beforeID, limit+1)
		if err != nil {
			http.Error(w, "database unavailable", http.StatusInternalServerError)
			return
		}
		type messageRow struct {
			id, threadID, senderID, senderName, senderAvatarURL, body string
			timestamp, sendStatus, isEdited                           int64
			outgoing                                                  bool
			replyToID, replyToSenderName, replyToSnippet              string
		}
		baseMessages := make([]messageRow, 0, limit)
		hasMoreCached := false
		for rows.Next() {
			var message messageRow
			if err := rows.Scan(&message.id, &message.threadID, &message.senderID, &message.senderName, &message.senderAvatarURL, &message.body, &message.timestamp, &message.outgoing, &message.sendStatus, &message.isEdited, &message.replyToID, &message.replyToSenderName, &message.replyToSnippet); err != nil {
				rows.Close()
				http.Error(w, "database read failed", http.StatusInternalServerError)
				return
			}
			baseMessages = append(baseMessages, message)
			if len(baseMessages) > limit {
				hasMoreCached = true
				baseMessages = baseMessages[:limit]
				break
			}
		}
		if err := rows.Err(); err != nil {
			rows.Close()
			http.Error(w, "database read failed", http.StatusInternalServerError)
			return
		}
		if err := rows.Close(); err != nil {
			http.Error(w, "database read failed", http.StatusInternalServerError)
			return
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
		messageRefs := make([]pageMessageRef, len(baseMessages))
		for i, message := range baseMessages {
			messageRefs[i] = pageMessageRef{id: message.id, timestamp: message.timestamp}
		}
		readReceiptsByMessage := loadReadReceiptsForPage(r.Context(), state.db, r.PathValue("threadID"), messageRefs)
		var selfUserID int64
		if row := state.db.QueryRowContext(r.Context(), `SELECT value FROM backend_meta WHERE key='messenger_user_id'`); row != nil {
			var stored string
			if err := row.Scan(&stored); err == nil {
				selfUserID, _ = strconv.ParseInt(stored, 10, 64)
			}
		}
		pollsByMessage, err := loadPollsForMessages(r.Context(), state.db, messageIDs, selfUserID)
		if err != nil {
			http.Error(w, "poll data read failed", http.StatusInternalServerError)
			return
		}
		messages := make([]map[string]any, 0, len(baseMessages))
		for _, message := range baseMessages {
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
				reply := map[string]any{
					"senderName": message.replyToSenderName,
					"snippet":    message.replyToSnippet,
				}
				if message.replyToID != "" {
					reply["targetID"] = message.replyToID
				}
				entry["replyTo"] = reply
			}
			if message.outgoing && message.sendStatus > 0 {
				switch message.sendStatus {
				case 1:
					entry["deliveryStatus"] = "sending"
				case 2:
					entry["deliveryStatus"] = "sent"
				default:
					entry["deliveryStatus"] = "delivered"
				}
			}
			if receipts := readReceiptsByMessage[message.id]; len(receipts) > 0 {
				entry["readReceipts"] = receipts
			}
			if poll, ok := pollsByMessage[message.id]; ok {
				entry["poll"] = poll
			}
			messages = append(messages, entry)
		}
		state.mu.RLock()
		connectionStatus := state.status
		state.mu.RUnlock()
		if connectionStatus == "" {
			connectionStatus = "disconnected"
		}
		availability, err := readMessageHistoryAvailability(r.Context(), state.db, r.PathValue("threadID"))
		if err != nil {
			http.Error(w, "message history status unavailable", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]any{
			"theme":            readThemeResponse(r.Context(), state.db, r.PathValue("threadID")),
			"messages":         messages,
			"hasMoreCached":    hasMoreCached,
			"historyState":     availability.State,
			"hasMoreBefore":    availability.HasMoreBefore,
			"connectionStatus": connectionStatus,
		})
	})
}
