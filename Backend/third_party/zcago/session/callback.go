package session

import (
	"context"
	"sync"
	"time"

	"github.com/amrakk/zcago/config"
	"github.com/amrakk/zcago/model"
)

type UploadCallback = func(data model.UploadAttachment)

type CallbacksMap struct {
	mu      sync.Mutex
	watches map[*UploadWatch]struct{}
	items   map[string]UploadCallback
	timers  map[string]*time.Timer
}

func NewCallbacksMap() *CallbacksMap {
	return &CallbacksMap{
		items:  make(map[string]UploadCallback),
		timers: make(map[string]*time.Timer),
	}
}

func (c *CallbacksMap) Set(key string, value UploadCallback, ttl time.Duration) *CallbacksMap {
	if ttl <= 0 {
		ttl = config.DefaultUploadCallbackTTL
	}

	c.mu.Lock()
	defer c.mu.Unlock()

	if t, ok := c.timers[key]; ok {
		t.Stop()
	}
	c.items[key] = value

	c.timers[key] = time.AfterFunc(ttl, func() {
		c.mu.Lock()
		defer c.mu.Unlock()
		delete(c.items, key)
		delete(c.timers, key)
	})

	return c
}

func (c *CallbacksMap) Get(key string) (UploadCallback, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	cb, ok := c.items[key]
	return cb, ok
}

func (c *CallbacksMap) Delete(key string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	delete(c.items, key)
	if t, ok := c.timers[key]; ok {
		t.Stop()
		delete(c.timers, key)
	}
}

func (c *CallbacksMap) Len() int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return len(c.items)
}

func (c *CallbacksMap) Close() {
	c.mu.Lock()
	defer c.mu.Unlock()
	for k, t := range c.timers {
		t.Stop()
		delete(c.timers, k)
	}
	clear(c.items)
	for w := range c.watches {
		close(w.changed)
		delete(c.watches, w)
	}
}

// WatchUploads subscribes before the first HTTP chunk. A file event can arrive
// before the server returns its ID. Only active uploads retain early events.
func (c *CallbacksMap) WatchUploads() *UploadWatch {
	w := &UploadWatch{owner: c, changed: make(chan struct{}, 1), events: make(map[string]model.UploadAttachment)}
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.watches == nil {
		c.watches = make(map[*UploadWatch]struct{})
	}
	c.watches[w] = struct{}{}
	return w
}

type UploadWatch struct {
	owner   *CallbacksMap
	changed chan struct{}
	events  map[string]model.UploadAttachment
	order   []string
	id      string
}

func (w *UploadWatch) Close() {
	c := w.owner
	c.mu.Lock()
	defer c.mu.Unlock()
	if _, ok := c.watches[w]; ok {
		delete(c.watches, w)
		close(w.changed)
	}
}

// Bind narrows the watch as soon as the final HTTP response identifies the file.
func (w *UploadWatch) Bind(id string) {
	c := w.owner
	c.mu.Lock()
	defer c.mu.Unlock()
	w.id = id
	for key := range w.events {
		if key != id {
			delete(w.events, key)
		}
	}
	w.order = nil
}

func (w *UploadWatch) Wait(ctx context.Context, id string) (model.UploadAttachment, error) {
	defer w.Close()
	w.Bind(id)
	c := w.owner
	for {
		if err := ctx.Err(); err != nil {
			return model.UploadAttachment{}, err
		}
		c.mu.Lock()
		event, ok := w.events[id]
		c.mu.Unlock()
		if ok {
			return event, nil
		}
		select {
		case <-ctx.Done():
			return model.UploadAttachment{}, ctx.Err()
		case _, open := <-w.changed:
			if !open {
				return model.UploadAttachment{}, context.Canceled
			}
		}
	}
}

// Deliver atomically removes legacy callbacks and notifies active waiters.
// Never block the socket reader on upload processing.
func (c *CallbacksMap) Deliver(event model.UploadAttachment) {
	c.mu.Lock()
	defer c.mu.Unlock()
	id := event.FileID
	if cb, ok := c.items[id]; ok {
		delete(c.items, id)
		if timer := c.timers[id]; timer != nil {
			timer.Stop()
			delete(c.timers, id)
		}
		go cb(event)
	}
	for w := range c.watches {
		if w.id != "" && w.id != id {
			continue
		}
		if _, ok := w.events[id]; ok {
			continue
		}
		if w.id == "" {
			// Keep a bounded window of recent early events, but unrelated
			// uploads must not cancel a watch before it knows its file ID.
			if len(w.order) >= 64 {
				delete(w.events, w.order[0])
				w.order = w.order[1:]
			}
			w.order = append(w.order, id)
		}
		w.events[id] = event
		select {
		case w.changed <- struct{}{}:
		default:
		}
	}
}
