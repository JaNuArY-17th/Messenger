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

func TestQuoteTolerantVariants(t *testing.T) {
	cases := []struct {
		name      string
		payload   string
		wantQuote bool
		wantOwner string
		wantGID   int64
		wantCID   int64
		wantMsg   string
		wantAtt   string
		wantFromD string
	}{
		{
			name:      "attach and msg as JSON objects with empty and negative ints",
			payload:   `{"msgId":"101","uidFrom":"2","idTo":"3","ts":"1700000000000","content":"reply","propertyExt":"","paramsExt":"","quote":{"ownerId":999,"cliMsgId":"","globalMsgId":"555","cliMsgType":"32","ts":"","ttl":-1,"msg":{"title":"hello"},"attach":{"href":"https://photo-stal.zdn.vn/a.jpg","thumb":"https://photo-stal.zdn.vn/t.jpg"},"fromD":12345}}`,
			wantQuote: true,
			wantOwner: "999",
			wantGID:   555,
			wantCID:   0,
			wantMsg:   `{"title":"hello"}`,
			wantAtt:   `{"href":"https://photo-stal.zdn.vn/a.jpg","thumb":"https://photo-stal.zdn.vn/t.jpg"}`,
			wantFromD: "12345",
		},
		{
			name:      "quote encoded as JSON string",
			payload:   `{"msgId":"102","uidFrom":"2","idTo":"3","ts":"1700000000000","content":"reply","quote":"{\"ownerId\":42,\"cliMsgId\":\"777\",\"msg\":\"quoted text\",\"fromD\":\"Alice\"}"}`,
			wantQuote: true,
			wantOwner: "42",
			wantGID:   0,
			wantCID:   777,
			wantMsg:   "quoted text",
			wantFromD: "Alice",
		},
		{
			name:      "empty quote object normalized to nil",
			payload:   `{"msgId":"103","uidFrom":"2","idTo":"3","ts":"1700000000000","content":"plain","quote":{}}`,
			wantQuote: false,
		},
		{
			name:      "empty quote string normalized to nil",
			payload:   `{"msgId":"104","uidFrom":"2","idTo":"3","ts":"1700000000000","content":"plain","quote":""}`,
			wantQuote: false,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var m TMessage
			if err := json.Unmarshal([]byte(tc.payload), &m); err != nil {
				t.Fatalf("unmarshal failed: %v", err)
			}
			if m.MsgID == "" {
				t.Fatalf("missing msgId")
			}
			if !tc.wantQuote {
				if m.Quote != nil {
					t.Fatalf("expected nil quote, got %+v", m.Quote)
				}
				return
			}
			if m.Quote == nil {
				t.Fatalf("expected quote, got nil")
			}
			if m.Quote.OwnerID != tc.wantOwner || m.Quote.GlobalMsgID != tc.wantGID || m.Quote.CliMsgID != tc.wantCID || m.Quote.Msg != tc.wantMsg || m.Quote.Attach != tc.wantAtt || m.Quote.FromD != tc.wantFromD {
				t.Fatalf("unexpected quote: %+v", m.Quote)
			}
		})
	}
}

func TestGroupMessageUnmarshalPreservesMentions(t *testing.T) {
	var gm TGroupMessage
	payload := `{"msgId":9001,"uidFrom":"10","idTo":"20","ts":"1700000000000","content":"@Alice hi","mentions":[{"uid":"123","pos":0,"len":6,"type":0}]}`
	if err := json.Unmarshal([]byte(payload), &gm); err != nil {
		t.Fatalf("unmarshal failed: %v", err)
	}
	if gm.MsgID != "9001" || len(gm.Mentions) != 1 || gm.Mentions[0].UID != "123" || gm.Mentions[0].Len != 6 {
		t.Fatalf("unexpected group message: %+v", gm)
	}
}

func TestContentObjectPreservesRawForLargeIntegers(t *testing.T) {
	var c Content
	payload := `{"globalMsgId":9007199254740993,"cliMsgId":9007199254740995}`
	if err := json.Unmarshal([]byte(payload), &c); err != nil {
		t.Fatalf("unmarshal failed: %v", err)
	}
	if string(c.Raw) != payload {
		t.Fatalf("expected raw %s, got %s", payload, string(c.Raw))
	}
}
