package zalo

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"github.com/amrakk/zcago/api"
	"github.com/amrakk/zcago/listener"
	"github.com/amrakk/zcago/model"
)

func TestPreloadEnvelopeAndMixedMessages(t *testing.T) {
	key := []byte("0123456789abcdef")
	vector, err := sealParams(key, []byte("hello"))
	if err != nil || vector != "Z0x+8454yr2c7JwSWCOmOQ==" {
		t.Fatalf("AES vector %s %v", vector, err)
	}
	if _, err = openPayload(key, "AA=="); err == nil {
		t.Fatal("accepted truncated ciphertext")
	}
	inner := []byte(`{"error_code":0,"data":{"msgs":[{"msgId":1234567890123456789,"uidFrom":"7","idTo":"42","ts":1700000000000,"content":"hello"}],"groupMsgs":[{"msgId":"2","uidFrom":"7","idTo":"99","ts":"1700000000001","content":"group"}]}}`)
	encoded, err := sealParams(key, inner)
	if err != nil {
		t.Fatal(err)
	}
	body, _ := json.Marshal(responseEnvelope{Data: mustJSON(t, encoded)})
	messages, err := decodePreload(body, key)
	if err != nil || len(messages) != 2 || messages[0].Message.MsgID != "1234567890123456789" || messages[0].Group || !messages[1].Group {
		t.Fatalf("messages %+v, err %v", messages, err)
	}
	if _, err = decodePreload(body, []byte("wrong-key")); err == nil {
		t.Fatal("accepted invalid key")
	}
}

func mustJSON(t *testing.T, v any) json.RawMessage {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func TestGroupAvatarMembersStableAndLimited(t *testing.T) {
	group := model.GroupInfo{MemberIDs: []string{"4", "2", "1", "3"}, CurrentMembers: []model.UserSummary{
		{ID: "2", DName: "Second", Avatar25: "https://a.zadn.vn/2"},
		{ID: "1", ZaloName: "First", Avatar: "https://a.zadn.vn/1"},
	}}
	for i := 0; i < 10; i++ {
		members := groupAvatarMembers(api.GroupInfo{GroupInfo: group})
		if len(members) != 4 || members[0].ID != "1" || members[0].Name != "First" || members[1].AvatarURL == "" || members[2].Name != "3" || members[3].Name != "4" {
			t.Fatalf("members %+v", members)
		}
	}
}

type historyListener struct {
	listener.Listener
	calls chan *string
}

func (l *historyListener) RequestOldMessages(ctx context.Context, typ model.ThreadType, cursor *string) error {
	select {
	case l.calls <- cursor:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func TestHistoryRequestsShareCursorAndStop(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	ln := &historyListener{calls: make(chan *string, 4)}
	h := newHistorySync(ctx, ln)
	h.ready()
	a, ok := h.request(ctx, model.ThreadTypeUser)
	b, _ := h.request(ctx, model.ThreadTypeUser)
	if !ok || a != b {
		t.Fatal("requests not shared")
	}
	if cursor := <-ln.calls; cursor != nil {
		t.Fatal("initial cursor")
	}
	h.received(model.ThreadTypeUser, "100", nil)
	<-a.done
	next, _ := h.request(ctx, model.ThreadTypeUser)
	if cursor := <-ln.calls; cursor == nil || *cursor != "100" {
		t.Fatal("wrong cursor")
	}
	h.received(model.ThreadTypeUser, "100", nil)
	<-next.done
	if next.err == nil {
		t.Fatal("repeated cursor must remain retryable")
	}
	last, ok := h.request(ctx, model.ThreadTypeUser)
	if !ok {
		t.Fatal("retry rejected")
	}
	<-ln.calls
	more := false
	h.received(model.ThreadTypeUser, "", &more)
	<-last.done
	if _, ok := h.request(ctx, model.ThreadTypeUser); ok {
		t.Fatal("explicit end should stop")
	}
}

func TestInboxHidesMetadataOnlyGroups(t *testing.T) {
	s := testState(t)
	_, err := s.db.Exec("INSERT INTO zalo_threads(account,id,title,is_group) VALUES('42','g-1','Group',1)")
	if err != nil {
		t.Fatal(err)
	}
	var count int
	if err = s.db.QueryRow("SELECT count(*) FROM zalo_threads WHERE account='42' AND updated>0").Scan(&count); err != nil || count != 0 {
		t.Fatal(count, err)
	}
}

func TestHistoryLoadsUntilRequestedThreadArrives(t *testing.T) {
	s := testState(t)
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	ln := &historyListener{calls: make(chan *string, 4)}
	h := newHistorySync(ctx, ln)
	h.ready()
	s.history = h
	result := make(chan string, 1)
	go func() {
		state, err := s.fetchHistory(ctx, "42", "g-99", model.ThreadTypeGroup, 0, "")
		if err != nil {
			result <- err.Error()
			return
		}
		result <- state
	}()
	select {
	case <-ln.calls:
	case <-ctx.Done():
		t.Fatal("request not sent")
	}
	body := "group message"
	d := model.TMessage{MsgID: "1", UIDFrom: "7", IDTo: "99", TS: "1700000000000", Content: model.Content{String: &body}}
	s.saveMessage("42", model.NewGroupMessage("42", model.TGroupMessage{TMessage: d}), true, true)
	h.received(model.ThreadTypeGroup, "1", nil)
	select {
	case state := <-result:
		if state != "loaded" {
			t.Fatal(state)
		}
	case <-ctx.Done():
		t.Fatal("history did not finish")
	}
}

func TestTriggerSyncWakesPreloadCloudAndHistory(t *testing.T) {
	s := testState(t)
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	s.preloadWake = make(chan struct{}, 1)
	s.cloudWake = make(chan struct{}, 1)
	ln := &historyListener{calls: make(chan *string, 4)}
	h := newHistorySync(ctx, ln)
	h.ready()
	s.history = h

	s.triggerSync()

	select {
	case <-s.preloadWake:
	case <-ctx.Done():
		t.Fatal("preload wake not signaled")
	}
	select {
	case <-s.cloudWake:
	case <-ctx.Done():
		t.Fatal("cloud wake not signaled")
	}
	select {
	case <-ln.calls:
	case <-ctx.Done():
		t.Fatal("history sync not triggered")
	}
}
