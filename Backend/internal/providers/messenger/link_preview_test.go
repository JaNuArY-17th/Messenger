package messenger

import (
	"context"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"google.golang.org/protobuf/proto"
)

func TestExtendedTextLinkPreview(t *testing.T) {
	extended := &waConsumerApplication.ConsumerApplication_ExtendedTextMessage{
		Text:         &waCommon.MessageText{Text: proto.String("See this")},
		CanonicalURL: proto.String("https://example.com/post"),
		Title:        proto.String("A post"),
		Description:  proto.String("Details"),
	}
	consumer := &waConsumerApplication.ConsumerApplication{Payload: &waConsumerApplication.ConsumerApplication_Payload{
		Payload: &waConsumerApplication.ConsumerApplication_Payload_Content{Content: &waConsumerApplication.ConsumerApplication_Content{
			Content: &waConsumerApplication.ConsumerApplication_Content_ExtendedTextMessage{ExtendedTextMessage: extended},
		}},
	}}
	body, attachments := extractFBMessageContent(consumer, nil)
	if body != "See this" || len(attachments) != 1 || attachments[0].LinkURL != "https://example.com/post" || attachments[0].LinkDescription != "Details" {
		t.Fatalf("unexpected extraction: %q %+v", body, attachments)
	}
	extended.CanonicalURL = proto.String("javascript:alert(1)")
	_, attachments = extractFBMessageContent(consumer, nil)
	if len(attachments) != 0 {
		t.Fatal("unsafe URL accepted")
	}
}

func TestXmaLinkPreviewAndLatestSnippet(t *testing.T) {
	db := newThreadMessagesTestDB(t)
	ctx := context.Background()
	if _, err := db.Exec(`INSERT INTO threads(id,title,updated_at) VALUES ('42','Chat',100)`); err != nil {
		t.Fatal(err)
	}
	batch := &table.LSTable{
		LSInsertMessage: []*table.LSInsertMessage{
			{MessageId: "old", ThreadKey: 42, SenderId: 7, Text: "older", TimestampMs: 90},
			{MessageId: "new", ThreadKey: 42, SenderId: 7, Text: "...", TimestampMs: 100},
		},
		LSInsertXmaAttachment: []*table.LSInsertXmaAttachment{{
			AttachmentFbid: "xma", MessageId: "new", ActionUrl: "https://example.com/post",
			PreviewUrl: "https://scontent.fbcdn.net/preview.jpg", PlayableUrl: "https://scontent.fbcdn.net/video.mp4",
			TitleText: "A post", DescriptionText: "Details", PreviewWidth: 800, PreviewHeight: 400,
		}},
	}
	if err := persistTable(ctx, db, batch); err != nil {
		t.Fatal(err)
	}
	metadata, err := loadMessageMetadata(ctx, db, []string{"new"})
	if err != nil {
		t.Fatal(err)
	}
	links := metadata["new"].Attachments
	if len(links) != 1 || links[0]["kind"] != "link" || links[0]["url"] != "https://example.com/post" || links[0]["previewURL"] != "messengernative-media://media/xma" || links[0]["previewDescription"] != "Details" {
		t.Fatalf("unexpected preview: %+v", links)
	}
	var snippet string
	if err := db.QueryRow(`SELECT snippet FROM threads WHERE id='42'`).Scan(&snippet); err != nil || snippet != "A post" {
		t.Fatalf("snippet %q: %v", snippet, err)
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback()
	if _, err := tx.Exec(`UPDATE threads SET updated_at=200,snippet='newer server message' WHERE id='42'`); err != nil {
		t.Fatal(err)
	}
	if err := refreshThreadSnippet(ctx, tx, "42"); err != nil {
		t.Fatal(err)
	}
	if err := tx.QueryRow(`SELECT snippet FROM threads WHERE id='42'`).Scan(&snippet); err != nil || snippet != "newer server message" {
		t.Fatalf("older page replaced snippet: %q %v", snippet, err)
	}
}

func TestRefreshThreadSnippetSameSecondE2EEAndStaleThreadSnapshot(t *testing.T) {
	ctx := context.Background()
	db := newThreadMessagesTestDB(t)
	// Seed thread with ms-precision Lightspeed updated_at and a newer E2EE message truncated to the same second.
	if _, err := db.Exec(`INSERT INTO threads(id,title,snippet,updated_at,folder) VALUES ('42','Thanh Thủy','Thấy chưa c',1798303405789,'inbox')`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO messages(id,thread_id,sender_id,body,timestamp,outgoing) VALUES ('m-e2ee','42','1','Hẹn cả c nữa',1798303405000,1)`); err != nil {
		t.Fatal(err)
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := refreshThreadSnippet(ctx, tx, "42"); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	var snippet string
	if err := db.QueryRow(`SELECT snippet FROM threads WHERE id='42'`).Scan(&snippet); err != nil || snippet != "Hẹn cả c nữa" {
		t.Fatalf("same-second E2EE snippet not refreshed: %q %v", snippet, err)
	}
	// A stale Lightspeed thread snapshot with older LastActivityTimestampMs must not overwrite the newer snippet.
	batch := &table.LSTable{
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{{
			ThreadKey:               42,
			ThreadName:              "Thanh Thủy",
			Snippet:                 "Thấy chưa c",
			LastActivityTimestampMs: 1798303000000,
			FolderName:              "inbox",
		}},
	}
	if err := persistTable(ctx, db, batch); err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRow(`SELECT snippet FROM threads WHERE id='42'`).Scan(&snippet); err != nil || snippet != "Hẹn cả c nữa" {
		t.Fatalf("stale snapshot overwrote snippet: %q %v", snippet, err)
	}
}
