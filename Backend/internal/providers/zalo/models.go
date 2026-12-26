package zalo

import (
	"database/sql"
	"net/url"
	"strings"

	"github.com/amrakk/zcago/model"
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
	LastMessageKind     string         `json:"lastMessageKind,omitempty"`
	LastAttachmentName  string         `json:"lastAttachmentName,omitempty"`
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
