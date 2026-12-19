package zalo

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func TestZaloMessagesSchemaDescIndexAndHistoryState(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if err := initSchema(db); err != nil {
		t.Fatal(err)
	}

	var idxCount int
	if err := db.QueryRow(`SELECT count(*) FROM sqlite_master WHERE type='index' AND name='zalo_message_time_desc'`).Scan(&idxCount); err != nil {
		t.Fatal(err)
	}
	if idxCount != 1 {
		t.Fatalf("expected zalo_message_time_desc index to exist")
	}

	_, err = db.Exec(`INSERT INTO zalo_messages(account, thread, id, sender, name, body, ts, outgoing) VALUES ('acc', 'u-1', 'm1', '1', 'Bob', 'hi', 1000, 0)`)
	if err != nil {
		t.Fatal(err)
	}

	s := &state{db: db, ctx: context.Background(), account: "acc"}
	mux := http.NewServeMux()
	s.routes(mux)
	scoped := httpapi.AccountScope(mux, s.activeAccount, publicRequest)

	req := httptest.NewRequest(http.MethodGet, "/v1/zalo/messages/u-1", nil)
	req.Header.Set(httpapi.AccountIDHeader, "acc")
	rec := httptest.NewRecorder()
	scoped.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	var body struct {
		Messages      []message `json:"messages"`
		HasMore       bool      `json:"hasMore"`
		HasMoreRemote bool      `json:"hasMoreRemote"`
		HistoryState  string    `json:"historyState"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if len(body.Messages) != 1 || body.HistoryState != "unavailable" || body.HasMoreRemote {
		t.Fatalf("unexpected response: %+v", body)
	}
}
