package instagram

import (
	"context"
	"database/sql"
	"testing"
	"time"
)

func TestPrepareInstagramMentionsUnsortedAndBounded(t *testing.T) {
	body := "hi @bob and @all!"
	mentions := []textMention{
		{Offset: 12, Length: 4, Type: "everyone"},
		{UserID: "12345", Offset: 3, Length: 4, Type: "person"},
		{UserID: "999", Offset: 100, Length: 5, Type: "person"}, // out of bounds, skipped
	}
	outBody, socketMentions := prepareInstagramMentions(body, "555", mentions)
	if len(socketMentions) != 2 {
		t.Fatalf("expected 2 mentions, got %d: %+v", len(socketMentions), socketMentions)
	}
	if socketMentions[0].Offset != 3 || socketMentions[0].Length != 4 {
		t.Fatalf("first mention offset/len wrong: %+v", socketMentions[0])
	}
	if socketMentions[1].Offset != 12 || socketMentions[1].Length != 5 {
		t.Fatalf("everyone mention should include ZWJ: %+v", socketMentions[1])
	}
	if outBody == body {
		t.Fatalf("expected ZWJ insertion in output body")
	}
}

func TestReserveInstagramSendIdempotencyAndConflict(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec(`CREATE TABLE instagram_sends (account TEXT NOT NULL, request_id TEXT NOT NULL, thread_id TEXT NOT NULL, body TEXT NOT NULL, state TEXT NOT NULL, message_id TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(account,request_id))`); err != nil {
		t.Fatal(err)
	}
	s := &runtimeState{db: db}
	res, conflict, err := s.reserveInstagramSend(context.Background(), "acc1", "req1", "t1", "hello")
	if err != nil || conflict || !res.Created {
		t.Fatalf("first reserve failed: res=%+v conflict=%v err=%v", res, conflict, err)
	}
	res2, conflict2, err := s.reserveInstagramSend(context.Background(), "acc1", "req1", "t1", "hello")
	if err != nil || conflict2 || res2.Created {
		t.Fatalf("replay reserve failed: res=%+v conflict=%v err=%v", res2, conflict2, err)
	}
	_, conflict3, err := s.reserveInstagramSend(context.Background(), "acc1", "req1", "t1", "different")
	if err != nil || !conflict3 {
		t.Fatalf("expected conflict on mismatched payload, got conflict=%v err=%v", conflict3, err)
	}
}

func TestDisconnectClearsCountBaseline(t *testing.T) {
	s := &runtimeState{
		countBaseline: map[string]unreadSnapshot{"t1": {base: true, latest: 1}},
		countAt:       time.Now(),
	}
	s.disconnect()
	if s.countBaseline != nil || s.countClient != nil || !s.countAt.IsZero() {
		t.Fatalf("expected count baseline cleared on disconnect")
	}
}
