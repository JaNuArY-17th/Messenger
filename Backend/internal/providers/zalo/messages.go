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
	Categories          []zaloCategory `json:"categories,omitempty"`
	IsStranger          *bool          `json:"isStranger,omitempty"`
	Category            string         `json:"category"`
	Priority            int            `json:"priority"`
	HiddenLocal         bool           `json:"hiddenLocal"`
	Members             []avatarMember `json:"members,omitempty"`
	MemberCount         int            `json:"memberCount,omitempty"`
	ID                  string         `json:"id"`
	Title               string         `json:"title"`
	AvatarURL           string         `json:"avatarURL"`
	Snippet             string         `json:"snippet"`
	LastMessageOutgoing bool           `json:"lastMessageOutgoing,omitempty"`
	LastSenderName      string         `json:"lastSenderName,omitempty"`
	UpdatedAt           int64          `json:"updatedAt"`
	Unread              bool           `json:"unread"`
	IsGroup             bool           `json:"isGroup"`
	Muted               bool           `json:"muted"`
	Pinned              bool           `json:"pinned"`
}
type avatarMember struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	AvatarURL string `json:"avatarURL"`
}
type attachment struct {
	Compact            bool    `json:"compact,omitempty"`
	Title              string  `json:"title,omitempty"`
	FileSize           int64   `json:"fileSize,omitempty"`
	ID                 string  `json:"id"`
	Kind               string  `json:"kind"`
	URL                string  `json:"url"`
	PreviewURL         string  `json:"previewURL,omitempty"`
	PreviewDescription string  `json:"previewDescription,omitempty"`
	AspectRatio        float64 `json:"aspectRatio,omitempty"`
	DurationMs         int     `json:"durationMs,omitempty"`
	TotalFrames        int     `json:"totalFrames,omitempty"`
	PlayableURL        string  `json:"playableURL,omitempty"`
	PhotoGroupID       string  `json:"photoGroupID,omitempty"`
	PhotoGroupIndex    int     `json:"photoGroupIndex,omitempty"`
	PhotoGroupTotal    int     `json:"photoGroupTotal,omitempty"`
}
type reply struct {
	SenderName string      `json:"senderName"`
	Snippet    string      `json:"snippet"`
	TargetID   string      `json:"targetID"`
	Attachment *attachment `json:"attachment,omitempty"`
}
type textMention struct {
	UserID string `json:"userID"`
	Offset int    `json:"offset"`
	Length int    `json:"length"`
	Type   string `json:"type"`
}
type pollOptionContent struct {
	ID        int64  `json:"id"`
	Text      string `json:"text"`
	VoteCount int    `json:"voteCount"`
	Voted     bool   `json:"voted"`
}
type pollContent struct {
	PollID   int64               `json:"pollID"`
	Question string              `json:"question"`
	Options  []pollOptionContent `json:"options"`
}
type readReceipt struct {
	UserID          string `json:"userID"`
	Name            string `json:"name,omitempty"`
	ReadTimestampMs int64  `json:"readTimestampMs,omitempty"`
	AvatarURL       string `json:"avatarURL,omitempty"`
}
type message struct {
	ReplyTo         *reply            `json:"replyTo,omitempty"`
	Attachments     []attachment      `json:"attachments"`
	Mentions        []textMention     `json:"mentions,omitempty"`
	Reactions       []reactionSummary `json:"reactions,omitempty"`
	ReadReceipts    []readReceipt     `json:"readReceipts,omitempty"`
	Poll            *pollContent      `json:"poll,omitempty"`
	MsgType         string            `json:"msgType,omitempty"`
	Recalled        bool              `json:"recalled,omitempty"`
	ID              string            `json:"id"`
	SenderID        string            `json:"senderID"`
	SenderName      string            `json:"senderName"`
	SenderAvatarURL string            `json:"senderAvatarURL,omitempty"`
	Body            string            `json:"body"`
	Timestamp       int64             `json:"timestamp"`
	Outgoing        bool              `json:"outgoing"`
}

func initSchema(db *sql.DB) error {
	_, err := db.Exec(`
 CREATE TABLE IF NOT EXISTS zalo_assistant_settings(account TEXT PRIMARY KEY, enabled INTEGER NOT NULL DEFAULT 0);
 CREATE TABLE IF NOT EXISTS zalo_assistant_threads(account TEXT NOT NULL, thread TEXT NOT NULL, PRIMARY KEY(account,thread));
 CREATE TABLE IF NOT EXISTS zalo_session(id INTEGER PRIMARY KEY,credentials TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS zalo_threads(account TEXT NOT NULL,id TEXT NOT NULL,title TEXT NOT NULL DEFAULT '',avatar TEXT NOT NULL DEFAULT '',snippet TEXT NOT NULL DEFAULT '',updated INTEGER NOT NULL DEFAULT 0,unread INTEGER NOT NULL DEFAULT 0,is_group INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(account,id));
 CREATE TABLE IF NOT EXISTS zalo_flags(account TEXT NOT NULL,id TEXT NOT NULL,muted INTEGER NOT NULL DEFAULT 0,pinned INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(account,id));
 CREATE TABLE IF NOT EXISTS zalo_contacts(account TEXT NOT NULL,id TEXT NOT NULL,title TEXT NOT NULL,avatar TEXT NOT NULL,PRIMARY KEY(account,id));
 CREATE TABLE IF NOT EXISTS zalo_friend_ids(account TEXT NOT NULL,user_id TEXT NOT NULL,PRIMARY KEY(account,user_id));
 CREATE TABLE IF NOT EXISTS zalo_friend_sync(account TEXT PRIMARY KEY,completed INTEGER NOT NULL DEFAULT 0);
 CREATE TABLE IF NOT EXISTS zalo_group_avatars(account TEXT NOT NULL,id TEXT NOT NULL,members TEXT NOT NULL,member_count INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(account,id));
 CREATE TABLE IF NOT EXISTS zalo_messages(account TEXT NOT NULL,thread TEXT NOT NULL,id TEXT NOT NULL,sender TEXT NOT NULL,name TEXT NOT NULL,body TEXT NOT NULL,ts INTEGER NOT NULL,outgoing INTEGER NOT NULL,PRIMARY KEY(account,thread,id));
 CREATE INDEX IF NOT EXISTS zalo_message_time ON zalo_messages(account,thread,ts);
 CREATE INDEX IF NOT EXISTS zalo_message_time_desc ON zalo_messages(account,thread,ts DESC,id DESC);
 CREATE TABLE IF NOT EXISTS zalo_message_meta(account TEXT NOT NULL,thread TEXT NOT NULL,message TEXT NOT NULL,data TEXT NOT NULL,PRIMARY KEY(account,thread,message));
 CREATE TABLE IF NOT EXISTS zalo_message_replies(account TEXT NOT NULL,thread TEXT NOT NULL,message TEXT NOT NULL,data TEXT NOT NULL,PRIMARY KEY(account,thread,message));
 CREATE TABLE IF NOT EXISTS zalo_message_media(account TEXT NOT NULL,thread TEXT NOT NULL,message TEXT NOT NULL,attachments TEXT NOT NULL,PRIMARY KEY(account,thread,message));
 CREATE TABLE IF NOT EXISTS zalo_message_reactions(account TEXT NOT NULL,thread TEXT NOT NULL,message TEXT NOT NULL,reactor_id TEXT NOT NULL,icon TEXT NOT NULL,updated_at INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(account,thread,message,reactor_id));
 CREATE TABLE IF NOT EXISTS zalo_read_receipts(account TEXT NOT NULL,thread TEXT NOT NULL,contact_id TEXT NOT NULL,read_at INTEGER NOT NULL,PRIMARY KEY(account,thread,contact_id));
 CREATE INDEX IF NOT EXISTS zalo_read_receipts_thread ON zalo_read_receipts(account,thread,read_at DESC);
 CREATE TABLE IF NOT EXISTS zalo_thread_prefs(account TEXT NOT NULL,id TEXT NOT NULL,category TEXT NOT NULL DEFAULT '',priority INTEGER NOT NULL DEFAULT 0,wallpaper_json TEXT NOT NULL DEFAULT '',hidden_local INTEGER NOT NULL DEFAULT 0,draft TEXT NOT NULL DEFAULT '',PRIMARY KEY(account,id));
 CREATE TABLE IF NOT EXISTS zalo_categories(account TEXT NOT NULL,id TEXT NOT NULL,name TEXT NOT NULL,color TEXT NOT NULL,position INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(account,id),UNIQUE(account,name));
 CREATE TABLE IF NOT EXISTS zalo_thread_categories(account TEXT NOT NULL,thread TEXT NOT NULL,category_id TEXT NOT NULL,PRIMARY KEY(account,thread,category_id));
 CREATE INDEX IF NOT EXISTS zalo_thread_categories_by_category ON zalo_thread_categories(account,category_id,thread);
 CREATE TABLE IF NOT EXISTS zalo_category_bootstrap(account TEXT PRIMARY KEY,defaults_seeded INTEGER NOT NULL DEFAULT 0,legacy_migrated INTEGER NOT NULL DEFAULT 0);
 CREATE TABLE IF NOT EXISTS zalo_message_flags(account TEXT NOT NULL,thread TEXT NOT NULL,message TEXT NOT NULL,starred INTEGER NOT NULL DEFAULT 0,local_pinned INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(account,thread,message));
 CREATE TABLE IF NOT EXISTS zalo_keyword_rules(account TEXT NOT NULL,id TEXT NOT NULL,pattern TEXT NOT NULL,match_mode TEXT NOT NULL DEFAULT 'contains',reply_text TEXT NOT NULL,scope TEXT NOT NULL DEFAULT 'direct',enabled INTEGER NOT NULL DEFAULT 1,PRIMARY KEY(account,id));
 CREATE TABLE IF NOT EXISTS zalo_quick_replies(account TEXT NOT NULL,id TEXT NOT NULL,shortcut TEXT NOT NULL,text TEXT NOT NULL,PRIMARY KEY(account,id),UNIQUE(account,shortcut));
 CREATE TABLE IF NOT EXISTS zalo_keyword_settings(account TEXT PRIMARY KEY,settings TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS zalo_keyword_cooldowns(account TEXT NOT NULL,thread TEXT NOT NULL,sent_at INTEGER NOT NULL,PRIMARY KEY(account,thread));
 CREATE TABLE IF NOT EXISTS zalo_keyword_status(account TEXT PRIMARY KEY,attempt_at INTEGER NOT NULL,state TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS zalo_custom_sticker_packs(account TEXT PRIMARY KEY,packs TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS zalo_local_reminders(account TEXT NOT NULL,id TEXT NOT NULL,thread TEXT NOT NULL,title TEXT NOT NULL,remind_at INTEGER NOT NULL,completed INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(account,id));
 CREATE TABLE IF NOT EXISTS zalo_scheduled_messages(account TEXT NOT NULL,id TEXT NOT NULL,thread TEXT NOT NULL,body TEXT NOT NULL,send_at INTEGER NOT NULL,state TEXT NOT NULL DEFAULT 'pending',error TEXT NOT NULL DEFAULT '',PRIMARY KEY(account,id));
 CREATE TABLE IF NOT EXISTS zalo_sends(account TEXT NOT NULL,request_id TEXT NOT NULL,thread TEXT NOT NULL,body TEXT NOT NULL,state TEXT NOT NULL,message_id TEXT NOT NULL DEFAULT '',reply_to TEXT NOT NULL DEFAULT '',PRIMARY KEY(account,request_id));
 CREATE TABLE IF NOT EXISTS zalo_sticker_cache(id INTEGER PRIMARY KEY,cate_id INTEGER NOT NULL DEFAULT 0,sticker_type INTEGER NOT NULL DEFAULT 7,static_url TEXT NOT NULL,sprite_url TEXT NOT NULL DEFAULT '',total_frames INTEGER NOT NULL DEFAULT 0,duration_ms INTEGER NOT NULL DEFAULT 0,updated_at INTEGER NOT NULL DEFAULT 0);
 CREATE TABLE IF NOT EXISTS zalo_recent_stickers(account TEXT NOT NULL,id INTEGER NOT NULL,cate_id INTEGER NOT NULL DEFAULT 0,sticker_type INTEGER NOT NULL DEFAULT 7,static_url TEXT NOT NULL,sprite_url TEXT NOT NULL DEFAULT '',total_frames INTEGER NOT NULL DEFAULT 0,duration_ms INTEGER NOT NULL DEFAULT 0,used_at INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(account,id));`)
	if err != nil {
		return err
	}
	var hasSessionAccount int
	if err = db.QueryRow("SELECT count(*) FROM pragma_table_info('zalo_session') WHERE name='account'").Scan(&hasSessionAccount); err != nil {
		return err
	}
	if hasSessionAccount == 0 {
		if _, err = db.Exec("ALTER TABLE zalo_session ADD COLUMN account TEXT NOT NULL DEFAULT ''"); err != nil {
			return err
		}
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
	var hasCreated int
	if err = db.QueryRow("SELECT count(*) FROM pragma_table_info('zalo_sends') WHERE name='created_at'").Scan(&hasCreated); err != nil {
		return err
	}
	if hasCreated == 0 {
		if _, err = db.Exec("ALTER TABLE zalo_sends ADD COLUMN created_at INTEGER NOT NULL DEFAULT 0"); err != nil {
			return err
		}
	}
	var hasRecalled int
	if err = db.QueryRow("SELECT count(*) FROM pragma_table_info('zalo_messages') WHERE name='recalled'").Scan(&hasRecalled); err != nil {
		return err
	}
	if hasRecalled == 0 {
		if _, err = db.Exec("ALTER TABLE zalo_messages ADD COLUMN recalled INTEGER NOT NULL DEFAULT 0"); err != nil {
			return err
		}
	}
	var hasMemberCount int
	if err = db.QueryRow("SELECT count(*) FROM pragma_table_info('zalo_group_avatars') WHERE name='member_count'").Scan(&hasMemberCount); err != nil {
		return err
	}
	if hasMemberCount == 0 {
		if _, err = db.Exec("ALTER TABLE zalo_group_avatars ADD COLUMN member_count INTEGER NOT NULL DEFAULT 0"); err != nil {
			return err
		}
	}
	// Best-effort FTS5 virtual table for whole-history local search.
	_, _ = db.Exec(`CREATE VIRTUAL TABLE IF NOT EXISTS zalo_messages_fts USING fts5(account UNINDEXED, thread UNINDEXED, id UNINDEXED, body, tokenize='unicode61')`)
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
	for _, domain := range []string{"zadn.vn", "zdn.vn", "zaloapp.com", "zalo.me", "zalo.vn", "dlmd.me", "dlfl.vn"} {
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
	if d.Quote != nil {
		name := d.Quote.FromD
		if name == "" {
			name = d.Quote.OwnerID
		}
		target := ""
		if d.Quote.GlobalMsgID > 0 {
			target = strconv.FormatInt(d.Quote.GlobalMsgID, 10)
		}
		snippet := d.Quote.Msg
		if strings.TrimSpace(snippet) == "" {
			snippet = quotedAttachmentLabel(d.Quote.Attach)
		}
		out.ReplyTo = &reply{SenderName: name, Snippet: snippet, TargetID: target}
	}
	return threadKey(id, group), out, true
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
		if data, ok := messageData(m); ok && !v.Outgoing {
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
					s.cacheStickerInfo(context.Background(), stickerInfo{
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
		if v.Body == "" {
			return "Attachment"
		}
		return v.Body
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
func (s *state) syncContacts(ctx context.Context, c zcago.API, account string) {
	_, _ = s.db.ExecContext(ctx, `INSERT INTO zalo_friend_sync(account,completed) VALUES(?,0) ON CONFLICT(account) DO UPDATE SET completed=0`, account)
	_, _ = s.db.ExecContext(ctx, `DELETE FROM zalo_friend_ids WHERE account=?`, account)
	complete := false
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
				_, _ = tx.ExecContext(ctx, `INSERT OR IGNORE INTO zalo_friend_ids(account,user_id) VALUES(?,?)`, account, u.UserId)
				_, _ = tx.ExecContext(ctx, "INSERT OR REPLACE INTO zalo_contacts VALUES(?,?,?,?)", account, u.UserId, display(u), u.Avatar)
				_, _ = tx.ExecContext(ctx, "UPDATE zalo_threads SET title=?,avatar=? WHERE account=? AND id=?", display(u), u.Avatar, account, threadKey(u.UserId, false))
			}
		}
		_ = tx.Commit()
		s.revision.Add(1)
		if len(*users) < 200 {
			complete = true
			break
		}
	}
	if complete && ctx.Err() == nil {
		_, _ = s.db.ExecContext(ctx, `INSERT INTO zalo_friend_sync(account,completed) VALUES(?,1) ON CONFLICT(account) DO UPDATE SET completed=1`, account)
		s.revision.Add(1)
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
			s.reconcileGroupThread(ctx, account, id)
			_, _ = s.db.ExecContext(ctx, `INSERT INTO zalo_threads(account,id,title,avatar,is_group) VALUES(?,?,?,?,1)
    ON CONFLICT(account,id) DO UPDATE SET title=excluded.title,avatar=excluded.avatar,is_group=1`, account, threadKey(id, true), g.Name, avatar)
		}
		s.syncGroupAvatars(ctx, c, account, info.GridInfoMap)
		s.revision.Add(1)
	}
}

// reconcileGroupThread promotes a misclassified u-<groupID> thread (e.g. from
// backup imports missing the "g" prefix) to g-<groupID> with is_group=1 when
// Zalo confirms groupID is a group.
func (s *state) reconcileGroupThread(ctx context.Context, account, groupID string) {
	clean := strings.TrimPrefix(strings.TrimPrefix(groupID, "g-"), "g")
	oldKey := threadKey(clean, false)
	newKey := threadKey(clean, true)
	if oldKey == newKey {
		return
	}
	var oldUpdated int64
	var oldSnippet string
	if err := s.db.QueryRowContext(ctx, "SELECT updated, snippet FROM zalo_threads WHERE account=? AND id=?", account, oldKey).Scan(&oldUpdated, &oldSnippet); err != nil {
		return
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return
	}
	defer tx.Rollback()
	_, _ = tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) SELECT account,?,id,sender,name,body,ts,outgoing,recalled FROM zalo_messages WHERE account=? AND thread=?", newKey, account, oldKey)
	_, _ = tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_message_media(account,thread,message,attachments) SELECT account,?,message,attachments FROM zalo_message_media WHERE account=? AND thread=?", newKey, account, oldKey)
	_, _ = tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_message_meta(account,thread,message,data) SELECT account,?,message,data FROM zalo_message_meta WHERE account=? AND thread=?", newKey, account, oldKey)
	_, _ = tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_message_replies(account,thread,message,data) SELECT account,?,message,data FROM zalo_message_replies WHERE account=? AND thread=?", newKey, account, oldKey)
	_, _ = tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_message_reactions(account,thread,message,reactor_id,icon,updated_at) SELECT account,?,message,reactor_id,icon,updated_at FROM zalo_message_reactions WHERE account=? AND thread=?", newKey, account, oldKey)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_messages WHERE account=? AND thread=?", account, oldKey)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_message_media WHERE account=? AND thread=?", account, oldKey)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_message_meta WHERE account=? AND thread=?", account, oldKey)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_message_replies WHERE account=? AND thread=?", account, oldKey)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_message_reactions WHERE account=? AND thread=?", account, oldKey)
	_, _ = tx.ExecContext(ctx, `INSERT INTO zalo_threads(account,id,title,avatar,snippet,updated,unread,is_group) VALUES(?,?,?,?,?,?,0,1)
 ON CONFLICT(account,id) DO UPDATE SET
  snippet=CASE WHEN excluded.updated>=updated THEN excluded.snippet ELSE snippet END,
  updated=max(updated,excluded.updated),
  is_group=1`, account, newKey, clean, "", oldSnippet, oldUpdated)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_threads WHERE account=? AND id=?", account, oldKey)
	_ = tx.Commit()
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
					if key, v, ok := mapMessage(m, m.Type() == model.ThreadTypeGroup, account); ok {
						s.clearTyping(key, v.SenderID)
						go s.hydrateThread(ctx, c, account, key)
					}
				}
			case event := <-ln.SyncEvents():
				s.handlePhoneEvent(account, event)
			case event := <-ln.VoIPEvents():
				s.enqueueVoIPControl(account, event)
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
			case rx := <-ln.Reaction():
				s.handleReactionEvent(account, rx)
			case oldRx := <-ln.OldReactions():
				for _, rx := range oldRx.Reactions {
					s.handleReactionEvent(account, rx)
				}
			case ty := <-ln.Typing():
				s.handleTypingEvent(account, ty)
			case delivered := <-ln.DeliveredMessages():
				s.handleDeliveredEvents(ctx, c, account, delivered)
			case seen := <-ln.SeenMessages():
				s.handleSeenEvents(ctx, c, account, seen)
			case u := <-ln.Undo():
				s.handleUndoEvent(account, u)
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

// Resolve older quote targets from the same account and thread, even outside the page.
func (s *state) hydrateReplyAttachments(ctx context.Context, account, thread string, messages []message) error {
	ids := make(map[string]bool)
	args := []any{account, thread}
	for _, m := range messages {
		if m.ReplyTo != nil && m.ReplyTo.TargetID != "" && !ids[m.ReplyTo.TargetID] {
			ids[m.ReplyTo.TargetID] = true
			args = append(args, m.ReplyTo.TargetID)
		}
	}
	if len(ids) == 0 {
		return nil
	}
	placeholders := strings.TrimSuffix(strings.Repeat("?,", len(ids)), ",")
	rows, err := s.db.QueryContext(ctx, `SELECT m.id,m.recalled,coalesce(v.attachments,'[]'),m.body,coalesce(meta.data,'null') FROM zalo_messages m
      LEFT JOIN zalo_message_media v ON v.account=m.account AND v.thread=m.thread AND v.message=m.id
      LEFT JOIN zalo_message_meta meta ON meta.account=m.account AND meta.thread=m.thread AND meta.message=m.id
      WHERE m.account=? AND m.thread=? AND m.id IN (`+placeholders+`)`, args...)
	if err != nil {
		return err
	}
	defer rows.Close()
	media := make(map[string]*attachment)
	recalled := make(map[string]bool)
	type stickerSource struct{ id, body, meta string }
	var candidates []stickerSource
	for rows.Next() {
		var id, raw, body, meta string
		var deleted bool
		if err := rows.Scan(&id, &deleted, &raw, &body, &meta); err != nil {
			return err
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
	for i := range messages {
		q := messages[i].ReplyTo
		if q == nil {
			continue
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
