package zalo

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

func TestReplyFromQuoteVariants(t *testing.T) {
	// Empty quote produces nil ReplyTo
	_, mappedEmpty, ok := mapMessage(model.NewUserMessage("42", model.TMessage{
		MsgID: "1", UIDFrom: "99", IDTo: "42", TS: "1700000000000",
		Content: model.Content{String: strPtr("plain")},
		Quote:   &model.TQuote{},
	}), false, "42")
	if !ok || mappedEmpty.ReplyTo != nil {
		t.Fatalf("expected nil ReplyTo for empty quote, got %+v", mappedEmpty.ReplyTo)
	}

	// Self-owned quote normalizes SenderName to "You" and falls back to CliMsgID
	_, mappedSelf, ok := mapMessage(model.NewUserMessage("42", model.TMessage{
		MsgID: "2", UIDFrom: "99", IDTo: "42", TS: "1700000000000",
		Content: model.Content{String: strPtr("ok")},
		Quote: &model.TQuote{
			OwnerID:  "42",
			FromD:    "My Real Name",
			CliMsgID: 888777,
			Msg:      "my message",
		},
	}), false, "42")
	if !ok || mappedSelf.ReplyTo == nil {
		t.Fatalf("expected ReplyTo")
	}
	if mappedSelf.ReplyTo.SenderName != "You" || mappedSelf.ReplyTo.TargetID != "888777" || mappedSelf.ReplyTo.Snippet != "my message" {
		t.Fatalf("unexpected self reply: %+v", mappedSelf.ReplyTo)
	}

	// Quoted photo attach on trusted Zalo CDN populates preview Attachment
	_, mappedPhoto, ok := mapMessage(model.NewUserMessage("42", model.TMessage{
		MsgID: "3", UIDFrom: "99", IDTo: "42", TS: "1700000000000",
		Content: model.Content{String: strPtr("nice pic")},
		Quote: &model.TQuote{
			OwnerID:     "99",
			GlobalMsgID: 555,
			Attach:      `{"hdUrl":"https://photo-stal.zdn.vn/full.jpg","thumb":"https://photo-stal.zdn.vn/thumb.jpg"}`,
		},
	}), false, "42")
	if !ok || mappedPhoto.ReplyTo == nil || mappedPhoto.ReplyTo.Attachment == nil {
		t.Fatalf("expected quoted photo attachment, got %+v", mappedPhoto.ReplyTo)
	}
	if mappedPhoto.ReplyTo.Attachment.URL != "https://photo-stal.zdn.vn/full.jpg" || mappedPhoto.ReplyTo.Attachment.PreviewURL != "https://photo-stal.zdn.vn/thumb.jpg" {
		t.Fatalf("unexpected quoted photo attachment: %+v", mappedPhoto.ReplyTo.Attachment)
	}

	// Untrusted attach host must not populate Attachment
	_, mappedUntrusted, ok := mapMessage(model.NewUserMessage("42", model.TMessage{
		MsgID: "4", UIDFrom: "99", IDTo: "42", TS: "1700000000000",
		Content: model.Content{String: strPtr("hmm")},
		Quote: &model.TQuote{
			OwnerID:     "99",
			GlobalMsgID: 556,
			Attach:      `{"hdUrl":"https://evil.example.com/x.jpg","thumb":"https://evil.example.com/t.jpg"}`,
		},
	}), false, "42")
	if !ok || mappedUntrusted.ReplyTo == nil || mappedUntrusted.ReplyTo.Attachment != nil {
		t.Fatalf("expected nil attachment for untrusted host, got %+v", mappedUntrusted.ReplyTo)
	}
}

func TestHydrateReplyResolvesNumericContactAndSelf(t *testing.T) {
	s := testState(t)
	if _, err := s.db.Exec(`INSERT INTO zalo_contacts(account,id,title,avatar) VALUES('42','10001','Minh Anh','')`); err != nil {
		t.Fatal(err)
	}
	msgs := []message{
		{ID: "m1", ReplyTo: &reply{SenderName: "10001", Snippet: "hi", TargetID: "999"}},
		{ID: "m2", ReplyTo: &reply{SenderName: "42", Snippet: "yo", TargetID: "998"}},
	}
	if err := s.hydrateReplyAttachments(context.Background(), "42", "u-10001", msgs); err != nil {
		t.Fatal(err)
	}
	if msgs[0].ReplyTo.SenderName != "Minh Anh" {
		t.Fatalf("expected resolved contact name 'Minh Anh', got %q", msgs[0].ReplyTo.SenderName)
	}
	if msgs[1].ReplyTo.SenderName != "You" {
		t.Fatalf("expected self name 'You', got %q", msgs[1].ReplyTo.SenderName)
	}
}

func TestSendReplyToPhotoUsesPhotoFallbackSnippet(t *testing.T) {
	s := testState(t)
	c := &fakeClient{}
	s.client = c
	meta, _ := json.Marshal(model.TMessage{
		MsgID: "77", UIDFrom: "42", IDTo: "123", MsgType: "chat.photo", TS: "1700000000000",
		Content: model.Content{Other: model.TOtherContent{"href": "https://photo-stal.zdn.vn/a.jpg"}},
	})
	if _, err := s.db.Exec("INSERT INTO zalo_message_meta VALUES('42','u-123','77',?)", string(meta)); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	s.routes(mux)
	handler := httpapi.AccountScope(mux, s.activeAccount, func(*http.Request) bool { return false })
	req := httptest.NewRequest("POST", "/v1/zalo/send/u-123", strings.NewReader(`{"requestID":"reply-photo","body":"dep qua","replyTo":"77"}`))
	req.Header.Set("X-Account-ID", "42")
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != 200 {
		t.Fatalf("status=%d body=%s", rec.Code, rec.Body.String())
	}
	if c.calls != 1 || c.last.Quote == nil {
		t.Fatalf("expected quote send, got calls=%d quote=%+v", c.calls, c.last.Quote)
	}
	var rawReply string
	if err := s.db.QueryRow("SELECT data FROM zalo_message_replies WHERE account='42' AND thread='u-123'").Scan(&rawReply); err != nil {
		t.Fatal(err)
	}
	var got reply
	if err := json.Unmarshal([]byte(rawReply), &got); err != nil {
		t.Fatal(err)
	}
	if got.SenderName != "You" || got.Snippet != "[Photo]" || got.TargetID != "77" {
		t.Fatalf("unexpected saved reply: %+v", got)
	}
}

func TestStoreSyncV2RowsPersistsEmbeddedQuote(t *testing.T) {
	s := testState(t)
	rawContent := `{"msg":"reply body","quote":{"ownerId":"123","globalMsgId":"500","msg":"original msg","fromD":"Lan"}}`
	rows := []syncV2StoredRow{{
		MsgID:      "501",
		ThreadKey:  "u-123",
		SenderID:   "42",
		SenderName: "You",
		Body:       "reply body",
		MsgType:    "webchat",
		RawContent: rawContent,
		TS:         1700000001000,
		Outgoing:   true,
		Reply:      extractSyncV2Quote(rawContent, "42"),
	}}
	imported, err := s.storeSyncV2Rows(context.Background(), "42", rows)
	if err != nil || imported != 1 {
		t.Fatalf("imported=%d err=%v", imported, err)
	}
	var rawReply string
	if err := s.db.QueryRow("SELECT data FROM zalo_message_replies WHERE account='42' AND thread='u-123' AND message='501'").Scan(&rawReply); err != nil {
		t.Fatalf("expected reply row in zalo_message_replies: %v", err)
	}
	var got reply
	if err := json.Unmarshal([]byte(rawReply), &got); err != nil {
		t.Fatal(err)
	}
	if got.TargetID != "500" || got.SenderName != "Lan" || got.Snippet != "original msg" {
		t.Fatalf("unexpected sync v2 reply: %+v", got)
	}
}

func strPtr(s string) *string { return &s }
