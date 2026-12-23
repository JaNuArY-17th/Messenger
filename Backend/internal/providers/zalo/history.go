package zalo

import (
	"context"
	"errors"
	"sync"
	"time"

	"github.com/amrakk/zcago/listener"
	"github.com/amrakk/zcago/model"
)

type historyRequest struct {
	done chan struct{}
	err  error
}
type historyPage struct {
	cursor    string
	exhausted bool
	pending   *historyRequest
}
type historySync struct {
	mu       sync.Mutex
	ln       listener.Listener
	ctx      context.Context
	cancel   context.CancelFunc
	pages    map[model.ThreadType]*historyPage
	keyReady chan struct{}
	keyOnce  sync.Once
}

func newHistorySync(ctx context.Context, ln listener.Listener) *historySync {
	ctx, cancel := context.WithCancel(ctx)
	return &historySync{ctx: ctx, cancel: cancel, ln: ln, keyReady: make(chan struct{}), pages: map[model.ThreadType]*historyPage{
		model.ThreadTypeUser: {}, model.ThreadTypeGroup: {},
	}}
}
func (h *historySync) stop()  { h.cancel() }
func (h *historySync) ready() { h.keyOnce.Do(func() { close(h.keyReady) }) }
func (h *historySync) isExhausted(typ model.ThreadType) bool {
	if h == nil {
		return false
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	p := h.pages[typ]
	return p != nil && p.exhausted
}

// Requests are shared across views because the SDK pages the whole account.
func (h *historySync) request(ctx context.Context, typ model.ThreadType) (*historyRequest, bool) {
	if ctx.Err() != nil {
		return nil, false
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	p := h.pages[typ]
	if p == nil || p.exhausted {
		return nil, false
	}
	if p.pending != nil {
		return p.pending, true
	}
	req := &historyRequest{done: make(chan struct{})}
	p.pending = req
	var cursor *string
	if p.cursor != "" {
		value := p.cursor
		cursor = &value
	}
	go func() {
		timer := time.NewTimer(20 * time.Second)
		defer timer.Stop()
		select {
		case <-h.keyReady:
		case <-h.ctx.Done():
			h.fail(typ, req, h.ctx.Err())
			return
		case <-timer.C:
			h.fail(typ, req, errors.New("history key timed out"))
			return
		}
		if err := h.ln.RequestOldMessages(h.ctx, typ, cursor); err != nil {
			h.fail(typ, req, errors.New("history request failed"))
			return
		}
		select {
		case <-req.done:
		case <-h.ctx.Done():
			h.fail(typ, req, h.ctx.Err())
		case <-timer.C:
			h.fail(typ, req, errors.New("history request timed out"))
		}
	}()
	return req, true
}

func (h *historySync) fail(typ model.ThreadType, req *historyRequest, err error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	p := h.pages[typ]
	if p != nil && p.pending == req {
		req.err = err
		p.pending = nil
		close(req.done)
	}
}

func (h *historySync) failedResponse(typ model.ThreadType) {
	h.mu.Lock()
	var req *historyRequest
	if p := h.pages[typ]; p != nil {
		req = p.pending
	}
	h.mu.Unlock()
	if req != nil {
		h.fail(typ, req, errors.New("history save failed"))
	}
}

func (h *historySync) received(typ model.ThreadType, oldest string, more *bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
	p := h.pages[typ]
	if p == nil || p.pending == nil {
		return
	}
	if more != nil && !*more {
		p.exhausted = true
	} else if oldest == "" || oldest == p.cursor {
		p.pending.err = errors.New("history cursor did not advance")
	} else {
		p.cursor = oldest
	}
	if p.pending != nil {
		close(p.pending.done)
		p.pending = nil
	}
}

func (h *historySync) waitNext(ctx context.Context, typ model.ThreadType) (bool, error) {
	req, ok := h.request(ctx, typ)
	if !ok {
		return false, nil
	}
	select {
	case <-ctx.Done():
		return false, ctx.Err()
	case <-req.done:
		return req.err == nil, req.err
	}
}

// Warm up to a few initial history pages while this socket generation is alive.
// The HTTP preload can still populate the inbox while history is unavailable.
func (h *historySync) warm(typ model.ThreadType, onError func(error)) {
	const maxWarmPages = 10
	delay := 5 * time.Second
	pages := 0
	for h.ctx.Err() == nil && pages < maxWarmPages {
		more, err := h.waitNext(h.ctx, typ)
		if err == nil {
			if onError != nil {
				onError(nil)
			}
			if !more {
				return
			}
			pages++
			delay = 5 * time.Second
			continue
		}
		if onError != nil {
			onError(err)
		}
		select {
		case <-h.ctx.Done():
			return
		case <-time.After(delay):
		}
		delay = min(delay*2, time.Minute)
	}
}

func (s *state) triggerSync() {
	s.wakePreload()
	s.wakeCloud()
	s.mu.RLock()
	h := s.history
	s.mu.RUnlock()
	if h != nil {
		for _, typ := range []model.ThreadType{model.ThreadTypeUser, model.ThreadTypeGroup} {
			threadType := typ
			go func() {
				if _, err := h.waitNext(h.ctx, threadType); err != nil {
					s.recordHistoryError(err)
				}
			}()
		}
	}
}

// Fetch account pages until this thread has an older message. The service can
// retain only a limited history, so an exhausted queue is distinct from failure.
func (s *state) fetchHistory(ctx context.Context, account, key string, typ model.ThreadType, before int64, beforeID string) (string, error) {
	s.mu.RLock()
	h := s.history
	s.mu.RUnlock()
	if h == nil {
		return "unavailable", errors.New("Zalo listener is not connected")
	}
	for i := 0; i < 20; i++ {
		var found int
		err := s.db.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM zalo_messages WHERE account=? AND thread=? AND (?=0 OR ts<? OR (ts=? AND id<?)))`, account, key, before, before, before, beforeID).Scan(&found)
		if err != nil {
			return "unavailable", err
		}
		if found > 0 {
			return "loaded", nil
		}
		req, more := h.request(ctx, typ)
		if !more {
			return "exhausted", nil
		}
		// Preload may supply this thread while the account history request is pending.
		ticker := time.NewTicker(250 * time.Millisecond)
		waiting := true
		for waiting {
			select {
			case <-ctx.Done():
				ticker.Stop()
				return "unavailable", ctx.Err()
			case <-req.done:
				waiting = false
			case <-ticker.C:
				err := s.db.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM zalo_messages WHERE account=? AND thread=? AND (?=0 OR ts<? OR (ts=? AND id<?)))`, account, key, before, before, before, beforeID).Scan(&found)
				if err != nil {
					ticker.Stop()
					return "unavailable", err
				}
				if found != 0 {
					ticker.Stop()
					return "loaded", nil
				}
			}
		}
		ticker.Stop()
		if req.err != nil {
			// Check once more in case preload completed as the request timed out.
			err := s.db.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM zalo_messages WHERE account=? AND thread=? AND (?=0 OR ts<? OR (ts=? AND id<?)))`, account, key, before, before, before, beforeID).Scan(&found)
			if err == nil && found != 0 {
				return "loaded", nil
			}
			return "unavailable", req.err
		}
	}
	return "more", nil
}
