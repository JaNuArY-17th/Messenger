package main

import (
	"context"
	"database/sql"
	"testing"

	_ "modernc.org/sqlite"
)

func TestReadMessageHistoryAvailabilityTracksUnknownMoreAndExhausted(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE thread_message_ranges (thread_id TEXT PRIMARY KEY, has_more_before INTEGER NOT NULL, updated_at INTEGER NOT NULL)`); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	status, err := readMessageHistoryAvailability(ctx, db, "thread-1")
	if err != nil {
		t.Fatal(err)
	}
	if status.State != "unknown" || status.HasMoreBefore != nil {
		t.Fatalf("missing range status = %#v, want unknown and nil cursor", status)
	}
	if _, err := db.Exec(`INSERT INTO thread_message_ranges VALUES ('thread-1', 1, 1)`); err != nil {
		t.Fatal(err)
	}
	status, err = readMessageHistoryAvailability(ctx, db, "thread-1")
	if err != nil || status.State != "more" || status.HasMoreBefore == nil || !*status.HasMoreBefore {
		t.Fatalf("available range status = %#v, err=%v", status, err)
	}
	if _, err := db.Exec(`UPDATE thread_message_ranges SET has_more_before=0 WHERE thread_id='thread-1'`); err != nil {
		t.Fatal(err)
	}
	status, err = readMessageHistoryAvailability(ctx, db, "thread-1")
	if err != nil || status.State != "exhausted" || status.HasMoreBefore == nil || *status.HasMoreBefore {
		t.Fatalf("exhausted range status = %#v, err=%v", status, err)
	}
}
