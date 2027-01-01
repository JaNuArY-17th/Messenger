package api

import (
	"testing"

	"github.com/amrakk/zcago/model"
)

func TestSendMessageQuoteBuildAttachmentNilSafe(t *testing.T) {
	q := &SendMessageQuote{
		MsgType: "chat.photo",
		Content: model.Content{
			Other: model.TOtherContent{"href": "https://example.com/a.jpg"},
		},
	}
	got := q.BuildAttachmentMessagePayload()
	m, ok := got.(map[string]any)
	if !ok || len(m) != 0 {
		t.Fatalf("expected empty map when Attachment is nil, got %#v", got)
	}
}

func TestSendMessageQuoteGetMessageType(t *testing.T) {
	cases := map[string]int{
		"chat.link":         38,
		"chat.video.msg":    44,
		"share.file":        46,
		"chat.location.new": 43,
	}
	for msgType, want := range cases {
		q := &SendMessageQuote{MsgType: msgType}
		if got := q.GetMessageType(); got != want {
			t.Fatalf("GetMessageType(%q) = %d, want %d", msgType, got, want)
		}
	}
}
