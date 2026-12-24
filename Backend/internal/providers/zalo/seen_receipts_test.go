package zalo

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

func TestSeenEventsAndMessagesReadReceipts(t *testing.T) {
	s := openTestZaloState(t)
	s.account = "1001"
	ctx := context.Background()

	_, err := s.db.Exec(`
		INSERT INTO zalo_contacts(account,id,title,avatar) VALUES
			('1001','2','An','https://cdn.example/an.jpg'),
			('1001','3','Binh','https://cdn.example/binh.jpg'),
			('1002','2','Other','https://cdn.example/other.jpg');
		INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES
			('1001','u-2','m1','1001','Me','First',1000,1,0),
			('1001','u-2','m2','1001','Me','Second',2000,1,0),
			('1001','u-2','m3','1001','Me','Third',3000,1,0),
			('1001','g-99','gm1','1001','Me','Group 1',1500,1,0),
			('1001','g-99','gm2','1001','Me','Group 2',2500,1,0),
			('1002','u-2','m2','1002','Me2','Acc2 msg',2000,1,0);
	`)
	if err != nil {
		t.Fatal(err)
	}

	// 1:1 UserSeenMessage matching RealMsgID = m2 (ts = 2000)
	s.handleSeenEvents(ctx, nil, "1001", []model.SeenMessage{
		model.NewUserSeenMessage(model.TUserSeenMessage{
			IDTo:      "2",
			MsgID:     "cli_2",
			RealMsgID: "m2",
		}),
	})

	// GroupSeenMessage with self ('1001') and two other members ('2', '3') at gm2 (ts = 2500)
	s.handleSeenEvents(ctx, nil, "1001", []model.SeenMessage{
		model.NewGroupSeenMessage("other", model.TGroupSeenMessage{
			GroupID:  "g-99",
			MsgID:    "gm2",
			SeenUIDs: []string{"1001", "2", "3"},
		}),
	})

	mux := http.NewServeMux()
	s.routes(mux)
	scoped := httpapi.AccountScope(mux, s.activeAccount, publicRequest)

	// Query 1:1 messages via HTTP handler
	req := httptest.NewRequest(http.MethodGet, "/v1/zalo/messages/u-2", nil)
	req.Header.Set(httpapi.AccountIDHeader, "1001")
	rec := httptest.NewRecorder()
	scoped.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
	}

	var resp struct {
		Messages []message `json:"messages"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if len(resp.Messages) != 3 {
		t.Fatalf("expected 3 messages, got %d", len(resp.Messages))
	}
	// Newest-first: m3 (index 0), m2 (index 1), m1 (index 2). Receipt should attach only to m2.
	if len(resp.Messages[0].ReadReceipts) != 0 {
		t.Fatalf("expected no readReceipts on m3, got %+v", resp.Messages[0].ReadReceipts)
	}
	if len(resp.Messages[1].ReadReceipts) != 1 {
		t.Fatalf("expected 1 readReceipt on m2, got %+v", resp.Messages[1].ReadReceipts)
	}
	r := resp.Messages[1].ReadReceipts[0]
	if r.UserID != "2" || r.Name != "An" || r.AvatarURL != "https://cdn.example/an.jpg" || r.ReadTimestampMs != 2000 {
		t.Fatalf("unexpected 1:1 readReceipt: %+v", r)
	}
	if len(resp.Messages[2].ReadReceipts) != 0 {
		t.Fatalf("expected no readReceipts on m1, got %+v", resp.Messages[2].ReadReceipts)
	}

	// Query group messages via HTTP handler
	greq := httptest.NewRequest(http.MethodGet, "/v1/zalo/messages/g-99", nil)
	greq.Header.Set(httpapi.AccountIDHeader, "1001")
	grec := httptest.NewRecorder()
	scoped.ServeHTTP(grec, greq)
	if grec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d", grec.Code)
	}
	var gresp struct {
		Messages []message `json:"messages"`
	}
	if err := json.Unmarshal(grec.Body.Bytes(), &gresp); err != nil {
		t.Fatal(err)
	}
	if len(gresp.Messages) != 2 {
		t.Fatalf("expected 2 group messages, got %d", len(gresp.Messages))
	}
	if len(gresp.Messages[0].ReadReceipts) != 2 {
		t.Fatalf("expected 2 non-self group readReceipts on gm2, got %+v", gresp.Messages[0].ReadReceipts)
	}
	if len(gresp.Messages[1].ReadReceipts) != 0 {
		t.Fatalf("expected 0 readReceipts on gm1, got %+v", gresp.Messages[1].ReadReceipts)
	}

	// Account isolation: 1002 must not see 1001's read receipts
	s.account = "1002"
	req2 := httptest.NewRequest(http.MethodGet, "/v1/zalo/messages/u-2", nil)
	req2.Header.Set(httpapi.AccountIDHeader, "1002")
	rec2 := httptest.NewRecorder()
	scoped.ServeHTTP(rec2, req2)
	var resp2 struct {
		Messages []message `json:"messages"`
	}
	if err := json.Unmarshal(rec2.Body.Bytes(), &resp2); err != nil {
		t.Fatal(err)
	}
	if len(resp2.Messages) != 1 || len(resp2.Messages[0].ReadReceipts) != 0 {
		t.Fatalf("expected account isolation for 1002, got %+v", resp2.Messages)
	}
}

func TestDeliveredWithSeenAndImplicitReadReceipts(t *testing.T) {
	s := openTestZaloState(t)
	s.account = "1001"
	ctx := context.Background()

	_, err := s.db.Exec(`
		INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES
			('1001','u-2','m1','1001','Me','First',1000,1,0),
			('1001','u-2','m2','1001','Me','Second',2000,1,0);
	`)
	if err != nil {
		t.Fatal(err)
	}

	// Empty DeliveredUIDs must not panic.
	s.handleDeliveredEvents(ctx, nil, "1001", []model.DeliveredMessage{
		model.UserDeliveredMessage{Data: model.TDeliveredMessage{MsgID: "m1", Seen: 1}},
	})

	// Delivered event with Seen=1 advances watermark to m1 (1000).
	s.handleDeliveredEvents(ctx, nil, "1001", []model.DeliveredMessage{
		model.NewUserDeliveredMessage(model.TDeliveredMessage{
			MsgID:         "m1",
			Seen:          1,
			DeliveredUIDs: []string{"2"},
		}),
	})

	var readAt int64
	if err := s.db.QueryRow("SELECT read_at FROM zalo_read_receipts WHERE account='1001' AND thread='u-2' AND contact_id='2'").Scan(&readAt); err != nil || readAt != 1000 {
		t.Fatalf("expected read_at=1000, got %d (err=%v)", readAt, err)
	}

	// Implicit read receipt when user 2 reacts to m2 (ts=2000).
	if err := s.saveReaction(ctx, "1001", "u-2", "m2", "2", model.ReactionHeart); err != nil {
		t.Fatal(err)
	}
	if err := s.db.QueryRow("SELECT read_at FROM zalo_read_receipts WHERE account='1001' AND thread='u-2' AND contact_id='2'").Scan(&readAt); err != nil || readAt != 2000 {
		t.Fatalf("expected read_at=2000 after reaction, got %d (err=%v)", readAt, err)
	}

	// Implicit read receipt when user 2 sends a realtime incoming message at ts=1700000003000.
	body := "Reply"
	_, err = s.saveMessage("1001", model.NewUserMessage("1001", model.TMessage{
		MsgID:   "m3",
		UIDFrom: "2",
		IDTo:    "1001",
		TS:      "1700000003000",
		Content: model.Content{String: &body},
	}), false, false)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.db.QueryRow("SELECT read_at FROM zalo_read_receipts WHERE account='1001' AND thread='u-2' AND contact_id='2'").Scan(&readAt); err != nil || readAt != 1700000003000 {
		t.Fatalf("expected read_at=1700000003000 after incoming message, got %d (err=%v)", readAt, err)
	}
}
