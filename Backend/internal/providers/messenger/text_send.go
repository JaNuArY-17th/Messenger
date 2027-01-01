package messenger

import (
	"context"
	"database/sql"
	"errors"
	syncdata "messenger-native/backend/internal/providers/messenger/syncdata"
	"strconv"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waCommon"
	wa "go.mau.fi/whatsmeow/proto/waConsumerApplication"
	meta "go.mau.fi/whatsmeow/proto/waMsgApplication"
	"go.mau.fi/whatsmeow/types"
)

type textSend struct {
	request, body, replyID, replyBody, mentionsJSON string
	thread, self, replySender, otid                 int64
	mentions                                        []textMention
}
type sendAck struct {
	state, id string
	timestamp int64
}

func lightspeedAck(resp *table.LSTable, otid int64) sendAck {
	if resp != nil {
		key := strconv.FormatInt(otid, 10)
		for _, m := range resp.LSReplaceOptimsiticMessage {
			if m.OfflineThreadingId == key {
				if ts, err := methods.ParseMessageID(m.MessageId); err == nil && ts > 0 {
					return sendAck{"sent", m.MessageId, ts}
				}
			}
		}
		for _, f := range resp.LSMarkOptimisticMessageFailed {
			if f.OTID == key {
				return sendAck{state: "failed"}
			}
		}
		// LSHandleFailedTask and missing confirmations do not prove non-delivery.
	}
	return sendAck{state: "uncertain"}
}

func (s textSend) encryptedPayload(group bool) (types.JID, *wa.ConsumerApplication, *meta.MessageApplication_Metadata) {
	server := types.MessengerServer
	if group {
		server = types.GroupServer
	}
	target := types.NewJID(strconv.FormatInt(s.thread, 10), server)
	msgText := &waCommon.MessageText{Text: &s.body}
	applyEncryptedMentions(msgText, s.mentions)
	content := &wa.ConsumerApplication_Content{Content: &wa.ConsumerApplication_Content_MessageText{MessageText: msgText}}
	app := &wa.ConsumerApplication{Payload: &wa.ConsumerApplication_Payload{Payload: &wa.ConsumerApplication_Payload_Content{Content: content}}}
	md := &meta.MessageApplication_Metadata{}
	if s.replyID != "" {
		participant := types.NewJID(strconv.FormatInt(s.replySender, 10), types.MessengerServer).String()
		md.QuotedMessage = &meta.MessageApplication_Metadata_QuotedMessage{StanzaID: &s.replyID, Participant: &participant}
	}
	return target, app, md
}

func (s textSend) sendEncrypted(ctx context.Context, client *whatsmeow.Client, group bool) sendAck {
	if client == nil || !client.IsConnected() || !client.IsLoggedIn() {
		return sendAck{state: "failed"}
	}
	target, app, md := s.encryptedPayload(group)
	// Match mautrix-meta's web stanza platform bits.
	id := strconv.FormatInt(s.otid&^(0x1f<<17), 10)
	resp, err := client.SendFBMessage(ctx, target, app, md, whatsmeow.SendRequestExtra{ID: id})
	return encryptedAck(id, resp, err)
}

func encryptedAck(id string, resp whatsmeow.SendResponse, err error) sendAck {
	if errors.Is(err, whatsmeow.ErrServerReturnedError) {
		return sendAck{state: "failed"}
	}
	if err != nil || id == "" || resp.ID != id {
		return sendAck{state: "uncertain"}
	}
	ts := resp.Timestamp.UnixMilli()
	if ts <= 0 {
		ts = time.Now().UnixMilli()
	}
	return sendAck{"sent", id, ts}
}

// Persist the server identity and the outbox transition together, even if the
// caller disconnected after dispatch. An echo may already have inserted the ID.
func (s textSend) save(ctx context.Context, db *sql.DB, ack sendAck) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if ack.state == "sent" {
		if err = syncdata.PersistMessageWithReply(ctx, tx, ack.id, s.thread, s.self, s.body, ack.timestamp, 2, s.self, s.replyID, s.replySender, s.replyBody); err != nil {
			return err
		}
		if err = syncdata.PersistMessageMentions(ctx, tx, ack.id, s.mentionsJSON); err != nil {
			return err
		}
		tid := strconv.FormatInt(s.thread, 10)
		if _, err = tx.ExecContext(ctx, `UPDATE threads SET snippet=CASE WHEN updated_at<=? OR (? >= 1000000000000 AND ?/1000 >= updated_at/1000) OR snippet='' THEN ? ELSE snippet END, unread=CASE WHEN updated_at<=? OR (? >= 1000000000000 AND ?/1000 >= updated_at/1000) THEN 0 ELSE unread END, last_read_at=MAX(last_read_at, ?, CASE WHEN ? >= 1000000000000 AND ?/1000 >= updated_at/1000 THEN updated_at ELSE 0 END), updated_at=MAX(updated_at, ?) WHERE id=?`, ack.timestamp, ack.timestamp, ack.timestamp, s.body, ack.timestamp, ack.timestamp, ack.timestamp, ack.timestamp, ack.timestamp, ack.timestamp, ack.timestamp, tid); err != nil {
			return err
		}
		if _, err = tx.ExecContext(ctx, `INSERT INTO sync_events(thread_id) VALUES (?)`, tid); err != nil {
			return err
		}
	}
	if _, err = tx.ExecContext(ctx, `UPDATE outbox SET state=?,message_id=? WHERE request_id=?`, ack.state, ack.id, s.request); err != nil {
		return err
	}
	return tx.Commit()
}
