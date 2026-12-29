package instagram

import (
	"go.mau.fi/mautrix-meta/pkg/instameow/slidetypes"
	"messenger-native/backend/internal/domain"
	"net/url"
	"sort"
	"strconv"
	"strings"
)

type thread struct {
	ID                  string                `json:"id"`
	URLID               string                `json:"urlID"`
	Title               string                `json:"title"`
	Snippet             string                `json:"snippet"`
	LastMessageOutgoing bool                  `json:"lastMessageOutgoing,omitempty"`
	LastSenderName      string                `json:"lastSenderName,omitempty"`
	LastMessageKind     string                `json:"lastMessageKind,omitempty"`
	LastAttachmentName  string                `json:"lastAttachmentName,omitempty"`
	AvatarURL           string                `json:"avatarURL"`
	AvatarMembers       []domain.AvatarMember `json:"avatarMembers,omitempty"`
	MemberCount         int                   `json:"memberCount,omitempty"`
	UpdatedAt           int64                 `json:"updatedAt"`
	Unread              bool                  `json:"unread"`
	Muted               bool                  `json:"muted"`
	Pinned              bool                  `json:"pinned"`
	IsGroup             bool                  `json:"isGroup"`
	Folder              string                `json:"folder"`
	Blocked             *bool                 `json:"blocked,omitempty"`
}
type textMention struct {
	UserID string `json:"userID"`
	Offset int    `json:"offset"`
	Length int    `json:"length"`
	Type   string `json:"type"`
}

type message struct {
	ID          string        `json:"id"`
	ThreadID    string        `json:"threadID"`
	SenderID    string        `json:"senderID"`
	SenderName  string        `json:"senderName"`
	Body        string        `json:"body"`
	Timestamp   int64         `json:"timestamp"`
	Outgoing    bool          `json:"outgoing"`
	Attachments []attachment  `json:"attachments"`
	Reactions   []reaction    `json:"reactions"`
	ReplyTo     *reply        `json:"replyTo,omitempty"`
	Mentions    []textMention `json:"mentions,omitempty"`
	Edited      bool          `json:"edited"`
	CanForward  bool          `json:"canForward"`
	Poll        *poll         `json:"poll,omitempty"`
}
type poll struct {
	PollID   int64        `json:"pollID"`
	Question string       `json:"question"`
	Options  []pollOption `json:"options"`
}
type pollOption struct {
	OptionID  int64  `json:"optionID"`
	Text      string `json:"text"`
	VoteCount int    `json:"voteCount"`
	Voted     bool   `json:"voted"`
}
type reaction struct {
	Emoji    string   `json:"emoji"`
	Count    int      `json:"count"`
	ActorIDs []string `json:"actorIDs"`
}
type reply struct {
	SenderName string      `json:"senderName"`
	Snippet    string      `json:"snippet"`
	TargetID   string      `json:"targetID"`
	Attachment *attachment `json:"attachment,omitempty"`
}
type attachment struct {
	ID                 string  `json:"id"`
	Kind               string  `json:"kind"`
	URL                string  `json:"url"`
	AspectRatio        float64 `json:"aspectRatio,omitempty"`
	Title              string  `json:"title,omitempty"`
	PreviewURL         string  `json:"previewURL,omitempty"`
	PreviewDescription string  `json:"previewDescription,omitempty"`
}

func instagramPreviewURL(raw string) string {
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.User != nil || (u.Port() != "" && u.Port() != "443") {
		return ""
	}
	host := strings.ToLower(u.Hostname())
	for _, allowed := range []string{"cdninstagram.com", "fbcdn.net"} {
		if host == allowed || strings.HasSuffix(host, "."+allowed) {
			return u.String()
		}
	}
	return ""
}

func mapThread(t *slidetypes.ThreadInfo, viewer string) thread {
	out := thread{ID: t.ID, URLID: t.ThreadID, Title: t.ThreadTitle, AvatarURL: t.ThreadImageURL, UpdatedAt: t.LastActivityTimestampMS.UnixMilli(), Unread: snapshotUnread(t, viewer), IsGroup: t.IsGroup}
	if t.IsMuted != nil {
		out.Muted = *t.IsMuted
	}
	if t.IsPin != nil {
		out.Pinned = *t.IsPin
	}
	if t.SystemFolder == "PENDING" || t.SystemFolder == "SPAM" {
		out.Folder = "pending"
	}
	for _, u := range t.Users {
		if u == nil || strconv.FormatInt(u.InteropMessagingUserFBID, 10) == viewer {
			continue
		}
		if !t.IsGroup && len(t.Users) == 1 {
			out.Blocked = u.FriendshipStatus.Blocking
		}
		name := u.FullName
		if name == "" {
			name = u.Username
		}
		if out.Title == "" {
			out.Title = name
		}
		if !t.IsGroup && out.AvatarURL == "" {
			out.AvatarURL = u.ProfilePicURL
		}
	}
	if t.IsGroup && strings.TrimSpace(out.AvatarURL) == "" {
		out.AvatarURL = ""
		users := append(append([]*slidetypes.User{}, t.Users...), t.Viewer)
		sort.SliceStable(users, func(i, j int) bool {
			a, b := users[i], users[j]
			if a == nil || a.ID == "" {
				return false
			}
			if b == nil || b.ID == "" {
				return true
			}
			aSelf := strconv.FormatInt(a.InteropMessagingUserFBID, 10) == viewer
			bSelf := strconv.FormatInt(b.InteropMessagingUserFBID, 10) == viewer
			if aSelf != bSelf {
				return !aSelf
			}
			return a.ID < b.ID
		})
		seen := map[string]bool{}
		for _, u := range users {
			if u == nil || u.ID == "" || seen[u.ID] {
				continue
			}
			seen[u.ID] = true
			out.MemberCount++
			if len(out.AvatarMembers) < 4 {
				name := u.FullName
				if name == "" {
					name = u.Username
				}
				if name == "" {
					name = u.ID
				}
				out.AvatarMembers = append(out.AvatarMembers, domain.AvatarMember{ID: u.ID, Name: name, AvatarURL: u.ProfilePicURL})
			}
		}
	}
	if out.Title == "" {
		out.Title = "Instagram chat"
	}
	if m := latestVisibleMessage(t); m != nil {
		attKind, attName := instagramMessagePreviewAttachment(m)
		if preview, kind, name := domain.InferMessagePreview(m.TextBody, attKind, attName); preview != "" {
			out.Snippet = preview
			out.LastMessageKind = kind
			out.LastAttachmentName = name
		} else {
			out.Snippet = "Media message"
		}
		out.LastMessageOutgoing = viewer != "" && strconv.FormatInt(m.SenderFBID, 10) == viewer
		if out.IsGroup && !out.LastMessageOutgoing && m.Sender != nil {
			out.LastSenderName = strings.TrimSpace(m.Sender.Name)
		}
	}
	return out
}

func isReactionActionLog(m *slidetypes.Message) bool {
	if m == nil {
		return false
	}
	admin, ok := m.Content.Content.(*slidetypes.MessageContentAdminText)
	return ok && admin != nil && admin.IsReactionActionLog
}

func latestVisibleMessage(t *slidetypes.ThreadInfo) *slidetypes.Message {
	if t == nil || t.SlideMessages == nil {
		return nil
	}
	for _, edge := range t.SlideMessages.Edges {
		if edge.Node != nil && !isReactionActionLog(edge.Node) {
			return edge.Node
		}
	}
	return nil
}

func instagramMessagePreviewAttachment(m *slidetypes.Message) (kind, name string) {
	if m == nil {
		return "", ""
	}
	switch c := m.Content.Content.(type) {
	case *slidetypes.MessageContentImage, *slidetypes.MessageContentMultiMedia:
		return "image", ""
	case *slidetypes.MessageContentRavenImage:
		if c.ViewMode == slidetypes.RavenViewModeKeepInChat {
			return "image", ""
		}
	case *slidetypes.MessageContentVideo:
		return "video", ""
	case *slidetypes.MessageContentRavenVideo:
		if c.ViewMode == slidetypes.RavenViewModeKeepInChat {
			return "video", ""
		}
	case *slidetypes.MessageContentAudio:
		return "audio", ""
	case *slidetypes.MessageContentFile:
		return "file", c.FileName
	case *slidetypes.MessageContentSticker:
		return "sticker", ""
	case *slidetypes.MessageContentAnimatedMedia:
		for _, a := range c.AnimatedMedia {
			if a != nil && a.IsSticker {
				return "sticker", ""
			}
		}
		if len(c.AnimatedMedia) > 0 {
			return "image", ""
		}
	}
	return "", ""
}

func mapMessage(m *slidetypes.Message, threadID string, ownFBID int64) message {
	out := message{ID: m.MessageID, ThreadID: threadID, SenderID: strconv.FormatInt(m.SenderFBID, 10), Body: m.TextBody, Timestamp: m.TimestampMS.UnixMilli(), Outgoing: m.SenderFBID == ownFBID, Attachments: []attachment{}, Reactions: []reaction{}}
	if m.Sender != nil {
		out.SenderName = m.Sender.Name
	}
	if out.SenderName == "" {
		out.SenderName = out.SenderID
	}
	if out.ID == "" {
		out.ID = m.ID
	}
	add := func(a *slidetypes.Attachment, kind string) {
		if a == nil || a.AttachmentCDNURL == "" {
			return
		}
		ratio := 0.0
		if a.PreviewWidth > 0 && a.PreviewHeight > 0 {
			ratio = float64(a.PreviewWidth) / float64(a.PreviewHeight)
		}
		id := a.AttachmentFBID
		if id == "" {
			id = a.AttachmentCDNURL
		}
		out.Attachments = append(out.Attachments, attachment{ID: id, Kind: kind, URL: a.AttachmentCDNURL, PreviewURL: instagramPreviewURL(a.PreviewCDNURL), AspectRatio: ratio})
	}
	for _, r := range m.Reactions {
		if r == nil || r.Reaction == "" {
			continue
		}
		found := false
		for i := range out.Reactions {
			if out.Reactions[i].Emoji == r.Reaction {
				out.Reactions[i].Count++
				out.Reactions[i].ActorIDs = append(out.Reactions[i].ActorIDs, strconv.FormatInt(r.SenderFBID, 10))
				found = true
				break
			}
		}
		if !found {
			out.Reactions = append(out.Reactions, reaction{Emoji: r.Reaction, Count: 1, ActorIDs: []string{strconv.FormatInt(r.SenderFBID, 10)}})
		}
	}
	for _, mention := range m.Mentions {
		if mention == nil || mention.Length <= 0 || mention.Offset < 0 {
			continue
		}
		kind := "person"
		if mention.ProfileRangeType == slidetypes.ProfileRangeTypeThread || mention.ProfileRangeType == slidetypes.ProfileRangeTypeThreadActive {
			kind = "everyone"
		}
		out.Mentions = append(out.Mentions, textMention{
			UserID: strconv.FormatInt(mention.UserFBID, 10),
			Offset: mention.Offset,
			Length: mention.Length,
			Type:   kind,
		})
	}
	if m.RepliedToMessage != nil {
		target := m.RepliedToMessage
		name := strconv.FormatInt(target.SenderFBID, 10)
		if target.Sender != nil && target.Sender.Name != "" {
			name = target.Sender.Name
		}
		targetID := target.MessageID
		if targetID == "" {
			targetID = target.ID
			if targetID == "" {
				targetID = m.RepliedToMessageID
			}
		}
		out.ReplyTo = &reply{SenderName: name, Snippet: target.TextBody, TargetID: targetID}
		// Map only the original, avoiding nested reply chains.
		original := *target
		original.RepliedToMessage = nil
		mapped := mapMessage(&original, threadID, ownFBID)
		for _, a := range mapped.Attachments {
			if a.Kind == "link" {
				out.ReplyTo.Snippet = a.URL
				break
			}
			if (a.Kind == "image" || a.Kind == "sticker") && a.URL != "" {
				copy := a
				out.ReplyTo.Attachment = &copy
				break
			}
		}
	}
	if out.ReplyTo == nil && m.RepliedToMessageID != "" {
		out.ReplyTo = &reply{TargetID: m.RepliedToMessageID}
	}
	out.Edited = len(m.SlideEditHistory) > 0
	switch c := m.Content.Content.(type) {
	case *slidetypes.MessageContentPoll:
		p := &poll{PollID: c.PollID, Question: c.Question, Options: []pollOption{}}
		for _, option := range c.Options {
			mapped := pollOption{OptionID: option.ID, Text: option.Text, VoteCount: len(option.VoterFBIDs)}
			for _, voter := range option.VoterFBIDs {
				if voter == ownFBID {
					mapped.Voted = true
				}
			}
			p.Options = append(p.Options, mapped)
		}
		out.Poll = p
	case *slidetypes.MessageContentText:
		if out.Body == "" {
			out.Body = c.TextBody
		}
		out.CanForward = strings.TrimSpace(out.Body) != ""
	case *slidetypes.MessageContentImage:
		for _, a := range c.Attachments {
			add(a, "image")
		}
	case *slidetypes.MessageContentVideo:
		for _, a := range c.Videos {
			add(a, "video")
		}
	case *slidetypes.MessageContentRavenImage:
		if c.ViewMode == slidetypes.RavenViewModeKeepInChat {
			add(c.Attachment, "image")
		} else {
			out.Body = "Disappearing media"
		}
	case *slidetypes.MessageContentRavenVideo:
		if c.ViewMode == slidetypes.RavenViewModeKeepInChat {
			add(c.Attachment, "video")
		} else {
			out.Body = "Disappearing media"
		}
	case *slidetypes.MessageContentAudio:
		for _, a := range c.AudioAttachments {
			if a == nil || a.AttachmentCDNURL == "" {
				continue
			}
			id := a.AttachmentFBID
			if id == "" {
				id = a.AttachmentCDNURL
			}
			out.Attachments = append(out.Attachments, attachment{ID: id, Kind: "audio", URL: a.AttachmentCDNURL})
		}
	case *slidetypes.MessageContentMultiMedia:
		for _, a := range c.Attachments {
			add(a, "image")
		}
	case *slidetypes.MessageContentFile:
		before := len(out.Attachments)
		add(c.Attachment, "file")
		if len(out.Attachments) > before {
			out.Attachments[before].Title = c.FileName
		}
	case *slidetypes.MessageContentSticker:
		if c.PreviewURL != "" {
			out.Attachments = append(out.Attachments, attachment{ID: c.PreviewURL, Kind: "sticker", URL: c.PreviewURL})
		}
	case *slidetypes.MessageContentAnimatedMedia:
		for _, a := range c.AnimatedMedia {
			if a == nil || a.PreviewCDNURL == "" {
				continue
			}
			kind := "image"
			if a.IsSticker {
				kind = "sticker"
			}
			out.Attachments = append(out.Attachments, attachment{ID: a.PreviewCDNURL, Kind: kind, URL: a.PreviewCDNURL})
		}
	case *slidetypes.MessageContentAdminText:
		if out.Body == "" {
			for _, f := range c.TextFragments {
				out.Body += f.Plaintext
			}
		}
	case *slidetypes.MessageContentXMA:
		if c.XMATextBody != "" && out.Body == "" {
			out.Body = c.XMATextBody
		}
		if c.XMA != nil {
			target, err := url.Parse(c.XMA.TargetURL)
			if err == nil && target.Scheme == "https" && target.Host != "" && target.User == nil {
				title := c.XMA.TitleText
				if title == "" {
					title = c.XMA.XMATitle
				}
				link := attachment{ID: target.String(), Kind: "link", URL: target.String(), Title: title, PreviewDescription: c.XMA.SubtitleText}
				preview := c.XMA.PreviewImage
				if preview == nil {
					preview = c.XMA.XMAPreviewImage
				}
				if preview != nil {
					link.PreviewURL = instagramPreviewURL(preview.URL)
					if link.PreviewURL == "" {
						link.PreviewURL = instagramPreviewURL(preview.FallbackURL)
					}
					if preview.Width > 0 && preview.Height > 0 {
						link.AspectRatio = float64(preview.Width) / float64(preview.Height)
					}
				}
				out.Attachments = append(out.Attachments, link)
			}
		}
	}
	if !out.CanForward && out.Body == "" && len(out.Attachments) == 1 {
		a := out.Attachments[0]
		fbid, err := strconv.ParseInt(a.ID, 10, 64)
		out.CanForward = err == nil && fbid > 0 && (a.Kind == "image" || a.Kind == "video" || a.Kind == "audio")
		switch m.Content.Content.(type) {
		case *slidetypes.MessageContentImage, *slidetypes.MessageContentVideo, *slidetypes.MessageContentAudio, *slidetypes.MessageContentMultiMedia:
		default:
			out.CanForward = false
		}
	}
	if out.Body == "" && len(out.Attachments) == 0 && out.Poll == nil && m.Content.Content != nil {
		out.Body = "Instagram message"
	}
	return out
}
