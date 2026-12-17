package messenger

import (
	"context"
	"database/sql"
	"errors"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	msgstore "messenger-native/backend/internal/providers/messenger/storage/messages"
	"strconv"
	"strings"

	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"go.mau.fi/whatsmeow"
	armadillo "go.mau.fi/whatsmeow/proto"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/proto/waMsgApplication"
	waTypes "go.mau.fi/whatsmeow/types"
)

// E2EE (encrypted) variants of the message-action routes.
//
// The pinned mautrix-meta connector (pkg/connector/handlematrix.go) splits
// every message action into a Lightspeed branch (ExecuteTasks) and an E2EE
// branch (whatsmeow SendFBMessage with a ConsumerApplication stanza):
//
//   - reaction add/remove: ConsumerApplication_ReactionMessage  (handlematrix.go:333, :385)
//   - edit:                ConsumerApplication_Content_EditMessage (handlematrix.go:502)
//   - unsend for everyone: ConsumerApplication_ApplicationData_Revoke (handlematrix.go:540)
//
// The E2EE branches identify the target message with a rebuilt MessageKey
// (connector messageIDToWAKey, events.go:427). This file provides the shared
// pieces so the edit/unsend/reaction routes can serve encrypted threads the
// same way they serve Lightspeed threads.

// e2eeActionSender is the subset of *whatsmeow.Client the E2EE message-action
// routes use. Overridden in tests via messengerRuntime.e2eeActionSenderOverride;
// nil means use state.waClient.
type e2eeActionSender interface {
	SendFBMessage(ctx context.Context, to waTypes.JID, message armadillo.RealMessageApplicationSub, metadata *waMsgApplication.MessageApplication_Metadata, extra ...whatsmeow.SendRequestExtra) (whatsmeow.SendResponse, error)
}

// messageActionContext carries everything the message-action routes need to
// decide between the Lightspeed (ExecuteTasks) and the E2EE (whatsmeow) path.
type messageActionContext struct {
	id        string
	threadID  string
	senderID  string
	body      string
	timestamp int64
	outgoing  bool
	isGroup   bool
	encrypted bool
}

// loadMessageActionContext resolves a message's thread routing context. The
// encrypted flag mirrors the text-send route (main.go POST /v1/messages): a
// thread counts as encrypted when threads.is_e2ee is set or when its ID is a
// hybrid WA thread. The hybrid mapping table is optional in older schemas, so
// it is guarded the same way sync_store.go guards it. sql.ErrNoRows is
// returned when the message is unknown.
func loadMessageActionContext(ctx context.Context, db *sql.DB, messageID string) (*messageActionContext, error) {
	query := `SELECT m.id, m.thread_id, m.sender_id, m.body, m.timestamp, m.outgoing,
		COALESCE(t.is_group, 0), COALESCE(t.is_e2ee, 0), 0
		FROM messages m LEFT JOIN threads t ON t.id = m.thread_id
		WHERE m.id = ?`
	if exists, err := msgstore.TableExistsInDB(ctx, db, "hybrid_thread_mappings"); err == nil && exists {
		query = `SELECT m.id, m.thread_id, m.sender_id, m.body, m.timestamp, m.outgoing,
			COALESCE(t.is_group, 0), COALESCE(t.is_e2ee, 0),
			COALESCE((SELECT 1 FROM hybrid_thread_mappings hm WHERE hm.wa_thread_jid = t.id LIMIT 1), 0)
			FROM messages m LEFT JOIN threads t ON t.id = m.thread_id
			WHERE m.id = ?`
	}
	var (
		row           messageActionContext
		isGroup, isEE int
		hybrid        int
	)
	err := db.QueryRowContext(ctx, query, messageID).Scan(
		&row.id, &row.threadID, &row.senderID, &row.body, &row.timestamp, &row.outgoing,
		&isGroup, &isEE, &hybrid)
	if err != nil {
		return nil, err
	}
	row.isGroup = isGroup != 0
	row.encrypted = isEE != 0 || hybrid != 0
	return &row, nil
}

// loadThreadRoutingFlags resolves the group/encrypted flags for a thread using
// the same predicate as the text-send route. Used by the quick-reaction route,
// which picks the newest message before the thread context is known.
func loadThreadRoutingFlags(ctx context.Context, db *sql.DB, threadID string) (isGroup, encrypted bool, err error) {
	query := `SELECT COALESCE(is_group, 0), COALESCE(is_e2ee, 0), 0 FROM threads WHERE id = ?`
	if exists, tblErr := msgstore.TableExistsInDB(ctx, db, "hybrid_thread_mappings"); tblErr == nil && exists {
		query = `SELECT COALESCE(is_group, 0), COALESCE(is_e2ee, 0),
			COALESCE((SELECT 1 FROM hybrid_thread_mappings hm WHERE hm.wa_thread_jid = threads.id LIMIT 1), 0)
			FROM threads WHERE id = ?`
	}
	var isGroupInt, isEE, hybrid int
	if err = db.QueryRowContext(ctx, query, threadID).Scan(&isGroupInt, &isEE, &hybrid); err != nil {
		return false, false, err
	}
	return isGroupInt != 0, isEE != 0 || hybrid != 0, nil
}

// e2eeChatJID resolves the chat JID for an E2EE thread. Thread IDs are the WA
// thread ID user part — the same value the text-send route parses and feeds
// into text_send.go encryptedPayload to build the target JID.
func e2eeChatJID(threadID string, isGroup bool) (waTypes.JID, error) {
	if _, err := strconv.ParseInt(threadID, 10, 64); err != nil {
		return waTypes.JID{}, errors.New("thread ID is not a valid Messenger ID")
	}
	server := waTypes.MessengerServer
	if isGroup {
		server = waTypes.GroupServer
	}
	return waTypes.NewJID(threadID, server), nil
}

// buildE2EEMessageKey rebuilds the WhatsApp message key for a locally cached
// message, mirroring the connector's messageIDToWAKey (pinned mautrix-meta
// pkg/connector/events.go:427): RemoteJID is the chat JID, ID is the message
// ID, FromMe reports whether the *target* message was sent by us (reactions
// may target other people's messages), and group chats additionally carry the
// sender as Participant.
//
// The backend stores sender IDs without a server part; Messenger user JIDs use
// the msgr server (pinned messagix e2ee-register.go:132-135, and the device
// JID this backend registers in history.go), so the participant JID is built
// with MessengerServer.
func buildE2EEMessageKey(chatJID waTypes.JID, messageID, targetSenderID string, selfID int64, isGroup bool) (*waCommon.MessageKey, error) {
	if messageID == "" {
		return nil, errors.New("message ID is required")
	}
	fromMe := targetSenderID != "" && targetSenderID == strconv.FormatInt(selfID, 10)
	remoteJID, id := chatJID.String(), messageID
	key := &waCommon.MessageKey{RemoteJID: &remoteJID, ID: &id, FromMe: &fromMe}
	if isGroup {
		if targetSenderID == "" {
			return nil, errors.New("group message sender is unknown")
		}
		participant := waTypes.NewJID(targetSenderID, waTypes.MessengerServer).String()
		key.Participant = &participant
	}
	return key, nil
}

// sendE2EEActionStanza sends a built ConsumerApplication stanza over the E2EE
// client and classifies the outcome with the same rules as the text-send path
// (text_send.go encryptedAck): server error => failed, transport error or a
// response whose ID does not match => uncertain, matching response => sent.
func sendE2EEActionStanza(ctx context.Context, sender e2eeActionSender, chatJID waTypes.JID, app *waConsumerApplication.ConsumerApplication) sendAck {
	// Same stanza ID derivation as text_send.sendEncrypted and the connector's
	// makeWAMessageID (handlematrix.go:70): epoch ID with the web platform bits
	// cleared.
	otid := methods.GenerateEpochID()
	id := strconv.FormatInt(otid&^(0x1f<<17), 10)
	resp, err := sender.SendFBMessage(ctx, chatJID, app, nil, whatsmeow.SendRequestExtra{ID: id})
	return encryptedAck(id, resp, err)
}

func wrapE2EEContent(content *waConsumerApplication.ConsumerApplication_Content) *waConsumerApplication.ConsumerApplication {
	return &waConsumerApplication.ConsumerApplication{
		Payload: &waConsumerApplication.ConsumerApplication_Payload{
			Payload: &waConsumerApplication.ConsumerApplication_Payload_Content{Content: content},
		},
	}
}

func wrapE2EEApplicationData(data *waConsumerApplication.ConsumerApplication_ApplicationData) *waConsumerApplication.ConsumerApplication {
	return &waConsumerApplication.ConsumerApplication{
		Payload: &waConsumerApplication.ConsumerApplication_Payload{
			Payload: &waConsumerApplication.ConsumerApplication_Payload_ApplicationData{ApplicationData: data},
		},
	}
}

// e2eeEditStanza mirrors connector HandleMatrixEdit (handlematrix.go:502):
// a ConsumerApplication_Content_EditMessage carrying the new plain text.
func e2eeEditStanza(key *waCommon.MessageKey, newText string, timestampMS int64) *waConsumerApplication.ConsumerApplication {
	text := newText
	return wrapE2EEContent(&waConsumerApplication.ConsumerApplication_Content{
		Content: &waConsumerApplication.ConsumerApplication_Content_EditMessage{
			EditMessage: &waConsumerApplication.ConsumerApplication_EditMessage{
				Key:         key,
				Message:     &waCommon.MessageText{Text: &text},
				TimestampMS: &timestampMS,
			},
		},
	})
}

// e2eeRevokeStanza mirrors connector HandleMatrixMessageRemove
// (handlematrix.go:540): the revoke travels as application data, not content
// (connector wrapRevoke, handlematrix.go:294).
func e2eeRevokeStanza(key *waCommon.MessageKey) *waConsumerApplication.ConsumerApplication {
	return wrapE2EEApplicationData(&waConsumerApplication.ConsumerApplication_ApplicationData{
		ApplicationContent: &waConsumerApplication.ConsumerApplication_ApplicationData_Revoke{
			Revoke: &waConsumerApplication.ConsumerApplication_RevokeMessage{Key: key},
		},
	})
}

// e2eeReactionStanza mirrors connector HandleMatrixReaction (handlematrix.go:333)
// and HandleMatrixReactionRemove (:385): an empty emoji text removes the
// reaction.
func e2eeReactionStanza(key *waCommon.MessageKey, emoji string, timestampMS int64) *waConsumerApplication.ConsumerApplication {
	return wrapE2EEContent(&waConsumerApplication.ConsumerApplication_Content{
		Content: &waConsumerApplication.ConsumerApplication_Content_ReactionMessage{
			ReactionMessage: &waConsumerApplication.ConsumerApplication_ReactionMessage{
				Key:               key,
				Text:              &emoji,
				SenderTimestampMS: &timestampMS,
			},
		},
	})
}

// applyLocalE2EEReaction mirrors the realtime echo handler
// (history.go applyRealtimeE2EEReaction) so local reaction state is consistent
// immediately after a confirmed E2EE reaction; the echo applies the same
// idempotent update when it arrives.
func applyLocalE2EEReaction(ctx context.Context, db *sql.DB, notifier *eventstore.Notifier, threadID, messageID, actorID, emoji string) error {
	return persistLocalThreadMutation(ctx, db, notifier, threadID, func(tx *sql.Tx) error {
		if strings.TrimSpace(emoji) == "" {
			_, err := tx.ExecContext(ctx, `DELETE FROM reactions WHERE message_id=? AND actor_id=?`, messageID, actorID)
			return err
		}
		_, err := tx.ExecContext(ctx, `INSERT INTO reactions (message_id, actor_id, emoji, count) VALUES (?, ?, ?, 1) ON CONFLICT(message_id, actor_id) DO UPDATE SET emoji=excluded.emoji`, messageID, actorID, emoji)
		return err
	})
}

// e2eeSenderForActions resolves the connected E2EE (whatsmeow) client for the
// given account, or the test override. Mirrors the guards the text-send path
// applies before sendEncrypted (text_send.go:66).
func (state *messengerRuntime) e2eeSenderForActions(userID int64) (e2eeActionSender, bool) {
	state.mu.RLock()
	defer state.mu.RUnlock()
	if state.e2eeActionSenderOverride != nil {
		return state.e2eeActionSenderOverride, true
	}
	waClient, owner := state.waClient, state.waClientUserID
	if owner != userID || waClient == nil || !waClient.IsConnected() || !waClient.IsLoggedIn() {
		return nil, false
	}
	return waClient, true
}
