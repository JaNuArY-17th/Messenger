package zalo

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/domain"
)

func mapMessage(m model.Message, group bool, account string) (string, message, bool) {
	var d model.TMessage
	switch v := m.(type) {
	case model.UserMessage:
		d = v.Data
	case model.GroupMessage:
		d = v.Data.TMessage
		group = true
	default:
		return "", message{}, false
	}
	id := d.IDTo
	if group {
		id = strings.TrimPrefix(strings.TrimPrefix(id, "g-"), "g")
	}
	if !group && d.UIDFrom != account {
		id = d.UIDFrom
	}
	if id == "" || d.MsgID == "" {
		return "", message{}, false
	}
	ts, _ := strconv.ParseInt(d.TS, 10, 64)
	if ts > 0 && ts < 100000000000 {
		ts *= 1000
	}
	body := ""
	if d.Content.String != nil {
		body = *d.Content.String
	} else if d.Content.Raw != nil {
		body = string(d.Content.Raw)
	} else if d.Content.Other != nil {
		raw, _ := json.Marshal(d.Content.Other)
		if _, _, ok := parseZaloRich(string(raw)); ok {
			body = string(raw)
		} else if d.Content.Attachment != nil {
			body = d.Content.Attachment.Title
		} else {
			body = "Zalo message"
		}
	} else if d.Content.Attachment != nil {
		body = d.Content.Attachment.Title
		if body == "" {
			body = "Attachment"
		}
	} else {
		body = "Zalo message"
	}
	name := d.DName
	if name == "" {
		name = d.UIDFrom
	}
	out := message{ID: d.MsgID, SenderID: d.UIDFrom, SenderName: name, Body: body, Timestamp: ts, Outgoing: d.UIDFrom == account || m.IsSelf(), Attachments: []attachment{}, MsgType: d.MsgType}
	isDedicatedMedia := strings.HasPrefix(d.MsgType, "chat.photo") || strings.HasPrefix(d.MsgType, "chat.video") || d.MsgType == "share.fil:" || d.MsgType == "share.file" || d.MsgType == "chat.file" || d.MsgType == "chat.share.file"
	if d.MsgType != "chat.undo" && !isDedicatedMedia {
		if title, cards, ok := parseZaloRich(body); ok {
			out.Body = title
			out.Attachments = cards

		}
	}
	if d.MsgType == "chat.undo" {
		out.Body = recalledMessageText
		out.Recalled = true
		return threadKey(id, group), out, true
	}
	if len(out.Attachments) > 0 {
		// Structured cards already contain their own destinations.
	} else if d.MsgType == "chat.link" || d.MsgType == "chat.lin:" || d.MsgType == "share.link" {
		if a := d.Content.Attachment; a != nil {
			if u, e := url.Parse(a.Href); e == nil && (u.Scheme == "https" || u.Scheme == "http") && u.Hostname() != "" {
				out.Attachments = append(out.Attachments, attachment{ID: d.MsgID, Kind: "link", URL: a.Href, Title: a.Title})
				if out.Body == a.Title {
					out.Body = ""
				}
			}
		}
	} else if strings.HasPrefix(d.MsgType, "chat.photo") || strings.HasPrefix(d.MsgType, "chat.video") {
		kind := "image"
		if strings.HasPrefix(d.MsgType, "chat.video") {
			kind = "video"
		}
		full, preview := zaloMediaURLs(d.Content)
		if full != "" {
			ratio := zaloMediaAspectRatio(d.Content)
			attParams := ""
			if d.Content.Attachment != nil {
				attParams = d.Content.Attachment.Params
			}
			pgID, pgIdx, pgTotal := extractPhotoLayout(attParams, d.Content.Other)
			out.Attachments = append(out.Attachments, attachment{
				ID:              d.MsgID,
				Kind:            kind,
				URL:             full,
				PreviewURL:      preview,
				AspectRatio:     ratio,
				PhotoGroupID:    pgID,
				PhotoGroupIndex: pgIdx,
				PhotoGroupTotal: pgTotal,
			})
			out.Body = ""
		} else {
			out.Body = "[Photo]"
			if kind == "video" {
				out.Body = "[Video]"
				if dur := extractDurationFromAttachment(d.Content.Attachment); dur > 0 {
					out.Body = "[Video " + formatDuration(dur) + "]"
				}
			}
		}
	} else if strings.HasPrefix(d.MsgType, "chat.gif") || strings.HasPrefix(d.MsgType, "chat.doodle") {
		full, preview := zaloMediaURLs(d.Content)
		if full != "" {
			ratio := zaloMediaAspectRatio(d.Content)
			out.Attachments = append(out.Attachments, attachment{ID: d.MsgID, Kind: "image", URL: full, PreviewURL: preview, AspectRatio: ratio})
			out.Body = ""
		} else if strings.HasPrefix(d.MsgType, "chat.gif") {
			out.Body = "[GIF]"
		} else {
			out.Body = "[Doodle]"
		}
	} else if strings.HasPrefix(d.MsgType, "chat.location") {
		attParams := ""
		if d.Content.Attachment != nil {
			attParams = d.Content.Attachment.Params
		}
		if locAtt, title, ok := parseZaloLocation(d.MsgID, body, d.Content.Other, attParams); ok {
			out.Attachments = append(out.Attachments, locAtt)
			out.Body = title
		} else if out.Body == "" || strings.HasPrefix(out.Body, "{") {
			out.Body = "[Location]"
		}
	} else if d.MsgType == "chat.list.action" || d.MsgType == "chat.ecard" || d.MsgType == "chat.webcontent" || d.MsgType == "chat.webcontent.v2" {
		if title, cardAtt, ok := parseZaloBoardCard(d.MsgID, body, d.Content.Other, d.MsgType); ok {
			out.Attachments = append(out.Attachments, cardAtt)
			out.Body = title
		}
	} else if strings.HasPrefix(d.MsgType, "chat.voice") {
		full, _ := zaloMediaURLs(d.Content)
		if full != "" {
			dur := extractDurationFromAttachment(d.Content.Attachment)
			out.Attachments = append(out.Attachments, attachment{ID: d.MsgID, Kind: "audio", URL: full, DurationMs: int(dur * 1000)})
			out.Body = ""
		} else {
			out.Body = voiceLabel(d)
		}
	} else if d.MsgType == "group.poll" || strings.Contains(d.MsgType, "poll") {
		if p := parseZaloPoll(body, d.Content.Other); p != nil {
			out.Poll = p
			out.Body = p.Question
		}
	} else if strings.HasPrefix(d.MsgType, "chat.call") || strings.Contains(d.MsgType, "voip") {
		out.Body = callCardLabel(d)
		out.MsgType = "chat.call"
	} else if d.MsgType == "share.fil:" || d.MsgType == "share.file" || d.MsgType == "chat.file" || d.MsgType == "chat.share.file" {
		f := fileAttachment(d.MsgID, d.Content)
		if isZaloVoiceHost(f.URL) {
			out.Body = voiceLabel(d)
		} else {
			if isZaloVideoURL(f.URL) {
				f.Kind = "video"
			}
			out.Attachments = append(out.Attachments, f)
			if out.Body == f.Title || out.Body == "Attachment" || out.Body == "Zalo message" || strings.HasPrefix(out.Body, "{") {
				out.Body = ""
			}
		}
	} else if strings.HasPrefix(d.MsgType, "chat.sticker") {
		attParams := ""
		if d.Content.Attachment != nil {
			attParams = d.Content.Attachment.Params
		}
		if info, ok := parseZaloSticker(body, d.Content.Other, attParams); ok {
			out.Attachments = append(out.Attachments, stickerAttachment(d.MsgID, info))
			out.Body = ""
		} else if out.Body == "" || out.Body == "Zalo message" || strings.HasPrefix(out.Body, "{") {
			out.Body = "[Sticker]"
		}
	} else if cateID, stickerID, ok := parseMobileStickerCode(out.Body); ok {
		out.Attachments = append(out.Attachments, stickerAttachment(d.MsgID, stickerInfo{
			ID:        stickerID,
			CateID:    cateID,
			Type:      7,
			StaticURL: stickerStaticURL(cateID, stickerID, ""),
		}))
		out.Body = ""
	} else if len(out.Attachments) == 0 && d.MsgType != "" && d.MsgType != "webchat" && d.MsgType != "chat.text" && d.MsgType != "chat.system" {
		if strings.TrimSpace(out.Body) == "" || out.Body == "Zalo message" {
			out.Body = "[Unsupported message — view on phone]"
			logUnknownMsgType(d.MsgType, d.Content.Other)
		}
	}
	if group && len(out.Attachments) == 0 && (out.MsgType == "" || out.MsgType == "webchat" || out.MsgType == "chat.system") {
		if isGroupNotice(out.Body, d.UIDFrom, d.DName) {
			out.MsgType = "chat.system"
		}
	}
	if r := replyFromQuote(d.Quote, account); r != nil {
		out.ReplyTo = r
	}
	return threadKey(id, group), out, true
}

func replyFromQuote(q *model.TQuote, account string) *reply {
	if !q.HasData() {
		return nil
	}
	name := strings.TrimSpace(q.FromD)
	ownerID := strings.TrimSpace(q.OwnerID)
	if ownerID != "" && account != "" && ownerID == account {
		name = "You"
	} else if name == "" {
		name = ownerID
	}
	target := ""
	if q.GlobalMsgID > 0 {
		target = strconv.FormatInt(q.GlobalMsgID, 10)
	} else if q.CliMsgID > 0 {
		target = strconv.FormatInt(q.CliMsgID, 10)
	}
	snippet := q.Msg
	if strings.TrimSpace(snippet) == "" {
		snippet = quotedAttachmentLabel(q.Attach)
	} else if _, ok := parseStrictStickerJSON(snippet); ok {
		snippet = "[Sticker]"
	}
	return &reply{
		SenderName: name,
		Snippet:    snippet,
		TargetID:   target,
		Attachment: quotedAttachmentPreview(q.Attach, target),
	}
}

func quotedAttachmentPreview(attach, targetID string) *attachment {
	trimmed := strings.TrimSpace(attach)
	if trimmed == "" || !strings.HasPrefix(trimmed, "{") {
		return nil
	}
	var m map[string]any
	if json.Unmarshal([]byte(trimmed), &m) != nil || len(m) == 0 {
		return nil
	}
	if hasStrictStickerFields(m) {
		return nil
	}
	href := richString(m["href"])
	if isZaloVoiceHost(href) || isZaloVideoURL(href) {
		return nil
	}
	pickTrusted := func(candidates ...string) string {
		for _, raw := range candidates {
			raw = strings.TrimSpace(raw)
			if raw == "" {
				continue
			}
			if u, err := url.Parse(raw); err == nil && trustedCDN(u) {
				return raw
			}
		}
		return ""
	}
	thumb := pickTrusted(richString(m["thumb"]), richString(m["thumbUrl"]))
	full := pickTrusted(richString(m["hdUrl"]), richString(m["oriUrl"]), richString(m["normalUrl"]), thumb)
	if full == "" {
		return nil
	}
	id := targetID
	if id == "" {
		id = "quote-media"
	}
	return &attachment{
		ID:         id,
		Kind:       "image",
		URL:        full,
		PreviewURL: thumb,
	}
}

func isNumericZaloID(s string) bool {
	if len(s) < 3 || len(s) > 32 {
		return false
	}
	for _, c := range s {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}
func outgoingZalo(m model.Message, d model.TMessage, account string) bool {
	return d.UIDFrom == account || m.IsSelf()
}
func messageData(m model.Message) (model.TGroupMessage, bool) {
	switch v := m.(type) {
	case model.UserMessage:
		return model.TGroupMessage{TMessage: v.Data}, true
	case model.GroupMessage:
		return v.Data, true
	default:
		return model.TGroupMessage{}, false
	}
}

var (
	errInvalidMessage = errors.New("invalid message")
	errInvalidThread  = errors.New("invalid thread")
)

func (s *state) saveMessage(account string, m model.Message, group bool, historical bool) (bool, error) {
	key, v, ok := mapMessage(m, group, account)
	if !ok || v.Timestamp <= 0 {
		return false, errInvalidMessage
	}
	if _, _, valid := parseThread(key); !valid {
		return false, errInvalidThread
	}
	// Incoming recall from someone else: mark original message in place instead of appending a new row.
	if v.MsgType == "chat.undo" {
		if data, ok := messageData(m); ok {
			rawBody := ""
			if data.Content.String != nil {
				rawBody = *data.Content.String
			} else if data.Content.Raw != nil {
				rawBody = string(data.Content.Raw)
			}
			for _, targetID := range recallTargets(rawBody, data.Content.Other) {
				var exists int
				if s.db.QueryRow("SELECT count(*) FROM zalo_messages WHERE account=? AND thread=? AND id=?", account, key, targetID).Scan(&exists) == nil && exists > 0 {
					_ = s.markMessageRecalled(context.Background(), account, key, targetID)
					return true, nil
				}
			}
		}
	}
	tx, err := s.db.Begin()
	if err != nil {
		return false, fmt.Errorf("begin message transaction: %w", err)
	}
	defer tx.Rollback()
	res, err := tx.Exec("INSERT OR IGNORE INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES(?,?,?,?,?,?,?,?,?)", account, key, v.ID, v.SenderID, v.SenderName, v.Body, v.Timestamp, v.Outgoing, v.Recalled)
	if err != nil {
		return false, fmt.Errorf("insert message: %w", err)
	}
	n, _ := res.RowsAffected()
	if n > 0 && !v.Recalled {
		if data, ok := messageData(m); ok {
			raw, e := json.Marshal(data.Content)
			if e != nil {
				return false, e
			}
			var str string
			if json.Unmarshal(raw, &str) == nil {
				raw = []byte(str)
			}
			if _, e = repairRichMessage(tx, account, key, v.ID, string(raw)); e != nil {
				return false, e
			}
		}
	}

	if n == 0 {
		var recalled bool
		if err := tx.QueryRow("SELECT recalled FROM zalo_messages WHERE account=? AND thread=? AND id=?", account, key, v.ID).Scan(&recalled); err != nil {
			return false, err
		}
		if recalled {
			return false, nil
		}
		if data, ok := messageData(m); ok {
			raw, e := json.Marshal(data.Content)
			if e == nil {
				var str string
				if json.Unmarshal(raw, &str) == nil {
					raw = []byte(str)
				}
				if _, e = repairRichMessage(tx, account, key, v.ID, string(raw)); e != nil {
					return false, e
				}
			}
		}
	}

	if _, _, rich := parseZaloRichContentFromMessage(m); n > 0 && v.Body != "" && !v.Recalled && (!rich || v.Outgoing) {
		_, _ = tx.Exec("INSERT INTO zalo_messages_fts(account,thread,id,body) VALUES(?,?,?,?)", account, key, v.ID, v.Body)
	}
	if data, ok := messageData(m); ok {
		// The SDK's quote decoder expects numeric owner IDs, while its encoder
		// emits strings. Store the preview separately from the quote target.
		data.Quote = nil
		raw, err := json.Marshal(data)
		if err != nil {
			return false, fmt.Errorf("encode message metadata: %w", err)
		}
		if _, err := tx.Exec("INSERT OR REPLACE INTO zalo_message_meta VALUES(?,?,?,?)", account, key, v.ID, string(raw)); err != nil {
			return false, fmt.Errorf("save message metadata: %w", err)
		}
	}
	if v.ReplyTo != nil {
		if raw, err := json.Marshal(v.ReplyTo); err == nil {
			if _, err = tx.Exec("INSERT OR REPLACE INTO zalo_message_replies VALUES(?,?,?,?)", account, key, v.ID, string(raw)); err != nil {
				return false, err
			}
		}
	}
	if len(v.Attachments) > 0 {
		for i := range v.Attachments {
			if v.Attachments[i].Kind == "sticker" && v.Attachments[i].PlayableURL != "" && v.Attachments[i].TotalFrames > 1 {
				if sid, err := strconv.Atoi(v.Attachments[i].ID); err == nil && sid > 0 {
					// Write through the open tx to avoid deadlocking on SetMaxOpenConns(1).
					cacheStickerInfoExec(context.Background(), tx, stickerInfo{
						ID:          sid,
						StaticURL:   v.Attachments[i].URL,
						SpriteURL:   v.Attachments[i].PlayableURL,
						TotalFrames: v.Attachments[i].TotalFrames,
						DurationMs:  v.Attachments[i].DurationMs,
					})
				}
			}
		}
		data, err := json.Marshal(v.Attachments)
		if err != nil {
			return false, err
		}
		if _, err = tx.Exec("INSERT OR REPLACE INTO zalo_message_media VALUES(?,?,?,?)", account, key, v.ID, string(data)); err != nil {
			return false, err
		}
	}
	title := v.SenderName
	avatar := ""
	if group || v.Outgoing {
		title = strings.TrimPrefix(strings.TrimPrefix(key, "g-"), "u-")
	}
	unread := n > 0 && !v.Outgoing && !historical
	if s.monitorOnly && historical && n > 0 && !v.Outgoing && !v.Recalled {
		var previous int64
		err := tx.QueryRow("SELECT updated FROM zalo_threads WHERE account=? AND id=?", account, key).Scan(&previous)
		if err == nil {
			unread = v.Timestamp > previous
		} else if errors.Is(err, sql.ErrNoRows) {
			// A newly discovered conversation may have no local baseline yet.
			unread = v.Timestamp > time.Now().Add(-24*time.Hour).UnixMilli()
		}
	}
	if !group {
		var contactName, contactAvatar string
		if tx.QueryRow("SELECT title,avatar FROM zalo_contacts WHERE account=? AND id=?", account, strings.TrimPrefix(key, "u-")).Scan(&contactName, &contactAvatar) == nil {
			title = contactName
			avatar = contactAvatar
		}
	}
	_, err = tx.Exec(`INSERT INTO zalo_threads(account,id,title,avatar,snippet,updated,unread,is_group) VALUES(?,?,?,?,?,?,?,?)
 ON CONFLICT(account,id) DO UPDATE SET snippet=CASE WHEN excluded.updated>=updated THEN excluded.snippet ELSE snippet END, updated=max(updated,excluded.updated), unread=CASE WHEN excluded.updated>=updated AND excluded.unread=1 THEN 1 ELSE unread END`, account, key, title, avatar, func() string {
		attKind, attName := "", ""
		if len(v.Attachments) > 0 {
			attKind, attName = v.Attachments[0].Kind, v.Attachments[0].Title
		}
		if preview, _, _ := domain.InferMessagePreview(v.Body, attKind, attName); preview != "" {
			return preview
		}
		return "Attachment"
	}(), v.Timestamp, unread, group)
	if err == nil && !historical && !v.Outgoing && v.SenderID != "" && v.SenderID != account && v.Timestamp > 0 {
		_, _ = tx.Exec(`INSERT INTO zalo_read_receipts(account,thread,contact_id,read_at) VALUES(?,?,?,?)
 ON CONFLICT(account,thread,contact_id) DO UPDATE SET read_at=MAX(zalo_read_receipts.read_at,excluded.read_at)`, account, key, v.SenderID, v.Timestamp)
	}
	if err != nil {
		return false, fmt.Errorf("save thread: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return false, fmt.Errorf("commit message: %w", err)
	}
	if n > 0 {
		s.revision.Add(1)
	}
	return n > 0, nil
}

// Resolve older quote targets from the same account and thread, even outside the page.
func (s *state) hydrateReplyAttachments(ctx context.Context, account, thread string, messages []message) error {
	ids := make(map[string]bool)
	args := []any{account, thread}
	contactIDs := make(map[string]bool)
	contactArgs := []any{account}
	for i := range messages {
		q := messages[i].ReplyTo
		if q == nil {
			continue
		}
		if q.TargetID != "" && !ids[q.TargetID] {
			ids[q.TargetID] = true
			args = append(args, q.TargetID)
		}
		if q.SenderName != "" && q.SenderName == account {
			q.SenderName = "You"
		} else if isNumericZaloID(q.SenderName) && !contactIDs[q.SenderName] {
			contactIDs[q.SenderName] = true
			contactArgs = append(contactArgs, q.SenderName)
		}
	}
	media := make(map[string]*attachment)
	recalled := make(map[string]bool)
	targetSenders := make(map[string]string)
	if len(ids) > 0 {
		placeholders := strings.TrimSuffix(strings.Repeat("?,", len(ids)), ",")
		rows, err := s.db.QueryContext(ctx, `SELECT m.id,m.recalled,m.sender,COALESCE(NULLIF(c.title,''),NULLIF(m.name,''),m.sender),m.outgoing,coalesce(v.attachments,'[]'),m.body,coalesce(meta.data,'null') FROM zalo_messages m
      LEFT JOIN zalo_contacts c ON c.account=m.account AND c.id=m.sender
      LEFT JOIN zalo_message_media v ON v.account=m.account AND v.thread=m.thread AND v.message=m.id
      LEFT JOIN zalo_message_meta meta ON meta.account=m.account AND meta.thread=m.thread AND meta.message=m.id
      WHERE m.account=? AND m.thread=? AND m.id IN (`+placeholders+`)`, args...)
		if err != nil {
			return err
		}
		defer rows.Close()
		type stickerSource struct{ id, body, meta string }
		var candidates []stickerSource
		for rows.Next() {
			var id, sender, resolvedName, raw, body, meta string
			var deleted, outgoing bool
			if err := rows.Scan(&id, &deleted, &sender, &resolvedName, &outgoing, &raw, &body, &meta); err != nil {
				return err
			}
			if outgoing || (sender != "" && sender == account) {
				targetSenders[id] = "You"
			} else if resolvedName != "" {
				targetSenders[id] = resolvedName
			}
			recalled[id] = deleted
			if deleted {
				continue
			}
			var items []attachment
			if json.Unmarshal([]byte(raw), &items) != nil {
				continue
			}
			for _, a := range items {
				if (a.Kind == "image" || a.Kind == "sticker" || a.Kind == "link") && a.URL != "" {
					copy := a
					media[id] = &copy
					break
				}
			}
			if media[id] == nil {
				candidates = append(candidates, stickerSource{id, body, meta})
			}
		}
		if err := rows.Err(); err != nil {
			return err
		}
		rows.Close()
		for _, source := range candidates {
			var original model.TGroupMessage
			_ = json.Unmarshal([]byte(source.meta), &original)
			body := source.body
			if original.Content.String != nil {
				body = *original.Content.String
			}
			params := ""
			if original.Content.Attachment != nil {
				params = original.Content.Attachment.Params
			}
			if info, ok := parseZaloSticker(body, original.Content.Other, params); ok {
				info = s.enrichStickerInfo(ctx, info)
				a := stickerAttachment(source.id, info)
				if a.URL != "" {
					media[source.id] = &a
				}
			}
		}
	}
	contactNames := make(map[string]string)
	if len(contactIDs) > 0 {
		placeholders := strings.TrimSuffix(strings.Repeat("?,", len(contactIDs)), ",")
		if cRows, err := s.db.QueryContext(ctx, "SELECT id, title FROM zalo_contacts WHERE account=? AND id IN ("+placeholders+")", contactArgs...); err == nil {
			for cRows.Next() {
				var cid, title string
				if cRows.Scan(&cid, &title) == nil && strings.TrimSpace(title) != "" {
					contactNames[cid] = strings.TrimSpace(title)
				}
			}
			cRows.Close()
		}
	}
	for i := range messages {
		q := messages[i].ReplyTo
		if q == nil {
			continue
		}
		if q.SenderName == "" || isNumericZaloID(q.SenderName) {
			if name := contactNames[q.SenderName]; name != "" {
				q.SenderName = name
			} else if name := targetSenders[q.TargetID]; name != "" {
				q.SenderName = name
			}
		}
		if recalled[q.TargetID] {
			q.Snippet = "[Message unsent]"
			q.Attachment = nil
			continue
		}
		if a := media[q.TargetID]; a != nil {
			if a.Kind == "link" {
				q.Snippet = a.URL
			} else {
				q.Attachment = a
			}
		}
	}
	return nil
}
