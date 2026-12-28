package zalo

import (
	"context"
	"errors"
	"testing"
	"testing/synctest"
	"time"

	"github.com/amrakk/zcago/model"
)

func TestHistoryStoppedSessionIsRetryable(t *testing.T) {
	s := testState(t)
	h := newHistorySync(t.Context(), nil)
	s.history = h
	h.stop()
	status, err := s.fetchHistory(t.Context(), "42", "g-99", model.ThreadTypeGroup, 0, "")
	if status != "unavailable" || !errors.Is(err, context.Canceled) {
		t.Fatalf("stopped session: state=%q err=%v", status, err)
	}
}

func TestHistoryCanceledWaiterLeavesSharedPageAlive(t *testing.T) {
	h := newHistorySync(t.Context(), nil)
	defer h.stop()
	req, ok := h.request(t.Context(), model.ThreadTypeUser)
	if !ok {
		t.Fatal("no request")
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if more, err := h.waitNext(ctx, model.ThreadTypeUser); more || !errors.Is(err, context.Canceled) {
		t.Fatalf("canceled caller: more=%v err=%v", more, err)
	}
	if next, ok := h.request(t.Context(), model.ThreadTypeUser); !ok || next != req {
		t.Fatal("caller canceled shared request")
	}
	more := false
	h.received(model.ThreadTypeUser, "", &more)
	if more, err := h.waitNext(t.Context(), model.ThreadTypeUser); more || err != nil {
		t.Fatalf("explicit end: more=%v err=%v", more, err)
	}
}

func TestHistoryDeadlineCoversBlockedWrite(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		// No receiver. The SDK write only unblocks when its context is canceled.
		ln := &historyListener{calls: make(chan *string)}
		h := newHistorySync(t.Context(), ln)
		defer h.stop()
		req, ok := h.request(t.Context(), model.ThreadTypeUser)
		if !ok {
			t.Fatal("no request")
		}
		synctest.Wait()
		time.Sleep(5 * time.Second)
		h.ready()
		synctest.Wait()
		select {
		case <-req.done:
			if !errors.Is(req.err, context.DeadlineExceeded) {
				t.Fatalf("write deadline: %v", req.err)
			}
		case <-time.After(16 * time.Second):
			t.Fatal("blocked SDK write outlived the shared 20s history deadline")
		}
	})
}
