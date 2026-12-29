package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"net/http"
	"net/http/httptest"
	"testing"

	_ "modernc.org/sqlite"
)

// newThreadMessagesTestDB bootstraps the exact production schema (base tables
// + migrations + theme schema) so route-level tests exercise the same layout
// the packaged backend uses.
func newThreadMessagesTestDB(t *testing.T) *sql.DB {
	t.Helper()
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if err := schema.EnsureBaseSchema(db); err != nil {
		t.Fatal(err)
	}
	if err := schema.MigrateDatabaseSchema(context.Background(), db); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(conversationThemeSchema); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO threads (id, title) VALUES ('t1', 'Thread One')`); err != nil {
		t.Fatal(err)
	}
	return db
}

func getThreadMessages(t *testing.T, state *messengerRuntime, query string) (*httptest.ResponseRecorder, map[string]any) {
	t.Helper()
	mux := http.NewServeMux()
	registerThreadMessagesRoute(mux, state)
	request := httptest.NewRequest(http.MethodGet, "/v1/threads/t1/messages"+query, nil)
	response := httptest.NewRecorder()
	mux.ServeHTTP(response, request)
	var body map[string]any
	if response.Code == http.StatusOK {
		if err := json.Unmarshal(response.Body.Bytes(), &body); err != nil {
			t.Fatalf("decode response: %v", err)
		}
	}
	return response, body
}

func TestThreadMessagesRouteFiltersUnsentAndFlagsEdited(t *testing.T) {
	db := newThreadMessagesTestDB(t)
	if _, err := db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status, unsent, is_edited) VALUES
		('m1', 't1', 'u1', 'plain', 100, 1, 2, 0, 0),
		('m2', 't1', 'u1', 'edited body', 200, 1, 2, 0, 1),
		('m3', 't1', 'u2', 'gone', 300, 0, 0, 1, 0)`); err != nil {
		t.Fatal(err)
	}
	state := &messengerRuntime{db: db, status: "connected"}
	response, body := getThreadMessages(t, state, "")
	if response.Code != http.StatusOK {
		t.Fatalf("status = %d: %s", response.Code, response.Body.String())
	}
	if body["connectionStatus"] != "connected" {
		t.Errorf("connectionStatus = %v, want connected", body["connectionStatus"])
	}
	messages, ok := body["messages"].([]any)
	if !ok || len(messages) != 3 {
		t.Fatalf("messages = %v, want 3 entries (unsent returned as tombstone)", body["messages"])
	}
	// Page is ordered newest-first; m3 (unsent) must be marked isUnsent with empty body and no canForward.
	unsentEntry := messages[0].(map[string]any)
	first := messages[1].(map[string]any)
	second := messages[2].(map[string]any)
	if unsentEntry["id"] != "m3" || unsentEntry["isUnsent"] != true || unsentEntry["body"] != "" {
		t.Fatalf("unsent entry = %v, want id=m3 isUnsent=true body=''", unsentEntry)
	}
	if _, exists := unsentEntry["canForward"]; exists {
		t.Errorf("m3 must not carry canForward when unsent")
	}
	if first["id"] != "m2" || second["id"] != "m1" {
		t.Fatalf("message order = %v, %v; want m2 then m1", first["id"], second["id"])
	}
	if edited, ok := first["isEdited"].(bool); !ok || !edited {
		t.Errorf("m2 isEdited = %v, want true", first["isEdited"])
	}
	if _, exists := second["isEdited"]; exists {
		t.Errorf("m1 must not carry an isEdited key when unset")
	}
}

func TestThreadMessagesRouteAttachesPollPayload(t *testing.T) {
	db := newThreadMessagesTestDB(t)
	if _, err := db.Exec(`INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '777')`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES
		('m1', 't1', 'u2', 'poll message', 100, 0, 0),
		('m2', 't1', 'u1', 'no poll here', 200, 1, 2)`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO polls (poll_id, thread_id, message_id, question, updated_at_ms) VALUES (501, 't1', 'm1', 'Lunch?', 1)`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO poll_options (poll_id, option_id, option_text, sort_key) VALUES (501, 1, 'Pho', 1), (501, 2, 'Bun cha', 2)`); err != nil {
		t.Fatal(err)
	}
	// Two voters on option 1: self (777) and another user (888).
	if _, err := db.Exec(`INSERT INTO poll_votes (poll_id, option_id, voter_id, voted_at_ms, vote_count) VALUES (501, 1, 777, 2, 1), (501, 1, 888, 2, 1)`); err != nil {
		t.Fatal(err)
	}
	state := &messengerRuntime{db: db, status: "connected"}
	response, body := getThreadMessages(t, state, "")
	if response.Code != http.StatusOK {
		t.Fatalf("status = %d: %s", response.Code, response.Body.String())
	}
	messages := body["messages"].([]any)
	withPoll := messages[1].(map[string]any) // m1 is oldest -> last
	if withPoll["id"] != "m1" {
		t.Fatalf("unexpected message %v", withPoll["id"])
	}
	pollRaw, ok := withPoll["poll"]
	if !ok {
		t.Fatal("m1 has no poll payload")
	}
	pollJSON, err := json.Marshal(pollRaw)
	if err != nil {
		t.Fatal(err)
	}
	var poll struct {
		PollID   int64 `json:"pollID"`
		Question string
		Options  []struct {
			OptionID  int64 `json:"optionID"`
			Text      string
			VoteCount int64 `json:"voteCount"`
			Voted     bool
		}
	}
	if err := json.Unmarshal(pollJSON, &poll); err != nil {
		t.Fatal(err)
	}
	if poll.PollID != 501 || poll.Question != "Lunch?" || len(poll.Options) != 2 {
		t.Fatalf("poll payload = %+v", poll)
	}
	if poll.Options[0].OptionID != 1 || poll.Options[0].VoteCount != 2 || !poll.Options[0].Voted {
		t.Errorf("option 1 = %+v, want voteCount 2 and voted true", poll.Options[0])
	}
	if poll.Options[1].OptionID != 2 || poll.Options[1].VoteCount != 0 || poll.Options[1].Voted {
		t.Errorf("option 2 = %+v, want zero votes", poll.Options[1])
	}
	withoutPoll := messages[0].(map[string]any) // m2 newest
	if _, exists := withoutPoll["poll"]; exists {
		t.Errorf("m2 must not carry a poll key")
	}
}

func TestThreadMessagesRouteRejectsBadLimit(t *testing.T) {
	db := newThreadMessagesTestDB(t)
	state := &messengerRuntime{db: db, status: "connected"}
	for _, query := range []string{"?limit=0", "?limit=101", "?limit=abc"} {
		response, _ := getThreadMessages(t, state, query)
		if response.Code != http.StatusBadRequest {
			t.Errorf("%s status = %d, want 400", query, response.Code)
		}
	}
}

func TestReplyPreviewsResolveOriginalWithinThread(t *testing.T) {
	db := newThreadMessagesTestDB(t)
	_, err := db.Exec(`INSERT INTO threads (id,title) VALUES ('other','Other');
		INSERT INTO contacts (id, name) VALUES ('self','Me'), ('peer','Peer');
		INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, unsent,
			reply_to_id, reply_to_sender_id, reply_to_snippet) VALUES
		('text','t1','self','Original text',10,1,0,'','',''),
		('photo','t1','peer','',11,0,0,'','',''),
		('sticker','t1','peer','',12,0,0,'','',''),
		('revoked','t1','peer','private',13,0,1,'','',''),
		('foreign','other','peer','private foreign text',14,0,0,'','',''),
		('r1','t1','peer','reply',20,0,0,'text','',''),
		('r2','t1','self','reply',21,1,0,'photo','',''),
		('r3','t1','self','reply',22,1,0,'sticker','',''),
		('r4','t1','self','reply',23,1,0,'revoked','','old private text'),
		('r5','t1','self','reply',24,1,0,'foreign','','quoted fallback'),
		('r6','t1','self','reply',25,1,0,'missing','','quoted fallback');
		UPDATE messages SET sticker_id=123 WHERE id='sticker';
		INSERT INTO message_attachments (attachment_id,message_id,attachment_kind) VALUES ('a','photo','image');`)
	if err != nil {
		t.Fatal(err)
	}
	response, body := getThreadMessages(t, &messengerRuntime{db: db, status: "connected"}, "")
	if response.Code != http.StatusOK {
		t.Fatalf("status %d: %s", response.Code, response.Body.String())
	}
	replies := make(map[string]map[string]any)
	for _, entry := range body["messages"].([]any) {
		message := entry.(map[string]any)
		if quote, ok := message["replyTo"].(map[string]any); ok {
			replies[message["id"].(string)] = quote
		}
	}
	for id, expected := range map[string]string{"r1": "Original text", "r2": "[Photo]", "r3": "[Sticker]", "r4": "[Message unsent]", "r5": "quoted fallback", "r6": "quoted fallback"} {
		if replies[id]["snippet"] != expected {
			t.Errorf("%s snippet = %v, want %q", id, replies[id]["snippet"], expected)
		}
	}
	if replies["r1"]["senderName"] != "Me" {
		t.Errorf("sender = %v", replies["r1"]["senderName"])
	}
}
