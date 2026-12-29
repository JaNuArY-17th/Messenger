package instagram

import (
	"context"
	"sync"
	"time"
)

const (
	instagramHistoryCacheMaxEntries = 16
	instagramHistoryCacheTTL        = 60 * time.Second
)

type instagramPageKey struct {
	accountID string
	threadID  string
	cursor    string
}

type instagramPageResult struct {
	messages   []message
	ignoredIDs []string
	nextCursor string
	hasMore    bool
}

type instagramCacheEntry struct {
	key       instagramPageKey
	result    instagramPageResult
	storedAt  time.Time
	lastTouch time.Time
}

type instagramPrefetchCall struct {
	done   chan struct{}
	result instagramPageResult
	err    error
}

type instagramHistoryCache struct {
	mu       sync.Mutex
	entries  map[instagramPageKey]*instagramCacheEntry
	inFlight map[instagramPageKey]*instagramPrefetchCall
}

func (c *instagramHistoryCache) Clear() {
	c.mu.Lock()
	c.entries = nil
	c.inFlight = nil
	c.mu.Unlock()
}

func (c *instagramHistoryCache) GetOrFetch(
	ctx context.Context,
	accountID, threadID, cursor string,
	fetchFn func(context.Context) (instagramPageResult, error),
) (instagramPageResult, error) {
	key := instagramPageKey{accountID: accountID, threadID: threadID, cursor: cursor}
	now := time.Now()

	c.mu.Lock()
	if c.entries != nil {
		if entry, ok := c.entries[key]; ok {
			if now.Sub(entry.storedAt) <= instagramHistoryCacheTTL {
				entry.lastTouch = now
				res := entry.result
				c.mu.Unlock()
				return res, nil
			}
			delete(c.entries, key)
		}
	}
	if c.inFlight != nil {
		if call := c.inFlight[key]; call != nil {
			c.mu.Unlock()
			select {
			case <-call.done:
				return call.result, call.err
			case <-ctx.Done():
				return instagramPageResult{}, ctx.Err()
			}
		}
	}
	call := c.startLocked(key, ctx, fetchFn)
	c.mu.Unlock()

	select {
	case <-call.done:
		return call.result, call.err
	case <-ctx.Done():
		return instagramPageResult{}, ctx.Err()
	}
}

// PrefetchNext warms one cursor page ahead for the active thread without
// blocking the caller or duplicating an already cached/in-flight page.
func (c *instagramHistoryCache) PrefetchNext(
	baseCtx context.Context,
	accountID, threadID, cursor string,
	fetchFn func(context.Context) (instagramPageResult, error),
) {
	if accountID == "" || threadID == "" || cursor == "" {
		return
	}
	key := instagramPageKey{accountID: accountID, threadID: threadID, cursor: cursor}
	now := time.Now()

	c.mu.Lock()
	if c.entries != nil {
		if entry, ok := c.entries[key]; ok && now.Sub(entry.storedAt) <= instagramHistoryCacheTTL {
			c.mu.Unlock()
			return
		}
	}
	if c.inFlight != nil && c.inFlight[key] != nil {
		c.mu.Unlock()
		return
	}
	if baseCtx == nil {
		baseCtx = context.Background()
	}
	c.startLocked(key, baseCtx, fetchFn)
	c.mu.Unlock()
}

func (c *instagramHistoryCache) startLocked(
	key instagramPageKey,
	baseCtx context.Context,
	fetchFn func(context.Context) (instagramPageResult, error),
) *instagramPrefetchCall {
	if c.inFlight == nil {
		c.inFlight = make(map[instagramPageKey]*instagramPrefetchCall)
	}
	call := &instagramPrefetchCall{done: make(chan struct{})}
	c.inFlight[key] = call

	go func() {
		fetchCtx, cancel := context.WithTimeout(baseCtx, 20*time.Second)
		defer cancel()
		res, err := fetchFn(fetchCtx)
		c.mu.Lock()
		call.result = res
		call.err = err
		if c.inFlight[key] == call {
			delete(c.inFlight, key)
		}
		if err == nil {
			c.putLocked(key, res)
		}
		close(call.done)
		c.mu.Unlock()
	}()
	return call
}

func (c *instagramHistoryCache) putLocked(key instagramPageKey, res instagramPageResult) {
	if c.entries == nil {
		c.entries = make(map[instagramPageKey]*instagramCacheEntry)
	}
	now := time.Now()
	c.entries[key] = &instagramCacheEntry{
		key:       key,
		result:    res,
		storedAt:  now,
		lastTouch: now,
	}
	if len(c.entries) <= instagramHistoryCacheMaxEntries {
		return
	}
	var oldestKey instagramPageKey
	var oldestTime time.Time
	first := true
	for k, e := range c.entries {
		if first || e.lastTouch.Before(oldestTime) {
			oldestKey = k
			oldestTime = e.lastTouch
			first = false
		}
	}
	if !first {
		delete(c.entries, oldestKey)
	}
}
