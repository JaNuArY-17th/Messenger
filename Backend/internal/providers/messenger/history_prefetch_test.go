package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	dbschema "messenger-native/backend/internal/providers/messenger/storage/schema"
	"net/http"
	"net/http/httptest"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	_ "modernc.org/sqlite"
)

func openPrefetchTestDB(t *testing.T) *sql.DB {
	t.Helper()
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if err := dbschema.EnsureBaseSchema(db); err != nil {
		t.Fatal(err)
	}
	if err := dbschema.MigrateDatabaseSchema(context.Background(), db); err != nil {
		t.Fatal(err)
	}
	return db
}

func TestHistoryPrefetchSingleflightCoalescesConcurrentCalls(t *testing.T) {
	db := openPrefetchTestDB(t)
	var calls atomic.Int32
	gate := make(chan struct{})

	state := &messengerRuntime{
		db:     db,
		status: "connected",
		userID: 1,
		historyFetchOverride: func(ctx context.Context, threadID string, beforeTimestamp int64, beforeMessageID string) (int, bool, error) {
			calls.Add(1)
			<-gate
			return 12, false, nil
		},
	}

	var wg sync.WaitGroup
	results := make([]historyFetchResult, 3)
	for i := 0; i < 3; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			results[idx] = ensureThreadHistoryFetch(context.Background(), state, db, "100", "m1", 1000)
		}(i)
	}
	time.Sleep(25 * time.Millisecond)
	close(gate)
	wg.Wait()

	if got := calls.Load(); got != 1 {
		t.Fatalf("expected singleflight to coalesce 3 callers into 1 fetch, got %d", got)
	}
	for i, res := range results {
		if res.err != nil || res.messageCount != 12 {
			t.Fatalf("caller %d got unexpected result: %+v", i, res)
		}
	}
}

func TestThreadMessagesFetchRemoteSingleRoundTrip(t *testing.T) {
	db := openPrefetchTestDB(t)
	_, err := db.Exec(`INSERT INTO threads(id, title) VALUES ('100', 'Alice')`)
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec(`INSERT INTO messages(id, thread_id, sender_id, body, timestamp) VALUES ('m2', '100', '2', 'newer', 2000)`)
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec(`INSERT INTO thread_message_ranges(thread_id, has_more_before, updated_at) VALUES ('100', 1, 2000)`)
	if err != nil {
		t.Fatal(err)
	}

	var fetched atomic.Int32
	state := &messengerRuntime{
		db:     db,
		status: "connected",
		userID: 1,
		historyFetchOverride: func(ctx context.Context, threadID string, beforeTimestamp int64, beforeMessageID string) (int, bool, error) {
			fetched.Add(1)
			_, err := db.ExecContext(ctx, `INSERT INTO messages(id, thread_id, sender_id, body, timestamp) VALUES ('m1', '100', '2', 'older', 1000)`)
			if err != nil {
				return 0, false, err
			}
			_, _ = db.ExecContext(ctx, `UPDATE thread_message_ranges SET has_more_before=0 WHERE thread_id='100'`)
			return 1, false, nil
		},
	}

	mux := http.NewServeMux()
	registerThreadMessagesRoute(mux, state)

	req := httptest.NewRequest(http.MethodGet, "/v1/threads/100/messages?before=2000&beforeID=m2&limit=40&fetchRemote=1", nil)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	if fetched.Load() != 1 {
		t.Fatalf("expected remote fetch to execute once, got %d", fetched.Load())
	}
	var payload map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &payload); err != nil {
		t.Fatal(err)
	}
	msgs, _ := payload["messages"].([]any)
	if len(msgs) != 1 {
		t.Fatalf("expected 1 older message returned in single round-trip, got %d", len(msgs))
	}
	if _, hasTheme := payload["theme"]; hasTheme {
		t.Fatalf("expected older page response to omit theme query payload")
	}
}
