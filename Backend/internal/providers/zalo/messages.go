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

	"github.com/amrakk/zcago"
	"github.com/amrakk/zcago/listener"
	"github.com/amrakk/zcago/model"
	"github.com/amrakk/zcago/session"
)

type thread struct {
	Members   []avatarMember `json:"members,omitempty"`
	ID        string         `json:"id"`
	Title     string         `json:"title"`
	AvatarURL string         `json:"avatarURL"`
	Snippet   string         `json:"snippet"`
	UpdatedAt int64          `json:"updatedAt"`
	Unread    bool           `json:"unread"`
	IsGroup   bool           `json:"isGroup"`
	Muted     bool           `json:"muted"`
	Pinned    bool           `json:"pinned"`
}
type avatarMember struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	AvatarURL string `json:"avatarURL"`
}
type attachment struct {
	Title       string  `json:"title,omitempty"`
	FileSize    int64   `json:"fileSize,omitempty"`
	ID          string  `json:"id"`
	Kind        string  `json:"kind"`
	URL         string  `json:"url"`
	PreviewURL  string  `json:"previewURL,omitempty"`
	AspectRatio float64 `json:"aspectRatio,omitempty"`
}
type reply struct {
	SenderName string `json:"senderName"`
	Snippet    string `json:"snippet"`
	TargetID   string `json:"targetID"`
}
type textMention struct {
	UserID string `json:"userID"`
	Offset int    `json:"offset"`
	Length int    `json:"length"`
	Type   string `json:"type"`
}
type message struct {
	ReplyTo     *reply        `json:"replyTo,omitempty"`
	Attachments []attachment  `json:"attachments"`
	Mentions    []textMention `json:"mentions,omitempty"`
	ID          string        `json:"id"`
	SenderID    string        `json:"senderID"`
	SenderName  string        `json:"senderName"`
	Body        string        `json:"body"`
	Timestamp   int64         `json:"timestamp"`
	Outgoing    bool          `json:"outgoing"`
}

func initSchema(db *sql.DB) error {
	_, err := db.Exec(`
 CREATE TABLE IF NOT EXISTS zalo_session(id INTEGER PRIMARY KEY,credentials TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS zalo_threads(account TEXT NOT NULL,id TEXT NOT NULL,title TEXT NOT NULL DEFAULT '',avatar TEXT NOT NULL DEFAULT '',snippet TEXT NOT NULL DEFAULT '',updated INTEGER NOT NULL DEFAULT 0,unread INTEGER NOT NULL DEFAULT 0,is_group INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(account,id));
 CREATE TABLE IF NOT EXISTS zalo_flags(account TEXT NOT NULL,id TEXT NOT NULL,muted INTEGER NOT NULL DEFAULT 0,pinned INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(account,id));
 CREATE TABLE IF NOT EXISTS zalo_contacts(account TEXT NOT NULL,id TEXT NOT NULL,title TEXT NOT NULL,avatar TEXT NOT NULL,PRIMARY KEY(account,id));
 CREATE TABLE IF NOT EXISTS zalo_group_avatars(account TEXT NOT NULL,id TEXT NOT NULL,members TEXT NOT NULL,PRIMARY KEY(account,id));
 CREATE TABLE IF NOT EXISTS zalo_messages(account TEXT NOT NULL,thread TEXT NOT NULL,id TEXT NOT NULL,sender TEXT NOT NULL,name TEXT NOT NULL,body TEXT NOT NULL,ts INTEGER NOT NULL,outgoing INTEGER NOT NULL,PRIMARY KEY(account,thread,id));
 CREATE INDEX IF NOT EXISTS zalo_message_time ON zalo_messages(account,thread,ts);
 CREATE INDEX IF NOT EXISTS zalo_message_time_desc ON zalo_messages(account,thread,ts DESC,id DESC);
 CREATE TABLE IF NOT EXISTS zalo_message_meta(account TEXT NOT NULL,thread TEXT NOT NULL,message TEXT NOT NULL,data TEXT NOT NULL,PRIMARY KEY(account,thread,message));
 CREATE TABLE IF NOT EXISTS zalo_message_replies(account TEXT NOT NULL,thread TEXT NOT NULL,message TEXT NOT NULL,data TEXT NOT NULL,PRIMARY KEY(account,thread,message));
 CREATE TABLE IF NOT EXISTS zalo_message_media(account TEXT NOT NULL,thread TEXT NOT NULL,message TEXT NOT NULL,attachments TEXT NOT NULL,PRIMARY KEY(account,thread,message));
 CREATE TABLE IF NOT EXISTS zalo_sends(account TEXT NOT NULL,request_id TEXT NOT NULL,thread TEXT NOT NULL,body TEXT NOT NULL,state TEXT NOT NULL,message_id TEXT NOT NULL DEFAULT '',reply_to TEXT NOT NULL DEFAULT '',PRIMARY KEY(account,request_id));`)
	if err != nil {
		return err
	}
	var hasReply int
	if err = db.QueryRow("SELECT count(*) FROM pragma_table_info('zalo_sends') WHERE name='reply_to'").Scan(&hasReply); err != nil {
		return err
	}
	if hasReply == 0 {
		if _, err = db.Exec("ALTER TABLE zalo_sends ADD COLUMN reply_to TEXT NOT NULL DEFAULT ''"); err != nil {
			return err
		}
	}
	// A process interruption leaves an in-flight send with an unknown outcome.
	_, err = db.Exec("UPDATE zalo_sends SET state='uncertain' WHERE state='pending'")
	return err
}
func threadKey(id string, group bool) string {
	if group {
		return "g-" + id
	}
	return "u-" + id
}
func parseThread(key string) (string, model.ThreadType, bool) {
	if len(key) < 3 || (key[:2] != "g-" && key[:2] != "u-") {
		return "", 0, false
	}
	id := key[2:]
	if len(id) > 32 {
		return "", 0, false
	}
	for _, c := range id {
		if c < '0' || c > '9' {
			return "", 0, false
		}
	}
	if key[:2] == "g-" {
		return id, model.ThreadTypeGroup, true
	}
	return id, model.ThreadTypeUser, true
}
func display(u model.User) string {
	if u.DisplayName != "" {
		return u.DisplayName
	}
	if u.ZaloName != "" {
		return u.ZaloName
	}
	return u.UserId
}
func trustedCDN(u *url.URL) bool {
	if u.Scheme != "https" || u.User != nil || (u.Port() != "" && u.Port() != "443") {
		return false
	}
	host := strings.ToLower(u.Hostname())
	for _, domain := range []string{"zadn.vn", "zaloapp.com", "zalo.me", "zalo.vn"} {
		if host == domain || strings.HasSuffix(host, "."+domain) {
			return true
		}
	}
	return false
}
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
	out := message{ID: d.MsgID, SenderID: d.UIDFrom, SenderName: name, Body: body, Timestamp: ts, Outgoing: d.UIDFrom == account || m.IsSelf(), Attachments: []attachment{}}
	if strings.HasPrefix(d.MsgType, "chat.photo") || strings.HasPrefix(d.MsgType, "chat.video") {
		kind := "image"
		if strings.HasPrefix(d.MsgType, "chat.video") {
			kind = "video"
		}
		full, preview := zaloMediaURLs(d.Content)
		if full != "" {
			ratio := zaloMediaAspectRatio(d.Content)
			out.Attachments = append(out.Attachments, attachment{ID: d.MsgID, Kind: kind, URL: full, PreviewURL: preview, AspectRatio: ratio})
			out.Body = ""
		} else {
			out.Body = "[Photo]"
			if kind == "video" {
				out.Body = "[Video]"
			}
		}
	}
	if d.MsgType == "chat.link" || d.MsgType == "chat.lin:" || d.MsgType == "share.link" {
		if a := d.Content.Attachment; a != nil {
			if u, e := url.Parse(a.Href); e == nil && (u.Scheme == "https" || u.Scheme == "http") && u.Hostname() != "" {
				out.Attachments = append(out.Attachments, attachment{ID: d.MsgID, Kind: "link", URL: a.Href, Title: a.Title})
				if out.Body == a.Title {
					out.Body = ""
				}
			}
		}
	}
	if d.MsgType == "share.fil:" || d.MsgType == "share.file" || d.MsgType == "chat.file" || d.MsgType == "chat.share.file" {
		f := fileAttachment(d.MsgID, d.Content)
		out.Attachments = append(out.Attachments, f)
		if out.Body == f.Title || out.Body == "Attachment" || out.Body == "Zalo message" || strings.HasPrefix(out.Body, "{") {
			out.Body = ""
		}
	}
	if d.Quote != nil {
		name := d.Quote.FromD
		if name == "" {
			name = d.Quote.OwnerID
		}
		target := ""
		if d.Quote.GlobalMsgID > 0 {
			target = strconv.FormatInt(d.Quote.GlobalMsgID, 10)
		}
		out.ReplyTo = &reply{SenderName: name, Snippet: d.Quote.Msg, TargetID: target}
	}
	return threadKey(id, group), out, true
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
	tx, err := s.db.Begin()
	if err != nil {
		return false, fmt.Errorf("begin message transaction: %w", err)
	}
	defer tx.Rollback()
	res, err := tx.Exec("INSERT OR IGNORE INTO zalo_messages VALUES(?,?,?,?,?,?,?,?)", account, key, v.ID, v.SenderID, v.SenderName, v.Body, v.Timestamp, v.Outgoing)
	if err != nil {
		return false, fmt.Errorf("insert message: %w", err)
	}
	n, _ := res.RowsAffected()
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
	if !group {
		var contactName, contactAvatar string
		if tx.QueryRow("SELECT title,avatar FROM zalo_contacts WHERE account=? AND id=?", account, strings.TrimPrefix(key, "u-")).Scan(&contactName, &contactAvatar) == nil {
			title = contactName
			avatar = contactAvatar
		}
	}
	_, err = tx.Exec(`INSERT INTO zalo_threads(account,id,title,avatar,snippet,updated,unread,is_group) VALUES(?,?,?,?,?,?,?,?)
 ON CONFLICT(account,id) DO UPDATE SET snippet=CASE WHEN excluded.updated>=updated THEN excluded.snippet ELSE snippet END, updated=max(updated,excluded.updated), unread=CASE WHEN excluded.updated>=updated AND excluded.unread=1 THEN 1 ELSE unread END`, account, key, title, avatar, func() string {
		if v.Body == "" {
			return "Attachment"
		}
		return v.Body
	}(), v.Timestamp, n > 0 && !v.Outgoing && !historical, group)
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
func (s *state) syncContacts(ctx context.Context, c zcago.API, account string) {
	for page := 1; page <= 200 && ctx.Err() == nil; page++ {
		users, err := c.GetAllFriends(ctx, model.OffsetPaginationOptions{Count: 200, Page: page})
		if err != nil || users == nil {
			break
		}
		tx, err := s.db.BeginTx(ctx, nil)
		if err != nil {
			break
		}
		for _, u := range *users {
			if u.UserId != "" {
				_, _ = tx.ExecContext(ctx, "INSERT OR REPLACE INTO zalo_contacts VALUES(?,?,?,?)", account, u.UserId, display(u), u.Avatar)
				_, _ = tx.ExecContext(ctx, "UPDATE zalo_threads SET title=?,avatar=? WHERE account=? AND id=?", display(u), u.Avatar, account, threadKey(u.UserId, false))
			}
		}
		_ = tx.Commit()
		s.revision.Add(1)
		if len(*users) < 200 {
			break
		}
	}
	groups, err := c.GetAllGroups(ctx)
	if err != nil || groups == nil {
		return
	}
	ids := make([]string, 0, len(groups.GridVerMap))
	for id := range groups.GridVerMap {
		ids = append(ids, id)
	}
	for len(ids) > 0 && ctx.Err() == nil {
		n := min(len(ids), 50)
		info, err := c.GetGroupInfo(ctx, ids[:n]...)
		ids = ids[n:]
		if err != nil || info == nil {
			continue
		}
		for id, g := range info.GridInfoMap {
			avatar := g.FullAvatar
			if avatar == "" {
				avatar = g.Avatar
			}
			_, _ = s.db.ExecContext(ctx, `INSERT INTO zalo_threads(account,id,title,avatar,is_group) VALUES(?,?,?,?,1)
    ON CONFLICT(account,id) DO UPDATE SET title=excluded.title,avatar=excluded.avatar`, account, threadKey(id, true), g.Name, avatar)
		}
		s.syncGroupAvatars(ctx, c, account, info.GridInfoMap)
		s.revision.Add(1)
	}
}

// Own reconnection here so each attempt has a fresh SDK listener and history
// requests cannot survive a socket generation.
func (s *state) listen(ctx context.Context, c zcago.API, account string) {
	sc, err := c.GetContext()
	if err != nil {
		s.setConnection(ctx, "disconnected")
		return
	}
	mutable, ok := sc.(session.MutableContext)
	if !ok {
		s.setConnection(ctx, "disconnected")
		return
	}
	delay := 5 * time.Second
	endpoint := 0
	for ctx.Err() == nil {
		s.setConnection(ctx, "reconnecting")
		urls := sc.ZPWWebsocket()
		if len(urls) > 0 {
			start := endpoint % len(urls)
			urls = append(append([]string{}, urls[start:]...), urls[:start]...)
			endpoint = (start + 1) % len(urls)
		}
		ln, err := listener.New(mutable, urls)
		if err == nil {
			err = ln.Start(ctx, false)
		}
		if err != nil {
			s.recordListenerError(err)
			select {
			case <-ctx.Done():
				return
			case <-time.After(delay):
			}
			delay = min(delay*2, time.Minute)
			continue
		}
		h := newHistorySync(ctx, ln)
		s.mu.Lock()
		s.listener = ln
		s.history = h
		s.mu.Unlock()
		go h.warm(model.ThreadTypeUser, s.recordHistoryError)
		go h.warm(model.ThreadTypeGroup, s.recordHistoryError)
		errorWindow := time.Now()
		errorCount := 0
		keyTimer := time.NewTimer(25 * time.Second)
		keyDeadline := keyTimer.C
		closed, kicked := false, false
		for !closed {
			select {
			case <-ctx.Done():
				closed = true
			case <-ln.Connected():
				// The cipher key event confirms the socket is ready for history.
			case <-keyDeadline:
				s.recordListenerError(errors.New("cipher key timeout"))
				closed = true
			case <-ln.CipherKey():
				keyTimer.Stop()
				keyDeadline = nil
				h.ready()
				s.setConnection(ctx, "online")
				delay = 5 * time.Second
				s.wakePreload()
			case m := <-ln.Message():
				if m != nil {
					s.recordMessage(account, m, m.Type() == model.ThreadTypeGroup, false, "realtime")
					if key, _, ok := mapMessage(m, m.Type() == model.ThreadTypeGroup, account); ok {
						go s.hydrateThread(ctx, c, account, key)
					}
				}
			case event := <-ln.SyncEvents():
				s.handlePhoneEvent(account, event)
			case batch := <-ln.OldMessages():
				group := batch.ThreadType == model.ThreadTypeGroup
				var oldest, oldestID string
				var oldestTime int64
				saveFailed := batch.Invalid
				s.updateCounts("history", func(c *messageCounts) {
					if batch.Invalid {
						c.Rejected++
					}
				})
				for _, m := range batch.Messages {
					if s.recordMessage(account, m, group, true, "history") != nil {
						saveFailed = true
					}
					_, v, ok := mapMessage(m, group, account)
					if ok && (oldest == "" || v.Timestamp < oldestTime || (v.Timestamp == oldestTime && v.ID < oldestID)) {
						cursor := v.ID
						if data, valid := messageData(m); valid && data.ActionID != "" {
							cursor = data.ActionID
						}
						oldest, oldestID, oldestTime = cursor, v.ID, v.Timestamp
					}
				}
				if batch.Cursor != "" {
					oldest = batch.Cursor
				}
				if saveFailed {
					s.recordHistoryError(errors.New("history save failed"))
					h.failedResponse(batch.ThreadType)
				} else {
					s.recordHistoryError(nil)
					h.received(batch.ThreadType, oldest, batch.More)
				}
			case info := <-ln.Closed():
				s.recordClose(info.Code)
				kicked = info.Code == 3000 || info.Code == 3003
				closed = true
			case info := <-ln.Disconnected():
				s.recordClose(info.Code)
				kicked = info.Code == 3000 || info.Code == 3003
				closed = true
			case err := <-ln.Error():
				s.recordListenerError(err)
				if time.Since(errorWindow) > 30*time.Second {
					errorWindow = time.Now()
					errorCount = 0
				}
				errorCount++
				if errorCount >= 20 {
					closed = true
				}
			case <-ln.Reaction():
			case <-ln.OldReactions():
			case <-ln.Typing():
			case <-ln.DeliveredMessages():
			case <-ln.SeenMessages():
			case <-ln.Undo():
			case <-ln.UploadAttachment():
			case <-ln.Friend():
			case <-ln.Group():
			}
		}
		s.interruptPhone(h)
		keyTimer.Stop()
		h.stop()
		ln.Stop()
		s.mu.Lock()
		if s.history == h {
			s.history = nil
			s.listener = nil
		}
		s.mu.Unlock()
		if ctx.Err() != nil {
			return
		}
		if kicked {
			s.setConnection(ctx, "disconnected")
			return
		}
		s.setConnection(ctx, "reconnecting")
		select {
		case <-ctx.Done():
			return
		case <-time.After(delay):
		}
		delay = min(delay*2, time.Minute)
	}
}

func (s *state) setConnection(ctx context.Context, status string) {
	s.mu.Lock()
	if ctx.Err() == nil && s.connection != status {
		s.connection = status
		s.revision.Add(1)
	}
	s.mu.Unlock()
}
