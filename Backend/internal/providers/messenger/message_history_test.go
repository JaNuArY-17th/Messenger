package messenger

import (
	"context"
	"database/sql"
	msgstore "messenger-native/backend/internal/providers/messenger/storage/messages"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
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
	status, err := msgstore.ReadMessageHistoryAvailability(ctx, db, "thread-1")
	if err != nil {
		t.Fatal(err)
	}
	if status.State != "unknown" || status.HasMoreBefore != nil {
		t.Fatalf("missing range status = %#v, want unknown and nil cursor", status)
	}
	if _, err := db.Exec(`INSERT INTO thread_message_ranges VALUES ('thread-1', 1, 1)`); err != nil {
		t.Fatal(err)
	}
	status, err = msgstore.ReadMessageHistoryAvailability(ctx, db, "thread-1")
	if err != nil || status.State != "more" || status.HasMoreBefore == nil || !*status.HasMoreBefore {
		t.Fatalf("available range status = %#v, err=%v", status, err)
	}
	if _, err := db.Exec(`UPDATE thread_message_ranges SET has_more_before=0 WHERE thread_id='thread-1'`); err != nil {
		t.Fatal(err)
	}
	status, err = msgstore.ReadMessageHistoryAvailability(ctx, db, "thread-1")
	if err != nil || status.State != "exhausted" || status.HasMoreBefore == nil || *status.HasMoreBefore {
		t.Fatalf("exhausted range status = %#v, err=%v", status, err)
	}
}

func TestPersistMessageRangesFollowsMautrixMetaRangeFlags(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE thread_message_ranges (thread_id TEXT PRIMARY KEY, has_more_before INTEGER NOT NULL, updated_at INTEGER NOT NULL)`); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()

	runTx := func(batch *table.LSTable, mapper func(int64) int64) {
		t.Helper()
		tx, err := db.BeginTx(ctx, nil)
		if err != nil {
			t.Fatal(err)
		}
		if err := msgstore.PersistMessageRanges(ctx, tx, batch, mapper); err != nil {
			t.Fatal(err)
		}
		if err := tx.Commit(); err != nil {
			t.Fatal(err)
		}
	}

	// Insert range with HasMoreBefore=true and thread remapping.
	runTx(&table.LSTable{
		LSInsertNewMessageRange: []*table.LSInsertNewMessageRange{{
			ThreadKey:     100,
			HasMoreBefore: true,
		}},
	}, func(id int64) int64 {
		if id == 100 {
			return 200
		}
		return id
	})
	avail, err := msgstore.ReadMessageHistoryAvailability(ctx, db, "200")
	if err != nil || avail.State != "more" || avail.HasMoreBefore == nil || !*avail.HasMoreBefore {
		t.Fatalf("after LSInsertNewMessageRange = %#v, err=%v", avail, err)
	}

	// HasMoreAfter-clearing updates (false/false or true/true) MUST NOT clear has_more_before.
	runTx(&table.LSTable{
		LSUpdateExistingMessageRange: []*table.LSUpdateExistingMessageRange{
			{ThreadKey: 200, UnknownBool2: false, UnknownBool3: false},
			{ThreadKey: 200, UnknownBool2: true, UnknownBool3: true},
		},
	}, nil)
	avail, err = msgstore.ReadMessageHistoryAvailability(ctx, db, "200")
	if err != nil || avail.State != "more" || avail.HasMoreBefore == nil || !*avail.HasMoreBefore {
		t.Fatalf("HasMoreAfter updates incorrectly cleared has_more_before: %#v, err=%v", avail, err)
	}

	// UnknownBool2 && !UnknownBool3 DOES clear has_more_before.
	runTx(&table.LSTable{
		LSUpdateExistingMessageRange: []*table.LSUpdateExistingMessageRange{
			{ThreadKey: 200, UnknownBool2: true, UnknownBool3: false},
		},
	}, nil)
	avail, err = msgstore.ReadMessageHistoryAvailability(ctx, db, "200")
	if err != nil || avail.State != "exhausted" || avail.HasMoreBefore == nil || *avail.HasMoreBefore {
		t.Fatalf("UnknownBool2 && !UnknownBool3 should exhaust has_more_before: %#v, err=%v", avail, err)
	}
}

func TestReadMessageHistoryAvailabilityReportsRestoreRequiredForEmptyUnenrolledE2EE(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	for _, stmt := range []string{
		`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`,
		`CREATE TABLE threads (id TEXT PRIMARY KEY, is_e2ee INTEGER NOT NULL DEFAULT 0)`,
		`CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL)`,
		`CREATE TABLE thread_message_ranges (thread_id TEXT PRIMARY KEY, has_more_before INTEGER NOT NULL, updated_at INTEGER NOT NULL)`,
		`INSERT INTO threads VALUES ('e2ee_1', 1)`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}
	avail, err := msgstore.ReadMessageHistoryAvailability(context.Background(), db, "e2ee_1")
	if err != nil || avail.State != "restore_required" {
		t.Fatalf("unenrolled empty E2EE availability = %#v, err=%v, want restore_required", avail, err)
	}

	if _, err := db.Exec(`INSERT INTO backend_meta VALUES ('secure_history_device:7', '{"id":"dev1"}')`); err != nil {
		t.Fatal(err)
	}
	avail, err = msgstore.ReadMessageHistoryAvailability(context.Background(), db, "e2ee_1")
	if err != nil || avail.State != "unknown" {
		t.Fatalf("enrolled empty E2EE availability = %#v, err=%v, want unknown", avail, err)
	}
}
