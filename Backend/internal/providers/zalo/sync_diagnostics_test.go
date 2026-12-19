package zalo

import (
	"encoding/json"
	"errors"
	"net/url"
	"strings"
	"testing"

	"github.com/amrakk/zcago/errs"
	"github.com/amrakk/zcago/model"
)

func encryptedPreload(t *testing.T, data any) ([]byte, []byte) {
	t.Helper()
	key := []byte("0123456789abcdef")
	inner, err := json.Marshal(map[string]any{"error_code": 0, "data": data})
	if err != nil {
		t.Fatal(err)
	}
	encrypted, err := sealParams(key, inner)
	if err != nil {
		t.Fatal(err)
	}
	outer, err := json.Marshal(map[string]any{"error_code": 0, "data": encrypted})
	if err != nil {
		t.Fatal(err)
	}
	return outer, key
}

func TestPreloadReportsRejectedAndUnknownSchemas(t *testing.T) {
	body, key := encryptedPreload(t, map[string]any{"msgs": []any{
		map[string]any{"msgId": "1", "uidFrom": "7", "idTo": "42", "ts": "1700000000000", "content": "hello"},
		map[string]any{"msgId": "2", "ts": map[string]any{}},
		nil,
	}})
	result, err := decodePreloadDetailed(body, key)
	if err != nil || result.Received != 3 || result.Rejected != 2 || len(result.Messages) != 1 {
		t.Fatalf("unexpected result: %+v, %v", result, err)
	}
	body, key = encryptedPreload(t, map[string]any{"unexpected": true})
	if _, err = decodePreloadDetailed(body, key); err == nil {
		t.Fatal("unknown schema reported success")
	}
	body, key = encryptedPreload(t, `{"groupMsgs":[]}`)
	result, err = decodePreloadDetailed(body, key)
	if err != nil || result.Received != 0 {
		t.Fatalf("wrapped data: %+v %v", result, err)
	}
}

func TestSaveFailureRollsBackAndReports(t *testing.T) {
	s := testState(t)
	if _, err := s.db.Exec("DROP TABLE zalo_message_meta"); err != nil {
		t.Fatal(err)
	}
	body := "hello"
	m := model.NewUserMessage("42", model.TMessage{MsgID: "1", UIDFrom: "7", IDTo: "42", TS: "1700000000000", Content: model.Content{String: &body}})
	if inserted, err := s.saveMessage("42", m, false, true); err == nil || inserted {
		t.Fatalf("inserted=%v err=%v", inserted, err)
	}
	var count int
	if err := s.db.QueryRow("SELECT COUNT(*) FROM zalo_messages").Scan(&count); err != nil || count != 0 {
		t.Fatalf("count=%d err=%v", count, err)
	}
}

func TestEmptyHistoryRemainsRetryable(t *testing.T) {
	h := newHistorySync(t.Context(), &historyListener{calls: make(chan *string, 1)})
	defer h.stop()
	// An empty response may belong to either type in the SDK.
	h.mu.Lock()
	req := &historyRequest{done: make(chan struct{})}
	h.pages[model.ThreadTypeUser].pending = req
	h.mu.Unlock()
	h.received(model.ThreadTypeUser, "", nil)
	<-req.done
	if req.err == nil || h.pages[model.ThreadTypeUser].exhausted {
		t.Fatal("empty response marked exhausted")
	}
}

func TestDiagnosticCategoriesDoNotExposeErrorText(t *testing.T) {
	if got := errorCategory(errors.New("failed to decrypt secret token")); got != "decrypt" {
		t.Fatal(got)
	}
	if got := errorCategory(errors.New("private URL")); got != "other" {
		t.Fatal(got)
	}
}

func TestPercentEncodedCiphertext(t *testing.T) {
	key := []byte("0123456789abcdef")
	encoded, err := sealParams(key, []byte("payload"))
	if err != nil {
		t.Fatal(err)
	}
	escaped := strings.ReplaceAll(url.PathEscape(encoded), "+", "%2B")
	plain, err := openPayload(key, escaped)
	if err != nil || string(plain) != "payload" {
		t.Fatalf("decode failed: %v", err)
	}
}

func TestListenerDetailsOnlyExposeKnownFields(t *testing.T) {
	err := errs.WrapZCA("failed to decode", "listener.handleMessages", &json.UnmarshalTypeError{Field: "message.msgId"})
	stage, field := listenerDetails(err)
	if stage != "listener.handleMessages" || field != "msgId" {
		t.Fatalf("%s %s", stage, field)
	}
	err = errs.WrapZCA("secret", "private.operation", &json.UnmarshalTypeError{Field: "private.secret"})
	stage, field = listenerDetails(err)
	if stage != "unknown" || field != "" {
		t.Fatalf("%s %s", stage, field)
	}
}

func TestEvaluatePreloadOutcome(t *testing.T) {
	if err := evaluatePreloadOutcome(preloadResult{}, 0); err != nil {
		t.Fatalf("empty valid preload should not fail: %v", err)
	}
	partial := preloadResult{
		Messages: []preloadMessage{{Message: model.TMessage{MsgID: "1"}}},
		Received: 3,
		Rejected: 2,
	}
	if err := evaluatePreloadOutcome(partial, 0); err != nil {
		t.Fatalf("partial non-chat rejections should not fail preload: %v", err)
	}
	allRejected := preloadResult{Received: 2, Rejected: 2}
	if err := evaluatePreloadOutcome(allRejected, 0); err == nil {
		t.Fatal("all rejected preload must report error")
	}
	if err := evaluatePreloadOutcome(partial, 1); err == nil {
		t.Fatal("database save error must report error")
	}
}
