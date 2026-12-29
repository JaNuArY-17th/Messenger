package instagram

import (
	"context"
	"database/sql"
	"testing"
)

func TestInstagramSQLiteMessageCacheRoundTrip(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if err := initInstagramMessageSchema(db); err != nil {
		t.Fatal(err)
	}

	input := instagramPageResult{
		messages: []message{
			{ID: "m2", ThreadID: "t1", Body: "newer", Timestamp: 2000},
			{ID: "m1", ThreadID: "t1", Body: "older", Timestamp: 1000},
		},
		nextCursor: "cur-2",
		hasMore:    true,
	}
	saveInstagramPage(context.Background(), db, "acc1", "t1", input, true)

	got, ok := loadInstagramCachedInitialPage(context.Background(), db, "acc1", "t1", 50)
	if !ok {
		t.Fatalf("expected cached page hit")
	}
	if len(got.messages) != 2 || got.messages[0].ID != "m2" || got.messages[1].ID != "m1" {
		t.Fatalf("unexpected cached messages: %+v", got.messages)
	}
	if !got.hasMore || got.nextCursor != "cur-2" {
		t.Fatalf("unexpected cached cursor: hasMore=%v cursor=%q", got.hasMore, got.nextCursor)
	}

	cleanup := instagramPageResult{
		messages:   []message{{ID: "m1", ThreadID: "t1", Body: "older", Timestamp: 1000}},
		ignoredIDs: []string{"m2"},
		nextCursor: "cur-2",
		hasMore:    true,
	}
	saveInstagramPage(context.Background(), db, "acc1", "t1", cleanup, true)
	got, ok = loadInstagramCachedInitialPage(context.Background(), db, "acc1", "t1", 50)
	if !ok {
		t.Fatalf("expected cached page hit after cleanup")
	}
	if len(got.messages) != 1 || got.messages[0].ID != "m1" {
		t.Fatalf("expected ignored message m2 to be deleted, got %+v", got.messages)
	}
}
