package zalo

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"testing"
)

func TestSyncV2PartitionsUseGlobalIDsAndSkipUnknown(t *testing.T) {
	friends := map[string]string{"111": "g-a"}
	groups := map[string]string{"222": "g-b"}
	threads := []syncV2ThreadRef{
		{ID: "111", IsGroup: false},
		{ID: "222", IsGroup: true},
		{ID: "333", IsGroup: false},
		{ID: "cloud", IsGroup: false},
		{ID: "111", IsGroup: false},
	}
	plan := planSyncV2Partitions(threads, friends, groups, "cloud")
	if len(plan.Partitions) != 2 {
		t.Fatalf("expected 2 partitions, got %d", len(plan.Partitions))
	}
	if plan.Partitions[0].Partition != "oneone/g-a" || plan.Partitions[1].Partition != "group/g-b" {
		t.Fatalf("unexpected partitions: %+v", plan.Partitions)
	}
	if plan.Skipped != 1 {
		t.Fatalf("expected skipped=1, got %d", plan.Skipped)
	}
	if plan.Senders["g-a"] != "111" {
		t.Fatalf("expected sender map g-a -> 111, got %v", plan.Senders)
	}
}

func TestSyncV2RequestPayloadNeverEmptyPartition(t *testing.T) {
	chunk := []syncV2PlannedPartition{{Partition: "oneone/g-a", ThreadID: "111", IsGroup: false, GlobalID: "g-a"}}
	body := buildSyncV2RequestPayload("sid", "ik", "ek", "tk", "Mac", chunk, 3)
	if len(body.Req.Queries) != 1 || body.Req.Queries[0].Partition != "oneone/g-a" {
		t.Fatalf("unexpected queries: %+v", body.Req.Queries)
	}
	if body.Req.Queries[0].Limit != syncV2NoLimit || body.Req.BatchSize != syncV2BatchSize || body.UssIdx != 3 {
		t.Fatalf("unexpected payload metadata: %+v", body)
	}
}

func TestSyncV2SplitPlainRecords(t *testing.T) {
	var buf []byte
	buf = append(buf, 1)
	buf = binary.LittleEndian.AppendUint32(buf, 2)
	buf = append(buf, 'm', 'e')
	buf = append(buf, 2)
	buf = binary.LittleEndian.AppendUint32(buf, 3)
	buf = append(buf, 'a', 'b', 'c')
	// Truncated trailing record must be ignored.
	buf = append(buf, 2)
	buf = binary.LittleEndian.AppendUint32(buf, 9)

	records := splitSyncV2PlainRecords(buf)
	if len(records) != 2 || records[0].Kind != 1 || string(records[0].Body) != "me" || records[1].Kind != 2 || string(records[1].Body) != "abc" {
		t.Fatalf("unexpected records: %+v", records)
	}
}

func TestSyncV2DirectionAndGroupSenders(t *testing.T) {
	reg := newSyncV2Registry()
	rows := reg.toStoredRows("111", false, "g-partner", []syncV2ProtoMsg{
		{SenderID: "g-partner", GlobalID: "5", Timestamp: 10, Content: "chào", MsgType: 1},
		{SenderID: "g-me", GlobalID: "6", Timestamp: 11, Content: "hi", MsgType: 1},
	}, nil, "999", "Tôi")
	if len(rows) != 2 {
		t.Fatalf("expected 2 rows, got %d", len(rows))
	}
	if rows[0].Outgoing || rows[0].SenderID != "111" {
		t.Fatalf("expected incoming row from 111, got %+v", rows[0])
	}
	if !rows[1].Outgoing || rows[1].SenderID != "999" || rows[1].ThreadKey != "u-111" {
		t.Fatalf("expected outgoing row to u-111, got %+v", rows[1])
	}

	gRows := reg.toStoredRows("222", true, "g-group", []syncV2ProtoMsg{
		{SenderID: "g-friend", GlobalID: "7", Timestamp: 12, Content: "x", MsgType: 1},
	}, map[string]string{"g-friend": "444"}, "999", "Tôi")
	if gRows[0].SenderID != "444" || gRows[0].Outgoing || gRows[0].ThreadKey != "g-222" {
		t.Fatalf("unexpected group row: %+v", gRows[0])
	}
}

func TestSyncV2ProtoChunkDecodeAndStore(t *testing.T) {
	encodeBytes := func(field uint64, val []byte) []byte {
		var out []byte
		out = binary.AppendUvarint(out, (field<<3)|2)
		out = binary.AppendUvarint(out, uint64(len(val)))
		return append(out, val...)
	}
	encodeVarint := func(field uint64, val uint64) []byte {
		var out []byte
		out = binary.AppendUvarint(out, field<<3)
		return binary.AppendUvarint(out, val)
	}
	var msg []byte
	msg = append(msg, encodeBytes(1, []byte("g-partner"))...)
	msg = append(msg, encodeVarint(4, 1)...)
	msg = append(msg, encodeVarint(5, 1700000000000)...)
	msg = append(msg, encodeBytes(6, []byte("m-sync-1"))...)
	msg = append(msg, encodeBytes(7, []byte("synced text"))...)

	var part []byte
	part = append(part, encodeBytes(1, []byte("oneone/g-partner"))...)
	part = append(part, encodeBytes(2, msg)...)

	chunk := encodeBytes(2, part)
	parts, ok := parseSyncV2Chunk(chunk)
	if !ok || len(parts) != 1 || parts[0].ID != "oneone/g-partner" || len(parts[0].Messages) != 1 {
		t.Fatalf("unexpected parsed chunk: ok=%v parts=%+v", ok, parts)
	}
	if parts[0].Messages[0].Content != "synced text" {
		t.Fatalf("unexpected message content: %+v", parts[0].Messages[0])
	}

	s := openTestZaloState(t)
	reg := newSyncV2Registry()
	rows := reg.toStoredRows("111", false, "g-partner", parts[0].Messages, nil, "999", "Tôi")
	n, err := s.storeSyncV2Rows(context.Background(), "999", rows)
	if err != nil || n != 1 {
		t.Fatalf("expected 1 imported row, got n=%d err=%v", n, err)
	}
}

func TestSyncV2FriendGlobalIDsAndHelpers(t *testing.T) {
	raw := json.RawMessage(`{"data":[
		{"userId":"111","globalId":"G1","displayName":"A"},
		{"userId":"222","displayName":"no global id"},
		{"userId":333,"globalId":999}
	]}`)
	ids := parseFriendGlobalIDsFromRaw(raw)
	if len(ids) != 2 || ids["111"] != "G1" || ids["333"] != "999" {
		t.Fatalf("unexpected globalIds: %+v", ids)
	}
	if got := safeURLHost("https://f.example.com/a/b?token=secret"); got != "f.example.com" {
		t.Fatalf("expected f.example.com, got %q", got)
	}
	if got := shortSyncID("0123456789abcdef"); got != "01234567" {
		t.Fatalf("expected 01234567, got %q", got)
	}
	if kind, text := mobileMessageLabel(3, `{"href":1}`); kind != "chat.photo" || text != "[Hình ảnh]" {
		t.Fatalf("unexpected photo label: %q %q", kind, text)
	}
	if kind, text := mobileMessageLabel(10, ""); kind != "chat.sticker" || text != "[Nhãn dán]" {
		t.Fatalf("unexpected sticker label: %q %q", kind, text)
	}
}
