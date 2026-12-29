package instagram

import (
	"testing"
	"time"

	"go.mau.fi/mautrix-meta/pkg/instameow/slidetypes"
	"go.mau.fi/util/jsontime"
)

func TestMapThreadUsesWebIDAndExcludesViewer(t *testing.T) {
	muted := true
	thread := &slidetypes.ThreadInfo{
		ID: "short", ThreadID: "long", IsMuted: &muted, MarkedAsUnread: true,
		LastActivityTimestampMS: jsontime.UnixMilliString{Time: time.UnixMilli(1234)},
		Users: []*slidetypes.User{nil, {ID: "self", InteropMessagingUserFBID: 1, FullName: "Me"},
			{ID: "peer", InteropMessagingUserFBID: 2, Username: "alice", ProfilePicURL: "https://example.com/avatar"}},
	}
	got := mapThread(thread, "1")
	if got.ID != "short" || got.URLID != "long" || got.Title != "alice" || !got.Muted || !got.Unread || got.UpdatedAt != 1234 {
		t.Fatalf("unexpected thread: %+v", got)
	}
}
func TestMapMessageReactionsAndReply(t *testing.T) {
	m := &slidetypes.Message{MessageID: "m", SenderFBID: 42, TextBody: "hello",
		Reactions:        []*slidetypes.Reaction{nil, {Reaction: "❤️", SenderFBID: 42}, {Reaction: "❤️", SenderFBID: 7}},
		RepliedToMessage: &slidetypes.Message{MessageID: "old", SenderFBID: 7, TextBody: "previous"},
		Content: slidetypes.MessageContentWrapper{Content: &slidetypes.MessageContentImage{
			Attachments: []*slidetypes.Attachment{nil, {AttachmentCDNURL: "https://example.com/image", PreviewWidth: 4, PreviewHeight: 2}},
		}},
	}
	got := mapMessage(m, "thread", 42)
	if !got.Outgoing || got.ReplyTo == nil || got.ReplyTo.TargetID != "old" || len(got.Reactions) != 1 || got.Reactions[0].Count != 2 ||
		len(got.Attachments) != 1 || got.Attachments[0].AspectRatio != 2 || got.Attachments[0].ID == "" {
		t.Fatalf("unexpected message: %+v", got)
	}
}
func TestSendIDs(t *testing.T) {
	for _, id := range []string{"123", "abc_123", "new-123"} {
		if !validSendID(id) {
			t.Errorf("rejected %q", id)
		}
	}
	for _, id := range []string{"", "new-0", "new--1", "../123", "a/b", "new-99999999999999999999999"} {
		if validSendID(id) {
			t.Errorf("accepted %q", id)
		}
	}
}

func TestDisappearingMediaDoesNotExposeURL(t *testing.T) {
	attachment := &slidetypes.Attachment{AttachmentCDNURL: "https://example.com/private"}
	for _, content := range []slidetypes.MessageContent{
		&slidetypes.MessageContentRavenImage{ViewMode: slidetypes.RavenViewModeViewOnce, Attachment: attachment},
		&slidetypes.MessageContentRavenVideo{ViewMode: slidetypes.RavenViewModeViewTwice, Attachment: attachment},
	} {
		got := mapMessage(&slidetypes.Message{Content: slidetypes.MessageContentWrapper{Content: content}}, "thread", 1)
		if len(got.Attachments) != 0 || got.Body != "Disappearing media" {
			t.Fatalf("disappearing media exposed: %+v", got)
		}
	}
}

func TestMapParticipantsUsesInstagramIDsForAdminActions(t *testing.T) {
	thread := &slidetypes.ThreadInfo{
		Users: []*slidetypes.User{
			{ID: "ig-peer", InteropMessagingUserFBID: 7, FullName: "Peer"},
			{ID: "ig-self", InteropMessagingUserFBID: 42, FullName: "Self"},
			nil,
		},
		Viewer:       &slidetypes.User{ID: "ig-self", InteropMessagingUserFBID: 42},
		AdminUserIDs: []string{"ig-self"},
		Nicknames:    []slidetypes.Nickname{{EIMUID: 7, Nickname: "Partner"}},
	}
	got := mapParticipants(thread, "42")
	if len(got) != 2 || got[0].Nickname != "Partner" || got[0].ContactID != "ig-peer" || got[0].IsSelf ||
		!got[1].IsSelf || got[1].IsAdmin == nil || !*got[1].IsAdmin || *got[0].IsAdmin {
		t.Fatalf("unexpected participants: %+v", got)
	}
}

func TestMapSharedLinksAndPendingThreads(t *testing.T) {
	thread := mapThread(&slidetypes.ThreadInfo{SystemFolder: "PENDING"}, "42")
	if thread.Folder != "pending" {
		t.Fatalf("unexpected folder: %+v", thread)
	}
	for _, target := range []string{"javascript:alert(1)", "http://example.com", "https://user@example.com"} {
		msg := mapMessage(&slidetypes.Message{Content: slidetypes.MessageContentWrapper{
			Content: &slidetypes.MessageContentXMA{XMA: &slidetypes.XMAContent{TargetURL: target}},
		}}, "t", 1)
		if len(msg.Attachments) != 0 {
			t.Fatalf("unsafe link exposed: %+v", msg)
		}
	}
	msg := mapMessage(&slidetypes.Message{Content: slidetypes.MessageContentWrapper{
		Content: &slidetypes.MessageContentXMA{XMA: &slidetypes.XMAContent{TargetURL: "https://example.com", TitleText: "Example"}},
	}}, "t", 1)
	if len(msg.Attachments) != 1 || msg.Attachments[0].Kind != "link" || msg.Attachments[0].Title != "Example" {
		t.Fatalf("unexpected link: %+v", msg)
	}
}

func TestMapPollReadOnly(t *testing.T) {
	content := &slidetypes.MessageContentPoll{PollID: 10, Question: "Which?", Options: []slidetypes.PollOption{
		{ID: 1, Text: "A", VoterFBIDs: []int64{42, 7}}, {ID: 2, Text: "B"},
	}}
	got := mapMessage(&slidetypes.Message{Content: slidetypes.MessageContentWrapper{Content: content}}, "t", 42)
	if got.Poll == nil || got.Poll.PollID != 10 || len(got.Poll.Options) != 2 ||
		!got.Poll.Options[0].Voted || got.Poll.Options[0].VoteCount != 2 || got.Poll.Options[1].Voted {
		t.Fatalf("unexpected poll: %+v", got.Poll)
	}
}

func TestOnlyTextMessagesCanBeForwarded(t *testing.T) {
	cases := []struct {
		content slidetypes.MessageContent
		want    bool
	}{
		{&slidetypes.MessageContentText{TextBody: "hello"}, true},
		{&slidetypes.MessageContentText{TextBody: "  "}, false},
		{&slidetypes.MessageContentRavenImage{ViewMode: slidetypes.RavenViewModeViewOnce}, false},
	}
	for _, tc := range cases {
		got := mapMessage(&slidetypes.Message{Content: slidetypes.MessageContentWrapper{Content: tc.content}}, "t", 1)
		if got.CanForward != tc.want {
			t.Fatalf("%T: forward=%v", tc.content, got.CanForward)
		}
	}
}

func TestForwardableMediaRequiresSinglePersistentAttachment(t *testing.T) {
	for _, tc := range []struct {
		id    string
		count int
		want  bool
	}{
		{"123", 1, true}, {"https://example.com/image", 1, false}, {"123", 2, false},
	} {
		items := make([]*slidetypes.Attachment, tc.count)
		for i := range items {
			items[i] = &slidetypes.Attachment{AttachmentFBID: tc.id, AttachmentCDNURL: "https://example.com/image"}
		}
		got := mapMessage(&slidetypes.Message{Content: slidetypes.MessageContentWrapper{Content: &slidetypes.MessageContentImage{Attachments: items}}}, "t", 1)
		if got.CanForward != tc.want {
			t.Fatalf("%+v: forward=%v", tc, got.CanForward)
		}
	}
}

func TestSharedLinkPreviewUsesTrustedCDN(t *testing.T) {
	for _, tc := range []struct {
		url  string
		want bool
	}{
		{"https://scontent.cdninstagram.com/a", true}, {"https://video.fbcdn.net/a", true},
		{"https://cdninstagram.com.evil.test/a", false}, {"http://fbcdn.net/a", false},
		{"https://user@fbcdn.net/a", false}, {"https://fbcdn.net:444/a", false},
	} {
		if got := instagramPreviewURL(tc.url) != ""; got != tc.want {
			t.Errorf("%s: %v", tc.url, got)
		}
	}
	msg := mapMessage(&slidetypes.Message{Content: slidetypes.MessageContentWrapper{Content: &slidetypes.MessageContentXMA{
		XMA: &slidetypes.XMAContent{TargetURL: "https://example.com/post", SubtitleText: "Post",
			PreviewImage: &slidetypes.XMAPreviewImage{URL: "https://scontent.cdninstagram.com/a", Width: 4, Height: 2}},
	}}}, "t", 1)
	if len(msg.Attachments) != 1 || msg.Attachments[0].PreviewURL == "" || msg.Attachments[0].AspectRatio != 2 {
		t.Fatalf("unexpected preview: %+v", msg.Attachments)
	}
}

func TestGroupAvatarMembersAndPicturePrecedence(t *testing.T) {
	group := &slidetypes.ThreadInfo{IsGroup: true, Users: []*slidetypes.User{
		{ID: "self", InteropMessagingUserFBID: 42, FullName: "Me"},
		{ID: "b", InteropMessagingUserFBID: 2, Username: "bob", ProfilePicURL: "https://example.com/b"},
		nil, {ID: "a", InteropMessagingUserFBID: 1, FullName: "Alice"},
		{ID: "a", InteropMessagingUserFBID: 1},
	}, Viewer: &slidetypes.User{ID: "self", InteropMessagingUserFBID: 42}}
	got := mapThread(group, "42")
	if got.AvatarURL != "" || len(got.AvatarMembers) != 3 ||
		got.AvatarMembers[0].ID != "a" || got.AvatarMembers[1].Name != "bob" ||
		got.AvatarMembers[2].ID != "self" {
		t.Fatalf("unexpected group: %+v", got)
	}
	group.ThreadImageURL = "https://example.com/group"
	got = mapThread(group, "42")
	if got.AvatarURL != group.ThreadImageURL || len(got.AvatarMembers) != 0 {
		t.Fatalf("group picture not preserved: %+v", got)
	}
	group.IsGroup = false
	group.ThreadImageURL = ""
	got = mapThread(group, "42")
	if got.AvatarURL != "https://example.com/b" || len(got.AvatarMembers) != 0 {
		t.Fatalf("unexpected direct chat: %+v", got)
	}
}

func TestIsReactionActionLogAndMapThreadSkipsIt(t *testing.T) {
	reactionLog := &slidetypes.Message{
		MessageID:  "log-1",
		SenderFBID: 7,
		Content: slidetypes.MessageContentWrapper{
			Content: &slidetypes.MessageContentAdminText{
				IsReactionActionLog: true,
				TextFragments:       []slidetypes.TextFragment{{Plaintext: "Reacted 😂 to your message"}},
			},
		},
	}
	normalAdmin := &slidetypes.Message{
		MessageID:  "admin-1",
		SenderFBID: 7,
		Content: slidetypes.MessageContentWrapper{
			Content: &slidetypes.MessageContentAdminText{
				IsReactionActionLog: false,
				TextFragments:       []slidetypes.TextFragment{{Plaintext: "Changed the theme"}},
			},
		},
	}
	normalText := &slidetypes.Message{
		MessageID:  "msg-1",
		SenderFBID: 7,
		TextBody:   "Hello",
		Content:    slidetypes.MessageContentWrapper{Content: &slidetypes.MessageContentText{TextBody: "Hello"}},
	}

	if !isReactionActionLog(reactionLog) {
		t.Fatal("expected reaction action log to be detected")
	}
	if isReactionActionLog(normalAdmin) || isReactionActionLog(normalText) || isReactionActionLog(nil) {
		t.Fatal("non-reaction messages must not be treated as reaction action logs")
	}

	thread := &slidetypes.ThreadInfo{
		SlideMessages: &slidetypes.SlideMessages{Edges: []slidetypes.Node[*slidetypes.Message]{
			{Node: reactionLog},
			{Node: normalText},
		}},
	}
	got := mapThread(thread, "42")
	if got.Snippet != "Hello" {
		t.Fatalf("expected snippet to skip reaction action log, got %q", got.Snippet)
	}

	onlyReaction := &slidetypes.ThreadInfo{
		SlideMessages: &slidetypes.SlideMessages{Edges: []slidetypes.Node[*slidetypes.Message]{
			{Node: reactionLog},
		}},
	}
	got = mapThread(onlyReaction, "42")
	if got.Snippet != "" {
		t.Fatalf("expected empty snippet when only reaction action log exists, got %q", got.Snippet)
	}
}
