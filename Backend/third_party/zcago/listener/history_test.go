package listener

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"testing"
	"time"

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

func TestDecodeOldMessagesPreservesGroupMentions(t *testing.T) {
	raw := `{"groupMsgs":[{"msgId":"1","uidFrom":"7","idTo":"42","ts":"1700000000000","content":"@Bob","mentions":[{"uid":"88","pos":0,"len":4,"type":0}]}]}`
	var data events.OldMessagesEventData
	if err := json.Unmarshal([]byte(raw), &data); err != nil {
		t.Fatal(err)
	}
	got := decodeOldMessages(data, "42", model.ThreadTypeGroup)
	if len(got.Messages) != 1 {
		t.Fatalf("expected 1 message, got %d", len(got.Messages))
	}
	gm, ok := got.Messages[0].(model.GroupMessage)
	if !ok || len(gm.Data.Mentions) != 1 || gm.Data.Mentions[0].UID != "88" {
		t.Fatalf("expected group mentions preserved, got %#v", got.Messages[0])
	}
}

func TestStartPingLoopStopIdempotent(t *testing.T) {
	stop := startPingLoop(context.Background(), time.Hour, func() {})
	stop()
	stop()
}

func TestDecompressGzipLimit(t *testing.T) {
	var buf bytes.Buffer
	gw := gzip.NewWriter(&buf)
	if _, err := gw.Write(bytes.Repeat([]byte("a"), 128)); err != nil {
		t.Fatal(err)
	}
	if err := gw.Close(); err != nil {
		t.Fatal(err)
	}
	out, err := decompressGzip(buf.Bytes())
	if err != nil || len(out) != 128 {
		t.Fatalf("unexpected decompress result: len=%d err=%v", len(out), err)
	}
}
