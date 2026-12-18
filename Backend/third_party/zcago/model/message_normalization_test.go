package model

import (
	"encoding/json"
	"testing"
)

func TestMessageNumericIdentifiersAndQuote(t *testing.T) {
	var m TMessage
	err := json.Unmarshal([]byte(`{"msgId":1234567890123456789,"uidFrom":123,"idTo":"42","ts":1700000000000,"status":"1","msgType":7,"content":"hello","quote":{"ownerId":"123","globalMsgId":"1234567890123456789"}}`), &m)
	if err != nil {
		t.Fatal(err)
	}
	if m.MsgID != "1234567890123456789" || m.UIDFrom != "123" || m.MsgType != "7" || m.Quote == nil || m.Quote.OwnerID != "123" || m.Quote.GlobalMsgID != 1234567890123456789 {
		t.Fatalf("unexpected message: %+v", m)
	}
}

func TestPhotoContentPreservesExtraFields(t *testing.T) {
	var c Content
	if err := json.Unmarshal([]byte(`{"title":"photo","hdUrl":"https://a.zadn.vn/full","thumb":"https://a.zadn.vn/thumb"}`), &c); err != nil {
		t.Fatal(err)
	}
	raw, err := json.Marshal(c)
	if err != nil {
		t.Fatal(err)
	}
	var fields map[string]any
	if err := json.Unmarshal(raw, &fields); err != nil || fields["hdUrl"] != "https://a.zadn.vn/full" || fields["thumb"] != "https://a.zadn.vn/thumb" {
		t.Fatalf("lost fields: %s %v", raw, err)
	}
}
