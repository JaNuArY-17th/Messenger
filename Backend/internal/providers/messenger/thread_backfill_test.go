package messenger

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	_ "modernc.org/sqlite"
)

func TestNormalizeThreadBackfillConfig(t *testing.T) {
	if got := normalizeThreadBackfillConfig(threadBackfillConfig{BatchCount: -5, BatchDelayMS: 0}); got.BatchCount != -1 || got.BatchDelayMS != 2000 {
		t.Fatalf("unexpected normalized defaults: %+v", got)
	}
	if got := normalizeThreadBackfillConfig(threadBackfillConfig{BatchCount: 0, BatchDelayMS: 100}); got.BatchCount != 0 || got.BatchDelayMS != 500 {
		t.Fatalf("unexpected normalized min clamp: %+v", got)
	}
	if got := normalizeThreadBackfillConfig(threadBackfillConfig{BatchCount: 15, BatchDelayMS: 60000}); got.BatchCount != 15 || got.BatchDelayMS != 30000 {
		t.Fatalf("unexpected normalized max clamp: %+v", got)
	}
}

func TestThreadBackfillConfigCompletionAndRoutes(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`); err != nil {
		t.Fatal(err)
	}

	state := &messengerRuntime{db: db, userID: 77}
	mux := http.NewServeMux()
	registerThreadBackfillRoutes(mux, state)

	// Default config: batchCount = -1, batchDelayMs = 2000.
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest("GET", "/v1/settings/thread-backfill", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("GET settings status = %d", rec.Code)
	}
	var snap threadBackfillStateSnapshot
	if err := json.Unmarshal(rec.Body.Bytes(), &snap); err != nil {
		t.Fatal(err)
	}
	if snap.BatchCount != -1 || snap.BatchDelayMS != 2000 || snap.Status != "idle" {
		t.Fatalf("unexpected default snapshot: %+v", snap)
	}

	// Update config via PUT to 10 pages, 3000ms.
	body := bytes.NewBufferString(`{"batchCount":10,"batchDelayMs":3000}`)
	putRec := httptest.NewRecorder()
	mux.ServeHTTP(putRec, httptest.NewRequest("PUT", "/v1/settings/thread-backfill", body))
	if putRec.Code != http.StatusOK {
		t.Fatalf("PUT settings status = %d: %s", putRec.Code, putRec.Body.String())
	}
	if err := json.Unmarshal(putRec.Body.Bytes(), &snap); err != nil {
		t.Fatal(err)
	}
	if snap.BatchCount != 10 || snap.BatchDelayMS != 3000 {
		t.Fatalf("updated snapshot = %+v, want (10, 3000)", snap)
	}

	// Completion flags persist and reset cleanly.
	ctx := context.Background()
	markThreadBackfillCompleted(ctx, db, regularThreadBackfillKey(77))
	markThreadBackfillCompleted(ctx, db, e2eeThreadBackfillKey(77))
	regDone, e2eeDone := readThreadBackfillCompletion(ctx, db, 77)
	if !regDone || !e2eeDone {
		t.Fatalf("expected both completion flags true, got (%v, %v)", regDone, e2eeDone)
	}
	resetThreadBackfillState(ctx, db, 77)
	regDone, e2eeDone = readThreadBackfillCompletion(ctx, db, 77)
	if regDone || e2eeDone {
		t.Fatalf("expected both completion flags reset, got (%v, %v)", regDone, e2eeDone)
	}
}
