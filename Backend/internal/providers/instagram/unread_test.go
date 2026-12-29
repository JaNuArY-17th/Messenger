package instagram

import (
	"encoding/json"
	"testing"
	"time"

	"go.mau.fi/mautrix-meta/pkg/instameow/slidetypes"
	"go.mau.fi/util/jsontime"
)

func milli(n int64) jsontime.UnixMilliString {
	return jsontime.UnixMilliString{Time: time.UnixMilli(n)}
}

func TestSnapshotUnreadUsesViewerWatermark(t *testing.T) {
	thread := &slidetypes.ThreadInfo{
		SlideMessages: &slidetypes.SlideMessages{Edges: []slidetypes.Node[*slidetypes.Message]{
			{Node: &slidetypes.Message{SenderFBID: 7, TimestampMS: milli(200)}},
		}},
		SlideReadReceipts: []slidetypes.ReadReceipt{
			{ParticipantFBID: 9, WatermarkTimestampMS: milli(999)},
			{ParticipantFBID: 42, WatermarkTimestampMS: milli(100)},
		},
	}
	if !snapshotUnread(thread, "42") {
		t.Fatal("incoming after viewer watermark must be unread")
	}
	thread.SlideReadReceipts = nil
	if !snapshotUnread(thread, "42") {
		t.Fatal("missing viewer watermark must retain incoming unread")
	}
	thread.SlideReadReceipts = []slidetypes.ReadReceipt{{ParticipantFBID: 9, WatermarkTimestampMS: milli(999)}, {ParticipantFBID: 42, WatermarkTimestampMS: milli(200)}}
	if snapshotUnread(thread, "42") {
		t.Fatal("equal watermark must be read")
	}
	thread.SlideMessages.Edges[0].Node.SenderFBID = 42
	thread.SlideReadReceipts[1].WatermarkTimestampMS = milli(100)
	if snapshotUnread(thread, "42") {
		t.Fatal("own message must not create unread")
	}
	thread.MarkedAsUnread = true
	if !snapshotUnread(thread, "42") {
		t.Fatal("manual unread must be retained")
	}
}

func TestUnreadReconciliationAndConcurrentRead(t *testing.T) {
	s := &runtimeState{}
	s.incomingLocked("long", "m1", 100)
	s.incomingLocked("long", "m1", 100)
	u := s.unread["long"]
	if !u.merge(false, 90) || !u.merge(false, 100) {
		t.Fatal("stale snapshot lost incoming")
	}
	// A read through m1 must not consume a message arriving while the request runs.
	s.incomingLocked("long", "m2", 200)
	u = s.unread["long"]
	u.readThrough = 100
	if !u.merge(false, 100) || !u.merge(false, 200) {
		t.Fatal("concurrent incoming was lost")
	}
	u.readThrough = 200
	if u.merge(true, 200) || u.merge(true, 100) {
		t.Fatal("stale unread restored after read")
	}
	s.unread["long"] = u
	s.incomingLocked("long", "m2", 200)
	s.incomingLocked("long", "older", 80)
	if s.unread["long"].incomingID != "m2" {
		t.Fatal("duplicate or old message replaced latest")
	}
	s.incomingLocked("long", "m3", 300)
	if !s.unread["long"].merge(false, 200) {
		t.Fatal("new message after read must be unread")
	}
}

func TestUnreadEventsIgnoreOwnAndNonMessagePatches(t *testing.T) {
	s := &runtimeState{}
	msg := &slidetypes.Message{MessageID: "m", SenderFBID: 42, TimestampMS: milli(100)}
	d := &slidetypes.Delta{ThreadIGID: "long", Data: &slidetypes.NewMessageEvent{Message: msg}}
	s.unreadEventLocked(d, 42, 5)
	if len(s.unread) != 0 {
		t.Fatal("own message marked unread")
	}
	msg.SenderFBID = 7
	s.unreadEventLocked(d, 42, 5)
	if !s.unread["long"].merge(false, 100) {
		t.Fatal("incoming delta missing")
	}
	patch := &slidetypes.Delta{Data: &slidetypes.NativePatchEvent{Ops: []slidetypes.PatchOp{
		{Op: "add", Path: "/direct_v2/threads/native/items/i", Value: json.RawMessage(`{"item_id":"i","message_id":"m","user_id":7,"timestamp":300000,"item_type":"text"}`)},
		{Op: "add", Path: "/direct_v2/threads/other/items/i/reactions", Value: json.RawMessage(`{"user_id":7}`)},
	}}}
	s.unreadEventLocked(patch, 42, 5)
	if !s.unread["native"].merge(false, 0) {
		t.Fatal("native item missing")
	}
	if _, ok := s.unread["other"]; ok {
		t.Fatal("reaction marked unread")
	}
	s.unreadEventLocked(&slidetypes.Delta{ThreadIGID: "long", Data: &slidetypes.MarkReadEvent{ReadTimestampMS: milli(100)}}, 42, 5)
	if s.unread["long"].merge(true, 100) {
		t.Fatal("remote read not applied")
	}
}

func TestUnreadIgnoresReactionActionLogs(t *testing.T) {
	reactionLog := &slidetypes.Message{
		MessageID:   "log-1",
		SenderFBID:  7,
		TimestampMS: milli(300),
		Content: slidetypes.MessageContentWrapper{
			Content: &slidetypes.MessageContentAdminText{IsReactionActionLog: true},
		},
	}
	thread := &slidetypes.ThreadInfo{
		SlideMessages: &slidetypes.SlideMessages{Edges: []slidetypes.Node[*slidetypes.Message]{
			{Node: reactionLog},
		}},
		SlideReadReceipts: []slidetypes.ReadReceipt{
			{ParticipantFBID: 42, WatermarkTimestampMS: milli(100)},
		},
	}
	if snapshotUnread(thread, "42") {
		t.Fatal("reaction action log must not mark thread unread")
	}
	s := &runtimeState{}
	s.unreadEventLocked(&slidetypes.Delta{ThreadIGID: "long", Data: &slidetypes.NewMessageEvent{Message: reactionLog}}, 42, 5)
	if len(s.unread) != 0 {
		t.Fatal("reaction action log event must not mark thread unread")
	}
}
