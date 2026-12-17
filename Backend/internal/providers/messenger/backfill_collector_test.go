package messenger

import (
	"testing"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

func TestBackfillCoordinatorSignalsMessagesAndExhaustion(t *testing.T) {
	coord := newBackfillCoordinator()
	w1, unreg1 := coord.register(1001, 5000)
	defer unreg1()

	// HasMoreAfter update should NOT exhaust or finish with 0 messages unless it's not a matching end.
	// Wait: with refTimestampMS=5000 and different timestamp 9999, update must be ignored cleanly.
	coord.notifyTable(&table.LSTable{
		LSUpdateExistingMessageRange: []*table.LSUpdateExistingMessageRange{
			{ThreadKey: 1001, TimestampMS: 9999, UnknownBool2: false, UnknownBool3: false},
		},
	}, nil)
	select {
	case <-w1.done:
		t.Fatal("mismatched timestamp range update should not wake waiter")
	default:
	}

	coord.notifyTable(&table.LSTable{
		LSInsertMessage: []*table.LSInsertMessage{
			{MessageId: "m1", ThreadKey: 1001},
			{MessageId: "m2", ThreadKey: 1001},
		},
		LSInsertNewMessageRange: []*table.LSInsertNewMessageRange{
			{ThreadKey: 1001, HasMoreBefore: true},
		},
	}, nil)

	select {
	case <-w1.done:
	case <-time.After(time.Second):
		t.Fatal("waiter was not signalled by notifyTable")
	}
	if w1.messageCount != 2 || w1.exhausted {
		t.Fatalf("waiter = (count=%d exhausted=%v), want (2, false)", w1.messageCount, w1.exhausted)
	}

	// Second waiter gets 0 messages and UnknownBool2 && !UnknownBool3 exhaustion signal.
	w2, unreg2 := coord.register(1001, 4000)
	defer unreg2()
	coord.notifyTable(&table.LSTable{
		LSUpdateExistingMessageRange: []*table.LSUpdateExistingMessageRange{
			{ThreadKey: 1001, TimestampMS: 4000, UnknownBool2: true, UnknownBool3: false},
		},
	}, nil)
	select {
	case <-w2.done:
	case <-time.After(time.Second):
		t.Fatal("waiter 2 was not signalled by range exhaustion")
	}
	if !w2.exhausted {
		t.Fatal("waiter 2 expected exhausted=true")
	}
}

func TestBuildLightspeedHistoryTaskSelectsCreateThreadOrFetchMessages(t *testing.T) {
	initial := buildLightspeedHistoryTask(nil, 777, 0, "")
	if _, ok := initial.(*socket.CreateThreadTask); !ok {
		t.Fatalf("empty beforeMessageID returned %T, want *socket.CreateThreadTask", initial)
	}
	older := buildLightspeedHistoryTask(nil, 777, 123456, "mid.1")
	fetchTask, ok := older.(*socket.FetchMessagesTask)
	if !ok {
		t.Fatalf("non-empty beforeMessageID returned %T, want *socket.FetchMessagesTask", older)
	}
	if fetchTask.ThreadKey != 777 || fetchTask.ReferenceTimestampMs != 123456 || fetchTask.ReferenceMessageId != "mid.1" || fetchTask.Direction != 0 || fetchTask.SyncGroup != 1 {
		t.Fatalf("unexpected FetchMessagesTask fields: %+v", fetchTask)
	}
}
