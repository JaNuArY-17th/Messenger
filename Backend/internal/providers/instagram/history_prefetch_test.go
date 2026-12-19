package instagram

import (
	"context"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestInstagramHistoryCachePrefetchAndSingleflight(t *testing.T) {
	var cache instagramHistoryCache
	var calls atomic.Int32
	gate := make(chan struct{})

	fetch := func(ctx context.Context) (instagramPageResult, error) {
		calls.Add(1)
		<-gate
		return instagramPageResult{
			messages:   []message{{ID: "ig-1", Body: "hello"}},
			nextCursor: "cursor-2",
			hasMore:    true,
		}, nil
	}

	cache.PrefetchNext(context.Background(), "acc1", "t1", "cursor-1", fetch)

	var wg sync.WaitGroup
	wg.Add(1)
	var got instagramPageResult
	var gotErr error
	go func() {
		defer wg.Done()
		got, gotErr = cache.GetOrFetch(context.Background(), "acc1", "t1", "cursor-1", fetch)
	}()

	time.Sleep(20 * time.Millisecond)
	close(gate)
	wg.Wait()

	if gotErr != nil || len(got.messages) != 1 || got.nextCursor != "cursor-2" {
		t.Fatalf("unexpected result: %+v err=%v", got, gotErr)
	}
	if calls.Load() != 1 {
		t.Fatalf("expected prefetch + GetOrFetch to share 1 upstream call, got %d", calls.Load())
	}

	// Second call should hit warm cache immediately without another fetch.
	cached, err := cache.GetOrFetch(context.Background(), "acc1", "t1", "cursor-1", fetch)
	if err != nil || len(cached.messages) != 1 {
		t.Fatalf("expected cached hit, got %+v err=%v", cached, err)
	}
	if calls.Load() != 1 {
		t.Fatalf("expected cache hit with 0 extra fetches, got %d", calls.Load())
	}

	// Clear should evict entries.
	cache.Clear()
	if cache.entries != nil || cache.inFlight != nil {
		t.Fatalf("expected cache to be cleared")
	}
}
