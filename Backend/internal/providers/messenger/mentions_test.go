package messenger

import (
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/whatsmeow/proto/waCommon"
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
