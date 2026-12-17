package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	_ "modernc.org/sqlite"
)

func TestDiagnosticsEndpointReportsStatsAndRecentErrors(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	for _, stmt := range []string{
		`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`,
		`CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', snippet TEXT NOT NULL DEFAULT '', is_e2ee INTEGER NOT NULL DEFAULT 0)`,
		`CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '')`,
		`INSERT INTO threads VALUES ('1', 'Alice', 'hi', 0), ('2', '', '', 1)`,
		`INSERT INTO messages VALUES ('m1', '1', 'secret message content must not leak')`,
		`INSERT INTO contacts VALUES ('c1', 'Alice', '')`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}

	state := &messengerRuntime{db: db, status: "connected"}
	state.recordDiagnosticError("e2ee_preview_backfill", errors.New("test archive error"))

	mux := http.NewServeMux()
	registerDiagnosticsRoute(mux, state)

	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest("GET", "/v1/diagnostics", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /v1/diagnostics status = %d", rec.Code)
	}
	raw := rec.Body.String()
	if strings.Contains(raw, "secret message content") {
		t.Fatalf("diagnostics leaked message body: %s", raw)
	}
	var payload map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &payload); err != nil {
		t.Fatal(err)
	}
	if int(payload["totalThreads"].(float64)) != 2 ||
		int(payload["e2eeThreads"].(float64)) != 1 ||
		int(payload["emptyTitleThreads"].(float64)) != 1 ||
		int(payload["zeroMessageE2EEThreads"].(float64)) != 1 ||
		int(payload["contactsCount"].(float64)) != 1 {
		t.Fatalf("unexpected diagnostics counts: %v", payload)
	}
}

func TestParseArchiveRangeExceptionExtractsMailboxException(t *testing.T) {
	body := []byte(`{"data":{"viewer":{"encrypted_backup":{"mailbox":{"messages_from_selected_threads":[{"exception_string":"DEVICE_NOT_AUTHORIZED","thread_not_found":false,"should_delete_mailbox":false}]}}}}}`)
	got := parseArchiveRangeException(body)
	if got != "DEVICE_NOT_AUTHORIZED" {
		t.Fatalf("parseArchiveRangeException = %q, want DEVICE_NOT_AUTHORIZED", got)
	}
}

func TestClearHistoryAndBackfillStateRemovesDeviceAndCursors(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	for _, stmt := range []string{
		`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`,
		`INSERT INTO backend_meta VALUES ('history_device_100', '{"id":"dev1"}')`,
		`INSERT INTO backend_meta VALUES ('encrypted_backfill_100_999', '{"before":1}')`,
		`INSERT INTO backend_meta VALUES ('thread_backfill_e2ee_100', '1')`,
		`INSERT INTO backend_meta VALUES ('messenger_user_id', '100')`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}
	if err := clearHistoryAndBackfillState(context.Background(), db); err != nil {
		t.Fatalf("clearHistoryAndBackfillState: %v", err)
	}
	var count int
	if err := db.QueryRow(`SELECT COUNT(*) FROM backend_meta WHERE key != 'messenger_user_id'`).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 0 {
		t.Fatalf("remaining history/backfill keys = %d, want 0", count)
	}
}
