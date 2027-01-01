package model

import (
	"bytes"
	"encoding/json"
	"strconv"
	"strings"

	"github.com/amrakk/zcago/config"
	"github.com/amrakk/zcago/errs"
)

type Urgency int

const (
	UrgDefault Urgency = iota
	UrgImportant
	UrgUrgent
)

type Message interface {
	Type() ThreadType
	ThreadID() string
	IsSelf() bool
}

type UserMessage struct {
	typ      ThreadType
	Data     TMessage
	threadID string
	isSelf   bool
}

func NewUserMessage(uid string, data TMessage) UserMessage {
	msg := UserMessage{
		typ:      ThreadTypeUser,
		Data:     data,
		threadID: data.UIDFrom,
		isSelf:   data.UIDFrom == config.DefaultUIDSelf,
	}

	if data.UIDFrom == config.DefaultUIDSelf {
		msg.threadID = data.IDTo
	}
	if data.IDTo == config.DefaultUIDSelf {
		msg.Data.IDTo = uid
	}
	if data.UIDFrom == config.DefaultUIDSelf {
		msg.Data.UIDFrom = uid
	}

	return msg
}

func (m UserMessage) Type() ThreadType { return m.typ }
func (m UserMessage) ThreadID() string { return m.threadID }
func (m UserMessage) IsSelf() bool     { return m.isSelf }

type GroupMessage struct {
	typ      ThreadType
	Data     TGroupMessage
	threadID string
	isSelf   bool
}

func NewGroupMessage(uid string, data TGroupMessage) GroupMessage {
	g := GroupMessage{
		typ:      ThreadTypeGroup,
		Data:     data,
		threadID: data.IDTo,
		isSelf:   data.UIDFrom == config.DefaultUIDSelf,
	}

	if data.UIDFrom == config.DefaultUIDSelf {
		g.Data.UIDFrom = uid
	}

	return g
}

func (m GroupMessage) Type() ThreadType { return m.typ }
func (m GroupMessage) ThreadID() string { return m.threadID }
func (m GroupMessage) IsSelf() bool     { return m.isSelf }

type OldMessages struct {
	Messages   []Message
	ThreadType ThreadType
	More       *bool
	Cursor     string
	Invalid    bool
}

func NewOldMessage(messages []Message, threadType ThreadType) OldMessages {
	return OldMessages{
		Messages:   messages,
		ThreadType: threadType,
	}
}

type TMessage struct {
	ActionID          string       `json:"actionId"`
	MsgID             string       `json:"msgId"`
	CliMsgID          string       `json:"cliMsgId"`
	MsgType           string       `json:"msgType"`
	UIDFrom           string       `json:"uidFrom"`
	IDTo              string       `json:"idTo"`
	DName             string       `json:"dName"`
	TS                string       `json:"ts"`
	Status            int          `json:"status"`
	Content           Content      `json:"content"`
	Notify            string       `json:"notify"`
	TTL               int          `json:"ttl"`
	UserID            string       `json:"userId"`
	UIN               string       `json:"uin"`
	TopOut            string       `json:"topOut"`
	TopOutTimeOut     string       `json:"topOutTimeOut"`
	TopOutImprTimeOut string       `json:"topOutImprTimeOut"`
	PropertyExt       *PropertyExt `json:"propertyExt,omitempty"`
	ParamsExt         ParamsExt    `json:"paramsExt"`
	CMD               int          `json:"cmd"`
	ST                int          `json:"st"`
	AT                int          `json:"at"`
	RealMsgID         string       `json:"realMsgId"`
	Quote             *TQuote      `json:"quote,omitempty"`
}

// Zalo alternates between JSON numbers and strings for identifiers and
// counters. Preserve integer text without passing IDs through float64.
func (m *TMessage) UnmarshalJSON(data []byte) error {
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(data, &fields); err != nil {
		return err
	}
	for _, key := range []string{"actionId", "msgId", "cliMsgId", "uidFrom", "idTo", "ts", "userId", "uin", "realMsgId", "topOut", "topOutTimeOut", "topOutImprTimeOut", "msgType"} {
		v := fields[key]
		if len(v) > 0 && ((v[0] >= '0' && v[0] <= '9') || v[0] == '-') {
			fields[key], _ = json.Marshal(string(v))
		}
	}
	for _, key := range []string{"status", "ttl", "cmd", "st", "at"} {
		var v string
		if json.Unmarshal(fields[key], &v) == nil {
			v = strings.TrimSpace(v)
			if v == "" {
				delete(fields, key)
			} else if _, err := strconv.ParseInt(v, 10, 64); err == nil {
				fields[key] = json.RawMessage(v)
			} else {
				delete(fields, key)
			}
		}
	}
	for _, key := range []string{"propertyExt", "paramsExt"} {
		raw := bytes.TrimSpace(fields[key])
		if len(raw) == 0 || bytes.Equal(raw, []byte("null")) {
			delete(fields, key)
			continue
		}
		if raw[0] == '"' {
			var s string
			if json.Unmarshal(raw, &s) == nil {
				trimmed := strings.TrimSpace(s)
				if strings.HasPrefix(trimmed, "{") && json.Valid([]byte(trimmed)) {
					fields[key] = json.RawMessage(trimmed)
				} else {
					delete(fields, key)
				}
			} else {
				delete(fields, key)
			}
		}
	}
	if raw := bytes.TrimSpace(fields["quote"]); len(raw) > 0 {
		if bytes.Equal(raw, []byte("null")) || bytes.Equal(raw, []byte("{}")) {
			delete(fields, "quote")
		} else if raw[0] == '"' {
			var s string
			if json.Unmarshal(raw, &s) == nil {
				trimmed := strings.TrimSpace(s)
				if trimmed == "" || trimmed == "null" || trimmed == "{}" {
					delete(fields, "quote")
				} else if strings.HasPrefix(trimmed, "{") && json.Valid([]byte(trimmed)) {
					fields["quote"] = json.RawMessage(trimmed)
				} else {
					delete(fields, "quote")
				}
			} else {
				delete(fields, "quote")
			}
		}
	}
	normalized, err := json.Marshal(fields)
	if err != nil {
		return err
	}
	type plain TMessage
	if err := json.Unmarshal(normalized, (*plain)(m)); err != nil {
		return err
	}
	if m.Quote != nil && !m.Quote.HasData() {
		m.Quote = nil
	}
	return nil
}

type TGroupMessage struct {
	TMessage
	Mentions []*TMention `json:"mentions,omitempty"`
}

func (m *TGroupMessage) UnmarshalJSON(data []byte) error {
	if err := m.TMessage.UnmarshalJSON(data); err != nil {
		return err
	}
	var extra struct {
		Mentions []*TMention `json:"mentions,omitempty"`
	}
	if err := json.Unmarshal(data, &extra); err != nil {
		return err
	}
	m.Mentions = extra.Mentions
	return nil
}

type PropertyExt struct {
	Color   int    `json:"color"`
	Size    int    `json:"size"`
	Type    int    `json:"type"`
	SubType int    `json:"subType"`
	Ext     string `json:"ext"`
}

type ParamsExt struct {
	CountUnread  int `json:"countUnread"`
	ContainType  int `json:"containType"`
	PlatformType int `json:"platformType"`
}

type TQuote struct {
	OwnerID     string `json:"ownerId"`
	CliMsgID    int64  `json:"cliMsgId"`
	GlobalMsgID int64  `json:"globalMsgId"`
	CliMsgType  int    `json:"cliMsgType"`
	Timestamp   int64  `json:"ts"`
	Msg         string `json:"msg"`
	Attach      string `json:"attach"`
	FromD       string `json:"fromD"`
	TTL         uint   `json:"ttl"`
}

func (tq *TQuote) HasData() bool {
	if tq == nil {
		return false
	}
	return strings.TrimSpace(tq.OwnerID) != "" ||
		strings.TrimSpace(tq.FromD) != "" ||
		strings.TrimSpace(tq.Msg) != "" ||
		strings.TrimSpace(tq.Attach) != "" ||
		tq.GlobalMsgID > 0 ||
		tq.CliMsgID > 0
}

func quoteJSONString(raw json.RawMessage) string {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) {
		return ""
	}
	if trimmed[0] == '"' {
		var s string
		if json.Unmarshal(trimmed, &s) == nil {
			return s
		}
	}
	return string(trimmed)
}

func quoteJSONInt64(raw json.RawMessage) int64 {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) {
		return 0
	}
	s := string(trimmed)
	if trimmed[0] == '"' {
		var unquoted string
		if json.Unmarshal(trimmed, &unquoted) != nil {
			return 0
		}
		s = strings.TrimSpace(unquoted)
	}
	if s == "" {
		return 0
	}
	if n, err := strconv.ParseInt(s, 10, 64); err == nil {
		return n
	}
	if f, err := strconv.ParseFloat(s, 64); err == nil {
		return int64(f)
	}
	return 0
}

func quoteJSONUint(raw json.RawMessage) uint {
	if n := quoteJSONInt64(raw); n > 0 {
		return uint(n)
	}
	return 0
}

func (tq *TQuote) UnmarshalJSON(data []byte) error {
	*tq = TQuote{}
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) {
		return nil
	}
	if trimmed[0] == '"' {
		var s string
		if json.Unmarshal(trimmed, &s) != nil {
			return nil
		}
		s = strings.TrimSpace(s)
		if s == "" || s == "null" || !strings.HasPrefix(s, "{") {
			return nil
		}
		trimmed = []byte(s)
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(trimmed, &fields); err != nil || fields == nil {
		return nil
	}
	tq.OwnerID = quoteJSONString(fields["ownerId"])
	tq.CliMsgID = quoteJSONInt64(fields["cliMsgId"])
	tq.GlobalMsgID = quoteJSONInt64(fields["globalMsgId"])
	tq.CliMsgType = int(quoteJSONInt64(fields["cliMsgType"]))
	tq.Timestamp = quoteJSONInt64(fields["ts"])
	tq.Msg = quoteJSONString(fields["msg"])
	tq.Attach = quoteJSONString(fields["attach"])
	tq.FromD = quoteJSONString(fields["fromD"])
	tq.TTL = quoteJSONUint(fields["ttl"])
	return nil
}

type TAttachmentContent struct {
	Title       string `json:"title"`
	Description string `json:"description"`
	Href        string `json:"href"`
	Thumb       string `json:"thumb"`
	ChildNumber int    `json:"childnumber"`
	Action      string `json:"action"`
	Params      string `json:"params"`
	Type        string `json:"type"`
}

type TDeletedContent struct {
	Type           int `json:"type"`
	ActionType     int `json:"actionType"`
	UIDFrom        int `json:"uidFrom"`
	UIDTo          int `json:"uidTo"`
	ClientDelMsgId int `json:"clientDelMsgId"`
	GlobalDelMsgId int `json:"globalDelMsgId"`
	DestId         int `json:"destId"`
}

type TOtherContent map[string]any

type MentionType int

const (
	MentionEach MentionType = iota
	MentionAll

	MentionAllUID = "-1"
)

type TMention struct {
	UID  string      `json:"uid"` // User ID being mentioned, or "-1" for mention all
	Pos  int         `json:"pos"` // Mention position
	Len  int         `json:"len"` // Mention length
	Type MentionType `json:"type"`
}

func (m *TMention) IsValid() bool {
	if m.Type == 1 && m.UID == MentionAllUID {
		return true
	}
	if m.Type == 0 && m.UID != "" && m.UID != MentionAllUID && m.Len > 0 {
		return true
	}
	return false
}

type Content struct {
	Raw            json.RawMessage
	String         *string
	Attachment     *TAttachmentContent
	DeletedContent []TDeletedContent
	Other          TOtherContent
	//    []TOtherContent
}

func (c *Content) UnmarshalJSON(data []byte) error {
	*c = Content{}
	if len(data) > 0 && data[0] == '[' {
		var cards []struct {
			Type string `json:"type"`
		}
		if json.Unmarshal(data, &cards) == nil && len(cards) > 0 && (cards[0].Type == "l.a.header.only" || cards[0].Type == "l.a.header.full" || cards[0].Type == "l.a.child.full") {
			c.Raw = append(json.RawMessage(nil), data...)
			return nil
		}
	}
	if len(data) > 0 && data[0] == '{' {
		// Keep the complete object. Photo payloads can contain a title and
		// additional URL fields that TAttachmentContent does not represent.
		// Preserve raw JSON as well so 64-bit integer IDs remain exact.
		var other TOtherContent
		if err := json.Unmarshal(data, &other); err != nil {
			return err
		}
		c.Raw = append(json.RawMessage(nil), data...)
		c.Other = other
		var attach TAttachmentContent
		if err := json.Unmarshal(data, &attach); err == nil && attach.Title != "" {
			c.Attachment = &attach
		}
		return nil
	}
	var s string
	if err := json.Unmarshal(data, &s); err == nil {
		c.String = &s
		return nil
	}

	var attach TAttachmentContent
	if err := json.Unmarshal(data, &attach); err == nil && attach.Title != "" {
		c.Attachment = &attach
		return nil
	}

	var deletedContent []TDeletedContent
	if err := json.Unmarshal(data, &deletedContent); err == nil {
		c.DeletedContent = deletedContent
		return nil
	}

	var other TOtherContent
	if err := json.Unmarshal(data, &other); err == nil {
		c.Other = other
		return nil
	}

	return errs.NewZCA("Content: data did not match any known content type", "Content.UnmarshalJSON")
}

func (c Content) MarshalJSON() ([]byte, error) {
	if c.Raw != nil {
		return c.Raw, nil
	}
	if c.String != nil {
		return json.Marshal(c.String)
	}
	if c.Other != nil {
		return json.Marshal(c.Other)
	}
	if c.Attachment != nil {
		return json.Marshal(c.Attachment)
	}
	if c.DeletedContent != nil {
		return json.Marshal(c.DeletedContent)
	}
	return []byte("null"), nil
}

type OutboundMessage struct {
	MsgID    string
	CliMsgID string
	UIDFrom  string
	IDTo     string
	MsgType  string
	ST       int
	AT       int
	CMD      int
	TS       int64
}
