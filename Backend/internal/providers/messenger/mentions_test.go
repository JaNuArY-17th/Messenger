package messenger

import (
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"google.golang.org/protobuf/proto"
)

func TestBuildLightspeedMentions(t *testing.T) {
	mentions := buildLightspeedMentions(999, []textMention{
		{UserID: "12345", Offset: 0, Length: 18, Type: "person"},
		{UserID: "-1", Offset: 19, Length: 10, Type: "everyone"},
	})
	if len(mentions) != 2 {
		t.Fatalf("expected 2 mentions, got %d", len(mentions))
	}
	if mentions[0].ID != 12345 || mentions[0].Type != socket.MentionTypePerson || mentions[0].Offset != 0 || mentions[0].Length != 18 {
		t.Fatalf("unexpected person mention: %+v", mentions[0])
	}
	if mentions[1].ID != 999 || mentions[1].Type != socket.MentionTypeThread || mentions[1].Offset != 19 || mentions[1].Length != 10 {
		t.Fatalf("unexpected everyone mention: %+v", mentions[1])
	}
	data := mentions.ToData()
	if data.MentionIDs != "12345,999" || data.MentionTypes != "p,t" {
		t.Fatalf("unexpected MentionData: %+v", data)
	}
}

func TestApplyEncryptedMentions(t *testing.T) {
	msg := &waCommon.MessageText{}
	applyEncryptedMentions(msg, []textMention{
		{UserID: "12345", Offset: 0, Length: 5, Type: "person"},
		{UserID: "-1", Offset: 6, Length: 9, Type: "everyone"},
	})
	if len(msg.Mentions) != 1 || len(msg.MentionedJID) != 1 {
		t.Fatalf("expected 1 person mention and 1 JID, got %d / %d", len(msg.Mentions), len(msg.MentionedJID))
	}
	if len(msg.Commands) != 1 || msg.Commands[0].GetCommandType() != waCommon.Command_EVERYONE {
		t.Fatalf("expected 1 everyone command, got %+v", msg.Commands)
	}
}

func TestSerializeLightspeedMentionsRoundTrip(t *testing.T) {
	raw := serializeLightspeedMentions("123,456", "0,10", "5,9", "p,t")
	parsed := deserializeMentions(raw)
	if len(parsed) != 2 {
		t.Fatalf("expected 2 parsed mentions, got %d", len(parsed))
	}
	if parsed[0].Type != "person" || parsed[1].Type != "everyone" {
		t.Fatalf("unexpected types: %+v", parsed)
	}
}

func TestExtractEncryptedMentions(t *testing.T) {
	raw := "  😀 @Nguyễn An và @mọi người  "
	trimmed := "😀 @Nguyễn An và @mọi người"
	msg := &waCommon.MessageText{Text: proto.String(raw)}
	// Leading 2 spaces + 2 UTF-16 units for "😀" + 1 space => "@Nguyễn An" starts at 5, length 10.
	// "@mọi người" starts at 19, length 10.
	applyEncryptedMentions(msg, []textMention{
		{UserID: "12345", Offset: 5, Length: 10, Type: "person"},
		{UserID: "-1", Offset: 19, Length: 10, Type: "everyone"},
	})
	// Also append an out-of-bounds mention that must be filtered out.
	oobOff := uint32(999)
	oobLen := uint32(5)
	oobJID := "777@msgr"
	msg.Mentions = append(msg.Mentions, &waCommon.Mention{
		MentionedJID: &oobJID,
		Offset:       &oobOff,
		Length:       &oobLen,
	})

	extracted := extractEncryptedMentions(msg, raw, trimmed)
	if len(extracted) != 2 {
		t.Fatalf("expected 2 mentions, got %d: %+v", len(extracted), extracted)
	}
	if extracted[0] != (textMention{UserID: "12345", Offset: 3, Length: 10, Type: "person"}) {
		t.Fatalf("unexpected person mention after trim: %+v", extracted[0])
	}
	if extracted[1] != (textMention{UserID: "-1", Offset: 17, Length: 10, Type: "everyone"}) {
		t.Fatalf("unexpected everyone mention after trim: %+v", extracted[1])
	}
}

func TestExtractFBMessageContentWithMentions(t *testing.T) {
	msgText := &waCommon.MessageText{Text: proto.String("Chào @Linh nhé")}
	applyEncryptedMentions(msgText, []textMention{
		{UserID: "42", Offset: 5, Length: 5, Type: "person"},
	})
	consumer := &waConsumerApplication.ConsumerApplication{
		Payload: &waConsumerApplication.ConsumerApplication_Payload{
			Payload: &waConsumerApplication.ConsumerApplication_Payload_Content{
				Content: &waConsumerApplication.ConsumerApplication_Content{
					Content: &waConsumerApplication.ConsumerApplication_Content_MessageText{
						MessageText: msgText,
					},
				},
			},
		},
	}

	body, mentionsJSON, _ := extractFBMessageContentWithMentions(consumer, nil)
	if body != "Chào @Linh nhé" {
		t.Fatalf("unexpected body %q", body)
	}
	parsed := deserializeMentions(mentionsJSON)
	if len(parsed) != 1 || parsed[0] != (textMention{UserID: "42", Offset: 5, Length: 5, Type: "person"}) {
		t.Fatalf("unexpected mentions %+v (raw=%q)", parsed, mentionsJSON)
	}
}
