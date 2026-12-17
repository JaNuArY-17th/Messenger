package messenger

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

type captureForwardExecutor struct {
	tasks     []*socket.SendMessageTask
	uncertain bool
}

func (f *captureForwardExecutor) WaitUntilCanSendMessages(context.Context, time.Duration) error {
	return nil
}
func (f *captureForwardExecutor) ExecuteTasks(_ context.Context, tasks ...socket.Task) (*table.LSTable, error) {
	task := tasks[0].(*socket.SendMessageTask)
	f.tasks = append(f.tasks, task)
	if f.uncertain {
		return nil, nil
	}
	id := (&methods.MetaMessageID{ChatType: 'c', Time: time.Now(), TxnID: 42}).String()
	return &table.LSTable{LSReplaceOptimsiticMessage: []*table.LSReplaceOptimsiticMessage{{OfflineThreadingId: strconv.FormatInt(task.Otid, 10), MessageId: id}}}, nil
}

func TestForwardMessageRoutingAndDeduplication(t *testing.T) {
	db := newThreadMessagesTestDB(t)
	if _, err := db.Exec(`INSERT INTO threads(id,title,is_e2ee) VALUES ('42','Target',0),('43','Encrypted',1);
        INSERT INTO messages(id,thread_id,sender_id,body,timestamp) VALUES ('source','t1','7','hello',1)`); err != nil {
		t.Fatal(err)
	}
	executor := &captureForwardExecutor{}
	state := &messengerRuntime{db: db, status: "connected", forwardTaskExecutor: executor}
	mux := http.NewServeMux()
	registerMessageForwardRoutes(mux, state)
	post := func(body string) *httptest.ResponseRecorder {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest("POST", "/v1/messages/source/forward", strings.NewReader(body)))
		return rec
	}
	body := `{"clientRequestID":"r1","targetThreadID":"42"}`
	for i := 0; i < 2; i++ {
		rec := post(body)
		var result map[string]string
		if rec.Code != 200 || json.Unmarshal(rec.Body.Bytes(), &result) != nil || result["state"] != "sent" {
			t.Fatalf("forward: %d %s", rec.Code, rec.Body.String())
		}
	}
	if len(executor.tasks) != 1 || executor.tasks[0].SendType != table.FORWARD || executor.tasks[0].ForwardedMsgId != "source" {
		t.Fatalf("unexpected tasks: %+v", executor.tasks)
	}
	if rec := post(`{"clientRequestID":"r2","targetThreadID":"43"}`); rec.Code != 422 {
		t.Fatalf("encrypted target: %d", rec.Code)
	}
	if rec := post(`{"clientRequestID":"r1","targetThreadID":"t1"}`); rec.Code == 200 {
		t.Fatal("invalid target accepted")
	}
	executor.uncertain = true
	if rec := post(`{"clientRequestID":"r3","targetThreadID":"42"}`); !strings.Contains(rec.Body.String(), "uncertain") {
		t.Fatal(rec.Body.String())
	}
	if rec := post(`{"clientRequestID":"r4","targetThreadID":"42"}`); !strings.Contains(rec.Body.String(), "uncertain") || len(executor.tasks) != 2 {
		t.Fatal("uncertain forward was repeated")
	}
	lateID := (&methods.MetaMessageID{ChatType: 'c', Time: time.Now(), TxnID: 43}).String()
	late := &table.LSTable{LSReplaceOptimsiticMessage: []*table.LSReplaceOptimsiticMessage{{OfflineThreadingId: strconv.FormatInt(executor.tasks[1].Otid, 10), MessageId: lateID}}}
	if err := persistTable(context.Background(), db, late); err != nil {
		t.Fatal(err)
	}
	var stateName, savedID string
	if err := db.QueryRow(`SELECT state,message_id FROM forward_requests WHERE request_id='r3'`).Scan(&stateName, &savedID); err != nil || stateName != "sent" || savedID != lateID {
		t.Fatalf("late confirmation: %s %s %v", stateName, savedID, err)
	}
}

func TestPinnedMessageEventsPersistAndClear(t *testing.T) {
	db := newThreadMessagesTestDB(t)
	ctx := context.Background()
	batch := &table.LSTable{LSSetPinnedMessage: []*table.LSSetPinnedMessage{{ThreadKey: 42, MessageId: "m1", PinnedTimestampMs: 123}}}
	if err := persistTable(ctx, db, batch); err != nil {
		t.Fatal(err)
	}
	var timestamp int64
	if err := db.QueryRow(`SELECT pinned_at FROM pinned_messages WHERE thread_id='42' AND message_id='m1'`).Scan(&timestamp); err != nil || timestamp != 123 {
		t.Fatalf("pin: %d %v", timestamp, err)
	}
	if err := persistTable(ctx, db, &table.LSTable{LSClearPinnedMessages: []*table.LSClearPinnedMessages{{ThreadKey: 42}}}); err != nil {
		t.Fatal(err)
	}
	var count int
	if err := db.QueryRow(`SELECT COUNT(*) FROM pinned_messages WHERE thread_id='42'`).Scan(&count); err != nil || count != 0 {
		t.Fatalf("clear: %d %v", count, err)
	}
}
