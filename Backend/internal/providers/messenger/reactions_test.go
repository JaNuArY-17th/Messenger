package messenger

import (
	"net/http"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
)

// TestLightspeedReactionStillUsesTask is the regression guard for extracting
// the reaction routes out of main.go: non-E2EE threads must keep the
// socket.SendReactionTask path and never touch the E2EE stanza sender.
func TestLightspeedReactionStillUsesTask(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	executor := &captureEditExecutor{}
	state.reactionTaskExecutor = executor
	e2ee := &captureE2EESender{}
	state.e2eeActionSenderOverride = e2ee
	mux := http.NewServeMux()
	registerReactionRoutes(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/reactions", `{"threadID":"42","messageID":"msg1","emoji":"🔥"}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if len(executor.tasks) != 1 {
		t.Fatalf("expected 1 Lightspeed task, got %d", len(executor.tasks))
	}
	if e2ee.calls != 0 {
		t.Fatalf("expected no E2EE stanza, got %d", e2ee.calls)
	}
	task, ok := executor.tasks[0].(*socket.SendReactionTask)
	if !ok {
		t.Fatalf("task type = %T, want *socket.SendReactionTask", executor.tasks[0])
	}
	if task.ThreadKey != 42 || task.MessageID != "msg1" || task.Reaction != "🔥" || task.ActorID != 100 || task.TimestampMs != 1000 {
		t.Fatalf("unexpected task payload: %+v", task)
	}
}

// TestQuickReactionLightspeedRegression covers the quick-reaction route's
// Lightspeed branch after the extraction (newest message selection + task).
func TestQuickReactionLightspeedRegression(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES
		('old','42','200','older',900,0,2),
		('new','42','100','newer',1100,1,2)`)
	executor := &captureEditExecutor{}
	state.reactionTaskExecutor = executor
	e2ee := &captureE2EESender{}
	state.e2eeActionSenderOverride = e2ee
	mux := http.NewServeMux()
	registerReactionRoutes(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/threads/42/quick-reaction", ``)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if len(executor.tasks) != 1 || e2ee.calls != 0 {
		t.Fatalf("expected Lightspeed task only: tasks=%d e2ee=%d", len(executor.tasks), e2ee.calls)
	}
	task, ok := executor.tasks[0].(*socket.SendReactionTask)
	if !ok {
		t.Fatalf("task type = %T", executor.tasks[0])
	}
	if task.MessageID != "new" || task.Reaction != "👍" {
		t.Fatalf("unexpected quick reaction payload: %+v", task)
	}
}

// TestLightspeedReactionRemoveSendsEmptyReaction covers the removal path on
// non-E2EE threads: an empty emoji must go upstream as SendReactionTask with
// Reaction "" — the same payload the connector uses for reaction removal
// (HandleMatrixReactionRemove FB branch, handlematrix.go:355-380) — and must
// never touch the E2EE stanza sender. Local convergence happens via
// persistTable (task response tables) plus the realtime sync echo, mirroring
// the add path (which also relies on the response, not an explicit mirror).
func TestLightspeedReactionRemoveSendsEmptyReaction(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	// Pre-existing reaction by self (actor 100) that the removal targets.
	_, _ = db.Exec(`INSERT INTO reactions (message_id, actor_id, emoji, count) VALUES ('msg1','100','🔥',1)`)
	executor := &captureEditExecutor{}
	state.reactionTaskExecutor = executor
	e2ee := &captureE2EESender{}
	state.e2eeActionSenderOverride = e2ee
	mux := http.NewServeMux()
	registerReactionRoutes(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/reactions", `{"threadID":"42","messageID":"msg1","emoji":""}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if len(executor.tasks) != 1 {
		t.Fatalf("expected 1 Lightspeed task, got %d", len(executor.tasks))
	}
	if e2ee.calls != 0 {
		t.Fatalf("expected no E2EE stanza, got %d", e2ee.calls)
	}
	task, ok := executor.tasks[0].(*socket.SendReactionTask)
	if !ok {
		t.Fatalf("task type = %T, want *socket.SendReactionTask", executor.tasks[0])
	}
	if task.Reaction != "" {
		t.Fatalf("removal task Reaction = %q, want empty string", task.Reaction)
	}
	if task.ThreadKey != 42 || task.MessageID != "msg1" || task.ActorID != 100 || task.TimestampMs != 1000 {
		t.Fatalf("unexpected task payload: %+v", task)
	}
}
