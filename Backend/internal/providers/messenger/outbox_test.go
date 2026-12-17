package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	outboxstore "messenger-native/backend/internal/providers/messenger/storage/outbox"
	"net/http"
	"net/http/httptest"
	"sync"
	"testing"

	_ "modernc.org/sqlite"
)

func newOutboxTestState(t *testing.T) *messengerRuntime {
	t.Helper()
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	db.SetMaxOpenConns(1)
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE outbox (request_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, body TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'queued', created_at INTEGER NOT NULL, payload_hash TEXT NOT NULL DEFAULT '')`); err != nil {
		t.Fatal(err)
	}
	return &messengerRuntime{db: db}
}

func TestOutboxRequestIDIsIdempotentOnlyForSamePayload(t *testing.T) {
	state := newOutboxTestState(t)
	payload := outboxstore.PayloadFingerprint{Kind: "text", ThreadID: "thread-1", Body: "hello", ReplyToMessageID: "message-1"}
	fingerprint, err := outboxstore.FingerprintPayload(payload)
	if err != nil {
		t.Fatal(err)
	}
	created, stateName, err := outboxstore.InsertRequest(context.Background(), state.db, "request-1", payload.ThreadID, payload.Body, fingerprint)
	if err != nil || !created || stateName != "" {
		t.Fatalf("first insert = (%v, %q, %v)", created, stateName, err)
	}
	_, _ = state.db.Exec(`UPDATE outbox SET state='sent' WHERE request_id='request-1'`)
	created, stateName, err = outboxstore.InsertRequest(context.Background(), state.db, "request-1", payload.ThreadID, payload.Body, fingerprint)
	if err != nil || created || stateName != "sent" {
		t.Fatalf("same-payload retry = (%v, %q, %v), want existing sent state", created, stateName, err)
	}

	changedPayload, err := outboxstore.FingerprintPayload(outboxstore.PayloadFingerprint{
		Kind: "text", ThreadID: "thread-1", Body: "different body", ReplyToMessageID: "message-1",
	})
	if err != nil {
		t.Fatal(err)
	}
	created, _, err = outboxstore.InsertRequest(context.Background(), state.db, "request-1", payload.ThreadID, "different body", changedPayload)
	if created || !errors.Is(err, outboxstore.ErrIdempotencyConflict) {
		t.Fatalf("different-payload reuse = (%v, %v), want idempotency conflict", created, err)
	}
}

func TestConcurrentOutboxRetriesInsertOnlyOnce(t *testing.T) {
	state := newOutboxTestState(t)
	fingerprint, err := outboxstore.FingerprintPayload(outboxstore.PayloadFingerprint{Kind: "text", ThreadID: "thread-1", Body: "hello"})
	if err != nil {
		t.Fatal(err)
	}
	const attempts = 12
	var wait sync.WaitGroup
	var mu sync.Mutex
	createdCount := 0
	errList := make([]error, 0)
	for i := 0; i < attempts; i++ {
		wait.Add(1)
		go func() {
			defer wait.Done()
			created, _, err := outboxstore.InsertRequest(context.Background(), state.db, "same-id", "thread-1", "hello", fingerprint)
			mu.Lock()
			defer mu.Unlock()
			if err != nil {
				errList = append(errList, err)
			}
			if created {
				createdCount++
			}
		}()
	}
	wait.Wait()
	if len(errList) != 0 {
		t.Fatalf("concurrent insert errors: %v", errList)
	}
	if createdCount != 1 {
		t.Fatalf("inserted count = %d, want exactly one", createdCount)
	}
	var count int
	if err := state.db.QueryRow(`SELECT COUNT(*) FROM outbox WHERE request_id='same-id'`).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 1 {
		t.Fatalf("outbox duplicate rows = %d", count)
	}
}

func TestAttachmentFingerprintIncludesBytesAndMetadata(t *testing.T) {
	base, err := outboxstore.FingerprintAttachment("thread-1", "photo.jpg", "image/jpeg", []byte("image-a"))
	if err != nil {
		t.Fatal(err)
	}
	changedBytes, err := outboxstore.FingerprintAttachment("thread-1", "photo.jpg", "image/jpeg", []byte("image-b"))
	if err != nil {
		t.Fatal(err)
	}
	changedName, err := outboxstore.FingerprintAttachment("thread-1", "other.jpg", "image/jpeg", []byte("image-a"))
	if err != nil {
		t.Fatal(err)
	}
	if base == changedBytes || base == changedName {
		t.Fatal("attachment fingerprint did not include content and metadata")
	}
}

func TestRecoverInterruptedOutboxDistinguishesUnsentFromUncertain(t *testing.T) {
	state := newOutboxTestState(t)
	if _, err := state.db.Exec(`INSERT INTO outbox (request_id, thread_id, body, state, created_at) VALUES ('queued-id', 'thread-1', 'queued', 'queued', 1), ('sending-id', 'thread-1', 'sending', 'sending', 2), ('sent-id', 'thread-1', 'sent', 'sent', 3)`); err != nil {
		t.Fatal(err)
	}
	if err := recoverInterruptedOutbox(context.Background(), state.db); err != nil {
		t.Fatal(err)
	}
	want := map[string]string{"queued-id": "failed", "sending-id": "uncertain", "sent-id": "sent"}
	for requestID, expected := range want {
		var actual string
		if err := state.db.QueryRow(`SELECT state FROM outbox WHERE request_id=?`, requestID).Scan(&actual); err != nil {
			t.Fatal(err)
		}
		if actual != expected {
			t.Errorf("request %s state = %q, want %q", requestID, actual, expected)
		}
	}
}

func TestUncertainOutboxCanOnlyBeClearedAfterUserConfirmsSent(t *testing.T) {
	state := newOutboxTestState(t)
	if _, err := state.db.Exec(`INSERT INTO outbox (request_id, thread_id, body, state, created_at) VALUES ('request-1', 'thread-1', 'hello', 'uncertain', 10)`); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	registerOutboxRoutes(mux, state)
	list := httptest.NewRecorder()
	mux.ServeHTTP(list, httptest.NewRequest("GET", "/v1/outbox/uncertain", nil))
	if list.Code != http.StatusOK {
		t.Fatalf("list status = %d: %s", list.Code, list.Body.String())
	}
	var items []uncertainSend
	if err := json.Unmarshal(list.Body.Bytes(), &items); err != nil {
		t.Fatal(err)
	}
	if len(items) != 1 || items[0].ThreadID != "thread-1" || items[0].Body != "hello" {
		t.Fatalf("uncertain sends = %#v", items)
	}
	confirm := httptest.NewRecorder()
	mux.ServeHTTP(confirm, httptest.NewRequest("POST", "/v1/outbox/request-1/confirm-sent", nil))
	if confirm.Code != http.StatusOK {
		t.Fatalf("confirm status = %d: %s", confirm.Code, confirm.Body.String())
	}
	missing := httptest.NewRecorder()
	mux.ServeHTTP(missing, httptest.NewRequest("POST", "/v1/outbox/request-1/confirm-sent", nil))
	if missing.Code != http.StatusNotFound {
		t.Fatalf("second confirmation status = %d, want 404", missing.Code)
	}
}

func TestOutboxStateLookup(t *testing.T) {
	state := newOutboxTestState(t)
	if _, err := state.db.Exec(`INSERT INTO outbox (request_id, thread_id, body, state, created_at)
		VALUES ('image-1', 'thread-1', 'image.png', 'failed', 10)`); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	registerOutboxRoutes(mux, state)
	for _, tc := range []struct {
		id     string
		status int
	}{{"image-1", http.StatusOK}, {"missing", http.StatusNotFound}} {
		response := httptest.NewRecorder()
		mux.ServeHTTP(response, httptest.NewRequest("GET", "/v1/outbox/"+tc.id, nil))
		if response.Code != tc.status {
			t.Fatalf("%s status = %d", tc.id, response.Code)
		}
		if tc.status == http.StatusOK {
			var body map[string]string
			if err := json.Unmarshal(response.Body.Bytes(), &body); err != nil || body["state"] != "failed" {
				t.Fatalf("state = %v, err = %v", body, err)
			}
		}
	}
}
