package zalo

import (
	"context"
	"encoding/json"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/amrakk/zcago/api"
	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

func (s *state) send(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	id, typ, ok := parseThread(key)
	var in struct {
		RequestID string        `json:"requestID"`
		Body      string        `json:"body"`
		ReplyTo   string        `json:"replyTo"`
		Mentions  []textMention `json:"mentions,omitempty"`
	}
	if !decode(w, r, &in) {
		return
	}
	if !ok || in.RequestID == "" || len(in.RequestID) > 128 || strings.TrimSpace(in.Body) == "" || len(in.Body) > 16000 {
		http.Error(w, "Invalid message", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	var quote *api.SendMessageQuote
	var quoteName string
	if in.ReplyTo != "" {
		if len(in.ReplyTo) > 128 {
			http.Error(w, "Reply target unavailable", 409)
			return
		}
		var raw string
		var d model.TMessage
		metaOK := s.db.QueryRowContext(r.Context(), "SELECT data FROM zalo_message_meta WHERE account=? AND thread=? AND message=?", account, key, in.ReplyTo).Scan(&raw) == nil &&
			json.Unmarshal([]byte(raw), &d) == nil && d.MsgID != ""
		if metaOK {
			msgType := d.MsgType
			if msgType == "" {
				msgType = "webchat"
			}
			content := d.Content
			if content.String == nil && content.Attachment == nil {
				fallback := quoteFallbackSnippet(msgType)
				content.String = &fallback
			}
			quote = &api.SendMessageQuote{MsgID: d.MsgID, CliMsgID: d.CliMsgID, MsgType: msgType, UIDFrom: d.UIDFrom, Content: content, PropertyExt: d.PropertyExt, TS: d.TS, TTL: d.TTL}
			quoteName = d.DName
			if d.UIDFrom == account {
				quoteName = "You"
			} else if quoteName == "" {
				quoteName = d.UIDFrom
			}
		} else {
			// Synced/imported messages (e.g. phone sync v2, ZLZip, legacy import) may exist only in zalo_messages.
			var sender, name, body string
			var ts int64
			var outgoing int
			if s.db.QueryRowContext(r.Context(), "SELECT sender, name, body, ts, outgoing FROM zalo_messages WHERE account=? AND thread=? AND id=?", account, key, in.ReplyTo).Scan(&sender, &name, &body, &ts, &outgoing) != nil {
				http.Error(w, "Reply target unavailable", 409)
				return
			}
			if sender == "" {
				if outgoing != 0 {
					sender = account
				} else {
					sender = id
				}
			}
			quoteBody := strings.TrimSpace(body)
			if quoteBody == "" {
				quoteBody = "[Attachment]"
			}
			quote = &api.SendMessageQuote{
				MsgID:   in.ReplyTo,
				MsgType: "webchat",
				UIDFrom: sender,
				Content: model.Content{String: &quoteBody},
				TS:      strconv.FormatInt(ts, 10),
			}
			quoteName = name
			if sender == account {
				quoteName = "You"
			} else if quoteName == "" {
				quoteName = sender
			}
		}
	}
	// Include the quote target in the idempotency comparison without changing the displayed body.
	res, err := s.db.ExecContext(r.Context(), "INSERT OR IGNORE INTO zalo_sends(account,request_id,thread,body,state,reply_to,created_at) VALUES(?,?,?,?,'pending',?,?)", account, in.RequestID, key, in.Body, in.ReplyTo, time.Now().UnixMilli())
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	n, _ := res.RowsAffected()
	if n == 0 {
		var oldKey, body, state, msgID, replyTo string
		if s.db.QueryRowContext(r.Context(), "SELECT thread,body,state,message_id,reply_to FROM zalo_sends WHERE account=? AND request_id=?", account, in.RequestID).Scan(&oldKey, &body, &state, &msgID, &replyTo) != nil || oldKey != key || body != in.Body || replyTo != in.ReplyTo {
			http.Error(w, "Request ID conflict", 409)
			return
		}
		httpapi.WriteJSON(w, map[string]string{"state": state, "messageID": msgID})
		return
	}
	var zaloMentions []model.TMention
	if typ == model.ThreadTypeGroup && len(in.Mentions) > 0 {
		for _, m := range in.Mentions {
			if m.Length <= 0 || m.Offset < 0 {
				continue
			}
			if m.Type == "everyone" {
				zaloMentions = append(zaloMentions, model.TMention{UID: model.MentionAllUID, Pos: m.Offset, Len: m.Length, Type: model.MentionAll})
			} else if m.UserID != "" {
				zaloMentions = append(zaloMentions, model.TMention{UID: m.UserID, Pos: m.Offset, Len: m.Length, Type: model.MentionEach})
			}
		}
	}
	response, sendErr := c.SendMessage(r.Context(), id, typ, api.MessageContent{Msg: in.Body, Quote: quote, Mentions: zaloMentions})
	state, msgID := "uncertain", ""
	if sendErr == nil && response != nil && response.Message != nil && response.Message.MsgID != "" {
		state = "sent"
		msgID = response.Message.MsgID
	}
	saveCtx, saveCancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer saveCancel()
	_, err = s.db.ExecContext(saveCtx, "UPDATE zalo_sends SET state=?,message_id=? WHERE account=? AND request_id=?", state, msgID, account, in.RequestID)
	if err != nil {
		http.Error(w, "Send confirmation could not be saved", 502)
		return
	}
	if state == "sent" {
		s.mu.RLock()
		sameAccount := s.account == account
		name := s.name
		s.mu.RUnlock()
		if !sameAccount {
			httpapi.WriteJSON(w, map[string]string{"state": state, "messageID": msgID})
			return
		}
		d := model.TMessage{MsgID: msgID, UIDFrom: account, IDTo: id, DName: name, TS: strconv.FormatInt(time.Now().UnixMilli(), 10), Content: model.Content{String: &in.Body}}
		if quote != nil {
			n, _ := strconv.ParseInt(quote.MsgID, 10, 64)
			quoteSnippet := ""
			if quote.Content.String != nil {
				quoteSnippet = *quote.Content.String
			} else if quote.Content.Attachment != nil {
				quoteSnippet = quote.Content.Attachment.Title
				if quoteSnippet == "" {
					quoteSnippet = quoteFallbackSnippet(quote.MsgType)
				}
			} else {
				quoteSnippet = quoteFallbackSnippet(quote.MsgType)
			}
			d.Quote = &model.TQuote{OwnerID: quote.UIDFrom, GlobalMsgID: n, FromD: quoteName, Msg: quoteSnippet}
		}
		if typ == model.ThreadTypeGroup {
			gm := model.TGroupMessage{TMessage: d}
			for i := range zaloMentions {
				tm := zaloMentions[i]
				gm.Mentions = append(gm.Mentions, &tm)
			}
			s.saveMessage(account, model.NewGroupMessage(account, gm), true, false)
		} else {
			s.saveMessage(account, model.NewUserMessage(account, d), false, false)
		}
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": state, "messageID": msgID})
}

func quoteFallbackSnippet(msgType string) string {
	switch {
	case strings.HasPrefix(msgType, "chat.photo"):
		return "[Photo]"
	case strings.HasPrefix(msgType, "chat.video"):
		return "[Video]"
	case strings.HasPrefix(msgType, "chat.sticker"):
		return "[Sticker]"
	case strings.HasPrefix(msgType, "chat.voice"):
		return "[Voice]"
	case strings.HasPrefix(msgType, "chat.gif"):
		return "[GIF]"
	case msgType == "share.file", msgType == "share.fil:", msgType == "chat.file", msgType == "chat.share.file":
		return "[File]"
	default:
		return "[Attachment]"
	}
}
