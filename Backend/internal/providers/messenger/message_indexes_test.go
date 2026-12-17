package messenger

import (
	"context"
	"database/sql"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"strings"
	"testing"
)

func TestEnsureMessageIndexesSupportsStableMessagePagination(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE messages (id TEXT, thread_id TEXT, sender_id TEXT, body TEXT, timestamp INTEGER, outgoing INTEGER)`); err != nil {
		t.Fatal(err)
	}
	if err := schema.EnsureMessageIndexes(context.Background(), db); err != nil {
		t.Fatalf("ensure message indexes: %v", err)
	}
	rows, err := db.Query(`EXPLAIN QUERY PLAN SELECT id, thread_id, sender_id, body, timestamp, outgoing FROM messages WHERE thread_id = ? AND (timestamp < ? OR (timestamp = ? AND id < ?)) ORDER BY timestamp DESC, id DESC LIMIT ?`, "thread", 1000, 1000, "message", 50)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var details []string
	for rows.Next() {
		var id, parent, unused int
		var detail string
		if err := rows.Scan(&id, &parent, &unused, &detail); err != nil {
			t.Fatal(err)
		}
		details = append(details, detail)
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	for _, detail := range details {
		if strings.Contains(detail, "messages_thread_timestamp_id") {
			return
		}
	}
	t.Fatalf("stable message page did not use the composite index; query plan: %v", details)
}
