package messenger

import (
	"context"
	"database/sql"
	"log"
	"messenger-native/backend/internal/domain"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	syncdata "messenger-native/backend/internal/providers/messenger/syncdata"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/whatsmeow/proto/waCommon"
	waTypes "go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
)

type e2eeAttachmentRecord struct {
	ObjectID        string
	Kind            string // "image" | "video" | "audio" | "file" | "sticker"
	MediaType       string // "image" | "video" | "audio" | "document"
	ServerMediaType string // "image" | "video" | "gif" | "audio" | "sticker" | "file"
	ReceiverFetchID string
	LinkURL         string
	LinkDescription string
	Filename        string
	MimeType        string
	DirectPath      string
	MediaKey        []byte
	FileSHA256      []byte
	FileEncSHA256   []byte
	Width           int64
	Height          int64
	FileSize        int64
}

func handleRealtimeE2EEMessage(state *messengerRuntime, userID int64, evt *events.FBMessage) {
	if evt == nil || evt.Info.ID == "" || evt.Info.Chat.User == "" {
		return
	}
	threadID := evt.Info.Chat.User
	senderID := evt.Info.Sender.User
	if senderID == "" {
		senderID = strconv.FormatInt(userID, 10)
	}
	timestamp := evt.Info.Timestamp.UnixMilli()
	if timestamp <= 0 {
		timestamp = time.Now().UnixMilli()
	}
	outgoing := evt.Info.IsFromMe || senderID == strconv.FormatInt(userID, 10)
	isGroup := evt.Info.Chat.Server == waTypes.GroupServer

	consumer := evt.GetConsumerApplication()
	if appData := consumer.GetPayload().GetApplicationData(); appData != nil {
		if revoke := appData.GetRevoke(); revoke != nil {
			targetID := revoke.GetKey().GetID()
			if targetID == "" {
				targetID = evt.Info.ID
			}
			applyRealtimeE2EERevoke(state, userID, threadID, targetID)
			return
		}
	}
	if content := consumer.GetPayload().GetContent(); content != nil {
		if reaction := content.GetReactionMessage(); reaction != nil {
			targetID := reaction.GetKey().GetID()
			if targetID != "" {
				applyRealtimeE2EEReaction(state, userID, threadID, targetID, senderID, reaction.GetText())
			}
			return
		}
		if edit := content.GetEditMessage(); edit != nil && edit.GetMessage() != nil {
			targetID := edit.GetKey().GetID()
			if targetID != "" {
				applyRealtimeE2EEEditWithMentions(state, userID, threadID, targetID, edit.GetMessage())
			}
			return
		}
	}

	body, mentionsJSON, attachments := extractFBMessageContentWithMentions(consumer, evt.Message)
	if body == "" && len(attachments) == 0 {
		return
	}
	snippet := body
	if snippet == "" && len(attachments) > 0 {
		if preview, _, _ := domain.InferMessagePreview(body, attachments[0].Kind, attachments[0].Filename); preview != "" {
			snippet = preview
		} else {
			snippet = "[Attachment]"
		}
	}

	replyToID, replyToSenderID, replySnippet := encryptedReplyMetadata(evt)

	ctx, cancel := context.WithTimeout(context.WithValue(context.Background(), accountIDContextKey{}, strconv.FormatInt(userID, 10)), 15*time.Second)
	defer cancel()
	tx, err := state.db.BeginTx(ctx, nil)
	if err != nil {
		return
	}
	defer tx.Rollback()
	var storedAccountID string
	if err := tx.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key='messenger_user_id'`).Scan(&storedAccountID); err != nil || storedAccountID != strconv.FormatInt(userID, 10) {
		return
	}
	initialReadAt := int64(0)
	if outgoing {
		initialReadAt = timestamp
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO threads (id, title, snippet, updated_at, unread, folder, last_read_at, is_group, is_e2ee) VALUES (?, '', ?, ?, ?, 'inbox', ?, ?, 1) ON CONFLICT(id) DO UPDATE SET snippet=CASE WHEN excluded.updated_at >= threads.updated_at OR (excluded.updated_at >= 1000000000000 AND excluded.updated_at/1000 >= threads.updated_at/1000) OR threads.snippet='' THEN excluded.snippet ELSE threads.snippet END, updated_at=MAX(threads.updated_at, excluded.updated_at), last_read_at=CASE WHEN excluded.last_read_at > 0 THEN MAX(threads.last_read_at, excluded.last_read_at) ELSE threads.last_read_at END, unread=CASE WHEN excluded.unread=1 AND excluded.updated_at > threads.last_read_at AND excluded.updated_at >= threads.updated_at THEN 1 WHEN excluded.last_read_at > 0 AND (excluded.updated_at >= threads.updated_at OR (excluded.updated_at >= 1000000000000 AND excluded.updated_at/1000 >= threads.updated_at/1000)) THEN 0 ELSE threads.unread END`, threadID, snippet, timestamp, !outgoing, initialReadAt, isGroup); err != nil {
		return
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, reply_to_id, reply_to_sender_id, reply_to_snippet) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET sender_id=excluded.sender_id, body=CASE WHEN messages.unsent=1 OR excluded.body='' THEN messages.body ELSE excluded.body END, timestamp=excluded.timestamp, outgoing=excluded.outgoing, reply_to_id=CASE WHEN excluded.reply_to_id!='' THEN excluded.reply_to_id ELSE messages.reply_to_id END, reply_to_sender_id=CASE WHEN excluded.reply_to_sender_id!='' THEN excluded.reply_to_sender_id ELSE messages.reply_to_sender_id END, reply_to_snippet=CASE WHEN excluded.reply_to_snippet!='' THEN excluded.reply_to_snippet ELSE messages.reply_to_snippet END`, evt.Info.ID, threadID, senderID, body, timestamp, outgoing, replyToID, replyToSenderID, replySnippet); err != nil {
		return
	}
	if err := syncdata.PersistMessageMentions(ctx, tx, evt.Info.ID, mentionsJSON); err != nil {
		return
	}
	if !outgoing && senderID != "" && senderID != strconv.FormatInt(userID, 10) && timestamp > 0 && schema.TxTableExists(ctx, tx, "thread_read_receipts") {
		_, _ = tx.ExecContext(ctx, `INSERT INTO thread_read_receipts (thread_id, contact_id, read_at) VALUES (?, ?, ?) ON CONFLICT(thread_id, contact_id) DO UPDATE SET read_at=MAX(thread_read_receipts.read_at, excluded.read_at)`, threadID, senderID, timestamp)
	}
	if senderID != "" && senderID != strconv.FormatInt(userID, 10) && schema.TxTableExists(ctx, tx, "thread_participants") {
		_, _ = tx.ExecContext(ctx, `INSERT OR IGNORE INTO thread_participants (thread_id, contact_id, nickname) VALUES (?, ?, '')`, threadID, senderID)
	}
	for index, att := range attachments {
		attachmentID := att.ObjectID
		if att.Kind == "link" {
			attachmentID = evt.Info.ID + ":link:" + strconv.Itoa(index)
		} else if attachmentID == "" {
			attachmentID = evt.Info.ID + ":" + strconv.Itoa(index)
		}
		playableURL := ""
		if att.ReceiverFetchID != "" {
			playableURL = "receiver-fetch://" + att.ReceiverFetchID
		}
		if err := persistE2EEAttachment(ctx, tx, attachmentID, evt.Info.ID, playableURL, att); err != nil {
			return
		}
	}
	if err := refreshThreadSnippet(ctx, tx, threadID); err != nil {
		return
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID); err != nil {
		return
	}
	if _, err := tx.ExecContext(ctx, `DELETE FROM sync_events WHERE sequence <= COALESCE((SELECT MAX(sequence) - 10000 FROM sync_events), 0)`); err != nil {
		return
	}
	if err := tx.Commit(); err != nil {
		return
	}
	if state.events != nil {
		state.events.Notify()
	}
	go hydrateMissingContactsAsync(state)
}

func applyRealtimeE2EERevoke(state *messengerRuntime, userID int64, threadID, targetID string) {
	ctx, cancel := context.WithTimeout(context.WithValue(context.Background(), accountIDContextKey{}, strconv.FormatInt(userID, 10)), 10*time.Second)
	defer cancel()
	_ = persistLocalThreadMutation(ctx, state.db, state.events, threadID, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, `DELETE FROM message_attachments WHERE message_id=?`, targetID); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `UPDATE messages SET body='', unsent=1 WHERE id=? AND thread_id=?`, targetID, threadID); err != nil {
			return err
		}
		return refreshThreadSnippet(ctx, tx, threadID)
	})
}

func applyRealtimeE2EEReaction(state *messengerRuntime, userID int64, threadID, targetID, actorID, emoji string) {
	ctx, cancel := context.WithTimeout(context.WithValue(context.Background(), accountIDContextKey{}, strconv.FormatInt(userID, 10)), 10*time.Second)
	defer cancel()
	selfStr := strconv.FormatInt(userID, 10)
	_ = persistLocalThreadMutation(ctx, state.db, state.events, threadID, func(tx *sql.Tx) error {
		if strings.TrimSpace(emoji) == "" {
			_, err := tx.ExecContext(ctx, `DELETE FROM reactions WHERE message_id=? AND actor_id=?`, targetID, actorID)
			return err
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO reactions (message_id, actor_id, emoji, count) VALUES (?, ?, ?, 1) ON CONFLICT(message_id, actor_id) DO UPDATE SET emoji=excluded.emoji`, targetID, actorID, emoji); err != nil {
			return err
		}
		if actorID != "" && actorID != selfStr && schema.TxTableExists(ctx, tx, "thread_read_receipts") {
			var msgTs int64
			if err := tx.QueryRowContext(ctx, `SELECT timestamp FROM messages WHERE id=? AND thread_id=? LIMIT 1`, targetID, threadID).Scan(&msgTs); err == nil && msgTs > 0 {
				log.Printf("messenger_read_receipt source=e2ee_reaction thread=%s read_at=%d", threadID, msgTs)
				_, _ = tx.ExecContext(ctx, `INSERT INTO thread_read_receipts (thread_id, contact_id, read_at) VALUES (?, ?, ?) ON CONFLICT(thread_id, contact_id) DO UPDATE SET read_at=MAX(thread_read_receipts.read_at, excluded.read_at)`, threadID, actorID, msgTs)
			}
		}
		return nil
	})
}

func applyRealtimeE2EEEdit(state *messengerRuntime, userID int64, threadID, targetID, newText string) {
	text := newText
	applyRealtimeE2EEEditWithMentions(state, userID, threadID, targetID, &waCommon.MessageText{Text: &text})
}

func applyRealtimeE2EEEditWithMentions(state *messengerRuntime, userID int64, threadID, targetID string, msg *waCommon.MessageText) {
	if msg == nil {
		return
	}
	rawText := msg.GetText()
	trimmed := strings.TrimSpace(rawText)
	mentionsJSON := serializeEncryptedMentions(msg, rawText, trimmed)
	ctx, cancel := context.WithTimeout(context.WithValue(context.Background(), accountIDContextKey{}, strconv.FormatInt(userID, 10)), 10*time.Second)
	defer cancel()
	_ = persistLocalThreadMutation(ctx, state.db, state.events, threadID, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, `UPDATE messages SET body=?,is_edited=1 WHERE id=? AND thread_id=?`, trimmed, targetID, threadID); err != nil {
			return err
		}
		if err := syncdata.ReplaceMessageMentions(ctx, tx, targetID, mentionsJSON); err != nil {
			return err
		}
		return refreshThreadSnippet(ctx, tx, threadID)
	})
}

func handleRealtimeE2EEGroupInfo(state *messengerRuntime, userID int64, evt *events.GroupInfo) {
	if state == nil || state.db == nil || evt == nil || evt.JID.User == "" {
		return
	}
	threadID := evt.JID.User
	ctx, cancel := context.WithTimeout(context.WithValue(context.Background(), accountIDContextKey{}, strconv.FormatInt(userID, 10)), 10*time.Second)
	defer cancel()
	tx, err := state.db.BeginTx(ctx, nil)
	if err != nil {
		return
	}
	defer tx.Rollback()
	var storedAccountID string
	if err := tx.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key='messenger_user_id'`).Scan(&storedAccountID); err != nil || storedAccountID != strconv.FormatInt(userID, 10) {
		return
	}
	if evt.Name != nil && strings.TrimSpace(evt.Name.Name) != "" {
		_, _ = tx.ExecContext(ctx, `UPDATE threads SET title=? WHERE id=?`, strings.TrimSpace(evt.Name.Name), threadID)
	}
	for _, member := range evt.Join {
		if member.User != "" {
			_, _ = tx.ExecContext(ctx, `INSERT OR IGNORE INTO thread_participants (thread_id, contact_id, nickname) VALUES (?, ?, '')`, threadID, member.User)
		}
	}
	for _, member := range evt.Leave {
		if member.User != "" {
			_, _ = tx.ExecContext(ctx, `DELETE FROM thread_participants WHERE thread_id=? AND contact_id=?`, threadID, member.User)
		}
	}
	_, _ = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, threadID)
	_, _ = tx.ExecContext(ctx, `DELETE FROM sync_events WHERE sequence <= COALESCE((SELECT MAX(sequence) - 10000 FROM sync_events), 0)`)
	if err := tx.Commit(); err != nil {
		return
	}
	if state.events != nil {
		state.events.Notify()
	}
	go hydrateMissingContactsAsync(state)
}

func handleRealtimeE2EEChatPresence(state *messengerRuntime, userID int64, evt *events.ChatPresence) {
	if state == nil || state.db == nil || evt == nil || evt.Chat.User == "" {
		return
	}
	senderID := evt.Sender.User
	if senderID == "" {
		senderID = evt.Chat.User
	}
	if senderID == strconv.FormatInt(userID, 10) {
		return
	}
	threadID := evt.Chat.User
	ctx, cancel := context.WithTimeout(context.WithValue(context.Background(), accountIDContextKey{}, strconv.FormatInt(userID, 10)), 10*time.Second)
	defer cancel()
	if exists, _ := schema.TableExists(ctx, state.db, "backend_meta"); exists {
		var storedAccountID string
		if err := state.db.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key='messenger_user_id'`).Scan(&storedAccountID); err != nil || storedAccountID != strconv.FormatInt(userID, 10) {
			return
		}
	}
	if evt.State == waTypes.ChatPresencePaused {
		_, _ = state.db.ExecContext(ctx, `DELETE FROM typing_indicators WHERE thread_id=? AND sender_id=?`, threadID, senderID)
	} else {
		_, _ = state.db.ExecContext(ctx, `INSERT INTO typing_indicators (thread_id, sender_id, expires_at) VALUES (?, ?, ?) ON CONFLICT(thread_id, sender_id) DO UPDATE SET expires_at=excluded.expires_at`, threadID, senderID, time.Now().Add(8*time.Second).UnixMilli())
	}
	_, _ = state.db.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, "typing:"+threadID)
	_, _ = state.db.ExecContext(ctx, `DELETE FROM sync_events WHERE sequence <= COALESCE((SELECT MAX(sequence) - 10000 FROM sync_events), 0)`)
	if state.events != nil {
		state.events.Notify()
	}
}

func handleRealtimeE2EEReceipt(state *messengerRuntime, userID int64, evt *events.Receipt) {
	if state == nil || state.db == nil || evt == nil || evt.Chat.User == "" {
		return
	}
	threadID := evt.Chat.User
	selfStr := strconv.FormatInt(userID, 10)
	receiptAt := evt.Timestamp.UnixMilli()
	if receiptAt <= 0 {
		receiptAt = time.Now().UnixMilli()
	}
	ctx, cancel := context.WithTimeout(context.WithValue(context.Background(), accountIDContextKey{}, strconv.FormatInt(userID, 10)), 10*time.Second)
	defer cancel()

	switch evt.Type {
	case waTypes.ReceiptTypeDelivered:
		if evt.Sender.User == "" || evt.Sender.User == selfStr || len(evt.MessageIDs) == 0 {
			return
		}
		_ = persistLocalThreadMutation(ctx, state.db, state.events, threadID, func(tx *sql.Tx) error {
			for _, msgID := range evt.MessageIDs {
				if msgID == "" {
					continue
				}
				if _, err := tx.ExecContext(ctx, `UPDATE messages SET delivered_at = CASE WHEN delivered_at = 0 THEN ? ELSE MIN(delivered_at, ?) END WHERE id = ? AND thread_id = ? AND outgoing = 1`, receiptAt, receiptAt, msgID, threadID); err != nil {
					return err
				}
			}
			return nil
		})
	case waTypes.ReceiptTypeRead, waTypes.ReceiptTypeReadSelf:
		_ = persistLocalThreadMutation(ctx, state.db, state.events, threadID, func(tx *sql.Tx) error {
			effectiveReadAt := receiptAt
			if len(evt.MessageIDs) > 0 {
				args := make([]any, 0, len(evt.MessageIDs)+1)
				args = append(args, threadID)
				placeholders := make([]string, 0, len(evt.MessageIDs))
				for _, msgID := range evt.MessageIDs {
					if msgID == "" {
						continue
					}
					args = append(args, string(msgID))
					placeholders = append(placeholders, "?")
				}
				if len(placeholders) > 0 {
					var maxMsgTs int64
					query := `SELECT COALESCE(MAX(timestamp), 0) FROM messages WHERE thread_id=? AND id IN (` + strings.Join(placeholders, ",") + `)`
					if err := tx.QueryRowContext(ctx, query, args...).Scan(&maxMsgTs); err == nil && maxMsgTs > effectiveReadAt {
						effectiveReadAt = maxMsgTs
					}
				}
			}
			if evt.Type == waTypes.ReceiptTypeReadSelf || evt.Sender.User == "" || evt.Sender.User == selfStr {
				if schema.TxColumnExists(ctx, tx, "threads", "updated_at") {
					_, err := tx.ExecContext(ctx, `UPDATE threads SET unread=0, last_read_at=MAX(last_read_at, ?, CASE WHEN ? >= 1000000000000 AND ?/1000 >= updated_at/1000 THEN updated_at ELSE 0 END) WHERE id=?`, effectiveReadAt, effectiveReadAt, effectiveReadAt, threadID)
					return err
				}
				_, err := tx.ExecContext(ctx, `UPDATE threads SET unread=0, last_read_at=MAX(last_read_at, ?) WHERE id=?`, effectiveReadAt, threadID)
				return err
			}
			log.Printf("messenger_read_receipt source=e2ee thread=%s read_at=%d", threadID, effectiveReadAt)
			_, err := tx.ExecContext(ctx, `INSERT INTO thread_read_receipts (thread_id, contact_id, read_at) VALUES (?, ?, ?) ON CONFLICT(thread_id, contact_id) DO UPDATE SET read_at=MAX(thread_read_receipts.read_at, excluded.read_at)`, threadID, evt.Sender.User, effectiveReadAt)
			return err
		})
	}
}
