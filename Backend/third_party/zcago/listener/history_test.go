package listener

import (
	"encoding/json"
	"testing"

	"github.com/amrakk/zcago/listener/events"
	"github.com/amrakk/zcago/model"
)

func TestDecodeOldMessages(t *testing.T) {
	for _, tc := range []struct {
		raw     string
		typ     model.ThreadType
		count   int
		more    *bool
		invalid bool
	}{
		{raw: `{"msgs":[{"msgId":1234567890123456789,"uidFrom":"7","idTo":"42","ts":"1700000000000"}],"pageMsgs":[],"more":1}`, typ: model.ThreadTypeUser, count: 1, more: ptrBool(true)},
		{raw: `{"groupMsgs":[],"more":0}`, typ: model.ThreadTypeGroup, more: ptrBool(false)},
		{raw: `{"groupMsgs":[{"msgId":"1"},{"msgId":"2","content":true}],"hasMore":true}`, typ: model.ThreadTypeGroup, count: 1, more: ptrBool(true), invalid: true},
		{raw: `{"msgs":[]}`, typ: model.ThreadTypeUser},
	} {
		var data events.OldMessagesEventData
		if err := json.Unmarshal([]byte(tc.raw), &data); err != nil {
			t.Fatal(err)
		}
		got := decodeOldMessages(data, "42", tc.typ)
		if got.ThreadType != tc.typ || len(got.Messages) != tc.count || got.Invalid != tc.invalid || (got.More == nil) != (tc.more == nil) || (got.More != nil && *got.More != *tc.more) {
			t.Fatalf("unexpected batch: %+v", got)
		}
	}
}

func ptrBool(v bool) *bool { return &v }
