package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

type capturePollExecutor struct {
	tasks []socket.Task
	err   error
}

func (f *capturePollExecutor) ExecuteTasks(_ context.Context, tasks ...socket.Task) (*table.LSTable, error) {
	f.tasks = append(f.tasks, tasks...)
	return nil, f.err
}

func newPollTestState(t *testing.T, isGroup int) (*messengerRuntime, *sql.DB) {
	t.Helper()
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	schema := `
CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '7');
CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', snippet TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, unread INTEGER NOT NULL DEFAULT 0, folder TEXT NOT NULL DEFAULT 'inbox', last_read_at INTEGER NOT NULL DEFAULT 0, is_group INTEGER NOT NULL DEFAULT 0, is_e2ee INTEGER NOT NULL DEFAULT 0);
CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0, send_status INTEGER NOT NULL DEFAULT 0, reply_to_id TEXT NOT NULL DEFAULT '', reply_to_sender_id TEXT NOT NULL DEFAULT '', reply_to_snippet TEXT NOT NULL DEFAULT '', unsent INTEGER NOT NULL DEFAULT 0, is_edited INTEGER NOT NULL DEFAULT 0);
CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL);
CREATE TABLE polls (poll_id INTEGER PRIMARY KEY, thread_id TEXT NOT NULL DEFAULT '', message_id TEXT NOT NULL DEFAULT '', question TEXT NOT NULL DEFAULT '', updated_at_ms INTEGER NOT NULL DEFAULT 0);
CREATE TABLE poll_options (poll_id INTEGER NOT NULL, option_id INTEGER NOT NULL, option_text TEXT NOT NULL DEFAULT '', sort_key INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(poll_id, option_id));
CREATE TABLE poll_votes (poll_id INTEGER NOT NULL, option_id INTEGER NOT NULL, voter_id INTEGER NOT NULL, voted_at_ms INTEGER NOT NULL DEFAULT 0, vote_count INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(poll_id, option_id, voter_id));`
	if _, err := db.Exec(schema); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO threads (id, title, is_group) VALUES ('42', 'Group thread', ?)`, isGroup); err != nil {
		t.Fatal(err)
	}
	state := &messengerRuntime{db: db, status: "connected", client: &messagix.Client{}, events: eventstore.New()}
	return state, db
}

func TestCreatePollSendsTaskForGroup(t *testing.T) {
	state, _ := newPollTestState(t, 1)
	executor := &capturePollExecutor{}
	state.pollTaskExecutor = executor
	mux := http.NewServeMux()
	registerPollRoutes(mux, state)

	body := `{"question":"Lunch?","options":["Pizza","Sushi","Burgers"]}`
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/threads/42/polls", strings.NewReader(body)))
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if len(executor.tasks) != 1 {
		t.Fatalf("expected 1 task, got %d", len(executor.tasks))
	}
	task, ok := executor.tasks[0].(*socket.CreatePollTask)
	if !ok {
		t.Fatalf("task type = %T", executor.tasks[0])
	}
	if task.QuestionText != "Lunch?" || task.ThreadKey != 42 || task.SyncGroup != 1 {
		t.Fatalf("task = %+v", task)
	}
	want := []string{"Pizza", "Sushi", "Burgers"}
	if len(task.Options) != len(want) {
		t.Fatalf("options = %v, want %v", task.Options, want)
	}
	for i := range want {
		if task.Options[i] != want[i] {
			t.Fatalf("options = %v, want %v", task.Options, want)
		}
	}
}

func TestCreatePollRejectsOneToOneThread(t *testing.T) {
	state, _ := newPollTestState(t, 0)
	executor := &capturePollExecutor{}
	state.pollTaskExecutor = executor
	mux := http.NewServeMux()
	registerPollRoutes(mux, state)

	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/threads/42/polls", strings.NewReader(`{"question":"Q","options":["A","B"]}`)))
	if recorder.Code != http.StatusUnprocessableEntity {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if len(executor.tasks) != 0 {
		t.Fatalf("task must not be sent for one-to-one threads, got %d", len(executor.tasks))
	}
}

func TestCreatePollValidation(t *testing.T) {
	state, _ := newPollTestState(t, 1)
	state.pollTaskExecutor = &capturePollExecutor{}
	mux := http.NewServeMux()
	registerPollRoutes(mux, state)
	cases := []string{
		`{"question":"","options":["A","B"]}`,
		`{"question":"Q","options":["A"]}`,
		`{"question":"Q","options":["A","A"]}`,
		`{"question":"Q","options":["A"," A "]}`,
		`{"question":"Q","options":["A","  "]}`,
		`{"question":"` + strings.Repeat("q", 141) + `","options":["A","B"]}`,
		`{"question":"Q","options":["` + strings.Repeat("o", 141) + `","B"]}`,
	}
	for _, body := range cases {
		recorder := httptest.NewRecorder()
		mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/threads/42/polls", strings.NewReader(body)))
		if recorder.Code != http.StatusBadRequest {
			t.Fatalf("body %q: status = %d, want 400", body, recorder.Code)
		}
	}
}

func TestCreatePollDisconnectedAndUnknownThread(t *testing.T) {
	state, _ := newPollTestState(t, 1)
	state.pollTaskExecutor = &capturePollExecutor{}
	mux := http.NewServeMux()
	registerPollRoutes(mux, state)

	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/threads/99/polls", strings.NewReader(`{"question":"Q","options":["A","B"]}`)))
	if recorder.Code != http.StatusNotFound {
		t.Fatalf("unknown thread status = %d, want 404", recorder.Code)
	}
	state.status = "disconnected"
	recorder = httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/threads/42/polls", strings.NewReader(`{"question":"Q","options":["A","B"]}`)))
	if recorder.Code != http.StatusServiceUnavailable {
		t.Fatalf("disconnected status = %d, want 503", recorder.Code)
	}
}

func TestVotePollSendsSortedSelection(t *testing.T) {
	state, db := newPollTestState(t, 1)
	if _, err := db.Exec(`INSERT INTO polls (poll_id, thread_id, message_id, question) VALUES (500, '42', 'msg-1', 'Lunch?');
		INSERT INTO poll_options (poll_id, option_id, option_text, sort_key) VALUES (500, 30, 'Burgers', 2), (500, 10, 'Pizza', 1)`); err != nil {
		t.Fatal(err)
	}
	executor := &capturePollExecutor{}
	state.pollTaskExecutor = executor
	mux := http.NewServeMux()
	registerPollRoutes(mux, state)

	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/polls/500/vote", strings.NewReader(`{"optionIDs":[30,10,30]}`)))
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if len(executor.tasks) != 1 {
		t.Fatalf("expected 1 task, got %d", len(executor.tasks))
	}
	task, ok := executor.tasks[0].(*socket.UpdatePollTask)
	if !ok {
		t.Fatalf("task type = %T", executor.tasks[0])
	}
	if task.PollID != 500 || task.ThreadKey != 42 || task.SyncGroup != 1 {
		t.Fatalf("task = %+v", task)
	}
	if len(task.SelectedOptions) != 2 || task.SelectedOptions[0] != 10 || task.SelectedOptions[1] != 30 {
		t.Fatalf("selected options = %v, want sorted+deduped [10 30]", task.SelectedOptions)
	}
}

func TestVotePollUnknownOptionAndMissingPoll(t *testing.T) {
	state, db := newPollTestState(t, 1)
	if _, err := db.Exec(`INSERT INTO polls (poll_id, thread_id, message_id, question) VALUES (500, '42', 'msg-1', 'Lunch?');
		INSERT INTO poll_options (poll_id, option_id, option_text, sort_key) VALUES (500, 10, 'Pizza', 1)`); err != nil {
		t.Fatal(err)
	}
	executor := &capturePollExecutor{}
	state.pollTaskExecutor = executor
	mux := http.NewServeMux()
	registerPollRoutes(mux, state)

	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/polls/500/vote", strings.NewReader(`{"optionIDs":[99]}`)))
	if recorder.Code != http.StatusBadRequest {
		t.Fatalf("unknown option status = %d, want 400", recorder.Code)
	}
	recorder = httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/polls/777/vote", strings.NewReader(`{"optionIDs":[10]}`)))
	if recorder.Code != http.StatusNotFound {
		t.Fatalf("missing poll status = %d, want 404", recorder.Code)
	}
	recorder = httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/polls/500/vote", strings.NewReader(`{"optionIDs":[]}`)))
	if recorder.Code != http.StatusBadRequest {
		t.Fatalf("empty selection status = %d, want 400", recorder.Code)
	}
	if len(executor.tasks) != 0 {
		t.Fatalf("no task expected for invalid votes, got %d", len(executor.tasks))
	}
}

func TestRefreshPollSendsQueryTask(t *testing.T) {
	state, db := newPollTestState(t, 1)
	if _, err := db.Exec(`INSERT INTO polls (poll_id, thread_id, message_id, question) VALUES (500, '42', 'msg-1', 'Lunch?')`); err != nil {
		t.Fatal(err)
	}
	executor := &capturePollExecutor{}
	state.pollTaskExecutor = executor
	mux := http.NewServeMux()
	registerPollRoutes(mux, state)

	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/polls/500/refresh", strings.NewReader("")))
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if len(executor.tasks) != 1 {
		t.Fatalf("expected 1 task, got %d", len(executor.tasks))
	}
	task, ok := executor.tasks[0].(*socket.PollPointQueryTask)
	if !ok {
		t.Fatalf("task type = %T", executor.tasks[0])
	}
	if task.PollID != 500 || task.ThreadKey != 42 || task.SyncGroup != 1 {
		t.Fatalf("task = %+v", task)
	}
	recorder = httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/polls/777/refresh", strings.NewReader("")))
	if recorder.Code != http.StatusNotFound {
		t.Fatalf("missing poll refresh status = %d, want 404", recorder.Code)
	}
}

func TestPersistTableIngestsPollEvents(t *testing.T) {
	state, db := newPollTestState(t, 1)
	batch := &table.LSTable{
		LSAddPollForThread: []*table.LSAddPollForThread{{
			PollID: 500, ThreadKey: 42, LastUpdateMessageID: "msg-1", LastUpdateMessageTimestampMS: 1000,
		}},
		LSAddPollOption: []*table.LSAddPollOption{
			{OptionID: 10, PollID: 500, OptionText: "Pizza", SortKeyCreationTimestamp: 1},
			{OptionID: 20, PollID: 500, OptionText: "Sushi", SortKeyCreationTimestamp: 2},
		},
		LSAddPollVoteV2: []*table.LSAddPollVote{
			{OptionID: 10, PollID: 500, ContactID: 8, TimestampMS: 1100, VoteCount: 3, MessageID: "msg-1", ThreadKey: 42},
			{OptionID: 10, PollID: 500, ContactID: 7, TimestampMS: 1101, VoteCount: 3, MessageID: "msg-1", ThreadKey: 42},
		},
		LSUpdatePollAdminMessageSummary: []*table.LSUpdatePollAdminMessageSummary{{
			PollID: 500, ThreadKey: 42, MessageID: "msg-1", TimestampMS: 1200, MessageText: "Lunch?",
		}},
	}
	if err := persistTable(context.Background(), db, batch, state.events); err != nil {
		t.Fatalf("persist poll batch: %v", err)
	}
	var question string
	if err := db.QueryRow(`SELECT question FROM polls WHERE poll_id=500`).Scan(&question); err != nil {
		t.Fatal(err)
	}
	if question != "Lunch?" {
		t.Fatalf("question = %q, want Lunch?", question)
	}
	var count int
	if err := db.QueryRow(`SELECT COUNT(*) FROM poll_options WHERE poll_id=500`).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 2 {
		t.Fatalf("options = %d, want 2", count)
	}
	if err := db.QueryRow(`SELECT COUNT(*) FROM poll_votes WHERE poll_id=500`).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 2 {
		t.Fatalf("votes = %d, want 2", count)
	}
	// An admin summary without text must not blank the stored question.
	blank := &table.LSTable{LSUpdatePollAdminMessageSummary: []*table.LSUpdatePollAdminMessageSummary{{
		PollID: 500, ThreadKey: 42, MessageID: "msg-1", TimestampMS: 1300, MessageText: "",
	}}}
	if err := persistTable(context.Background(), db, blank, state.events); err != nil {
		t.Fatalf("persist blank summary: %v", err)
	}
	if err := db.QueryRow(`SELECT question FROM polls WHERE poll_id=500`).Scan(&question); err != nil {
		t.Fatal(err)
	}
	if question != "Lunch?" {
		t.Fatalf("question after blank summary = %q, want unchanged Lunch?", question)
	}
	// Remove one vote (LSRemovePollVoteV2) and re-persist.
	removal := &table.LSTable{LSRemovePollVoteV2: []*table.LSAddPollVote{{OptionID: 10, PollID: 500, ContactID: 8}}}
	if err := persistTable(context.Background(), db, removal, state.events); err != nil {
		t.Fatalf("persist removal: %v", err)
	}
	if err := db.QueryRow(`SELECT COUNT(*) FROM poll_votes WHERE poll_id=500`).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 1 {
		t.Fatalf("votes after removal = %d, want 1", count)
	}
}

func TestLoadPollsForMessagesPayload(t *testing.T) {
	_, db := newPollTestState(t, 1)
	if _, err := db.Exec(`INSERT INTO polls (poll_id, thread_id, message_id, question) VALUES (500, '42', 'msg-1', 'Lunch?');
		INSERT INTO poll_options (poll_id, option_id, option_text, sort_key) VALUES (500, 10, 'Pizza', 1), (500, 20, 'Sushi', 2);
		INSERT INTO poll_votes (poll_id, option_id, voter_id, vote_count) VALUES (500, 10, 7, 0), (500, 10, 8, 0)`); err != nil {
		t.Fatal(err)
	}
	payloads, err := loadPollsForMessages(context.Background(), db, []string{"msg-1", "msg-2"}, 7)
	if err != nil {
		t.Fatal(err)
	}
	payload, ok := payloads["msg-1"]
	if !ok {
		t.Fatalf("payload missing: %+v", payloads)
	}
	if payload.PollID != 500 || payload.Question != "Lunch?" || len(payload.Options) != 2 {
		t.Fatalf("payload = %+v", payload)
	}
	if payload.Options[0].OptionID != 10 || payload.Options[0].VoteCount != 2 || !payload.Options[0].Voted {
		t.Fatalf("option 10 = %+v, want 2 votes and voted=true for self 7", payload.Options[0])
	}
	if payload.Options[1].Voted || payload.Options[1].VoteCount != 0 {
		t.Fatalf("option 20 = %+v, want no votes", payload.Options[1])
	}
	if _, ok := payloads["msg-2"]; ok {
		t.Fatal("msg-2 must not have a poll payload")
	}
}

func TestPersistTableSkipsPollsWhenTablesMissing(t *testing.T) {
	// Older fixture schemas without the polls tables must keep working.
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
		CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '');
		CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0, send_status INTEGER NOT NULL DEFAULT 0, reply_to_id TEXT NOT NULL DEFAULT '', reply_to_sender_id TEXT NOT NULL DEFAULT '', reply_to_snippet TEXT NOT NULL DEFAULT '');
		CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL);`); err != nil {
		t.Fatal(err)
	}
	batch := &table.LSTable{LSAddPollForThread: []*table.LSAddPollForThread{{PollID: 500, ThreadKey: 42}}}
	if err := persistTable(context.Background(), db, batch); err != nil {
		t.Fatalf("persist without poll tables: %v", err)
	}
}

func TestCreatePollUpstreamFailure(t *testing.T) {
	state, _ := newPollTestState(t, 1)
	state.pollTaskExecutor = &capturePollExecutor{err: sql.ErrNoRows}
	mux := http.NewServeMux()
	registerPollRoutes(mux, state)
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, httptest.NewRequest(http.MethodPost, "/v1/threads/42/polls", strings.NewReader(`{"question":"Q","options":["A","B"]}`)))
	if recorder.Code != http.StatusBadGateway {
		t.Fatalf("status = %d, want 502", recorder.Code)
	}
	var payload map[string]any
	_ = json.Unmarshal(recorder.Body.Bytes(), &payload)
}
