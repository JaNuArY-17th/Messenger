package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/whatsmeow"
	armadillo "go.mau.fi/whatsmeow/proto"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/proto/waMsgApplication"
	waTypes "go.mau.fi/whatsmeow/types"
)

// captureE2EESender records the stanzas sent through the E2EE action path and
// replays configured responses. By default the response ID matches the request
// ID (confirmed => "sent").
type captureE2EESender struct {
	apps       []*waConsumerApplication.ConsumerApplication
	jids       []waTypes.JID
	extraIDs   []string
	err        error
	mismatchID bool
	calls      int
}

func (f *captureE2EESender) SendFBMessage(_ context.Context, to waTypes.JID, message armadillo.RealMessageApplicationSub, _ *waMsgApplication.MessageApplication_Metadata, extra ...whatsmeow.SendRequestExtra) (whatsmeow.SendResponse, error) {
	f.calls++
	f.jids = append(f.jids, to)
	if app, ok := message.(*waConsumerApplication.ConsumerApplication); ok {
		f.apps = append(f.apps, app)
	}
	var id string
	if len(extra) == 1 {
		id = extra[0].ID
		f.extraIDs = append(f.extraIDs, id)
	}
	if f.err != nil {
		return whatsmeow.SendResponse{}, f.err
	}
	respID := id
	if f.mismatchID {
		respID = id + "x"
	}
	return whatsmeow.SendResponse{ID: respID}, nil
}

func newE2EEActionTestState(t *testing.T) (*messengerRuntime, *sql.DB) {
	t.Helper()
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	schema := `
CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', snippet TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, unread INTEGER NOT NULL DEFAULT 0, folder TEXT NOT NULL DEFAULT 'inbox', last_read_at INTEGER NOT NULL DEFAULT 0, is_group INTEGER NOT NULL DEFAULT 0, is_e2ee INTEGER NOT NULL DEFAULT 0);
CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0, send_status INTEGER NOT NULL DEFAULT 0, unsent INTEGER NOT NULL DEFAULT 0, is_edited INTEGER NOT NULL DEFAULT 0);
CREATE TABLE reactions (message_id TEXT NOT NULL, actor_id TEXT NOT NULL, emoji TEXT NOT NULL, count INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(message_id, actor_id));
CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL);`
	if _, err := db.Exec(schema); err != nil {
		t.Fatal(err)
	}
	state := &messengerRuntime{db: db, status: "connected", client: &messagix.Client{}, events: eventstore.New(), userID: 100}
	return state, db
}

func postE2EEAction(t *testing.T, mux *http.ServeMux, method, path, body string) *httptest.ResponseRecorder {
	t.Helper()
	request := httptest.NewRequest(method, path, strings.NewReader(body))
	request.Header.Set("Content-Type", "application/json")
	recorder := httptest.NewRecorder()
	mux.ServeHTTP(recorder, request)
	return recorder
}

func decodeEditPayload(t *testing.T, app *waConsumerApplication.ConsumerApplication) *waConsumerApplication.ConsumerApplication_EditMessage {
	t.Helper()
	edit := app.GetPayload().GetContent().GetEditMessage()
	if edit == nil {
		t.Fatalf("expected EditMessage content, got payload %T", app.GetPayload().GetPayload())
	}
	return edit
}

func assertStanzaIDShape(t *testing.T, id string) {
	t.Helper()
	value, err := strconv.ParseInt(id, 10, 64)
	if err != nil || value <= 0 {
		t.Fatalf("stanza ID %q is not a positive decimal", id)
	}
	// Same derivation as text_send.sendEncrypted / connector makeWAMessageID:
	// the web platform bits (0x1f<<17) are cleared.
	if value&(0x1f<<17) != 0 {
		t.Fatalf("stanza ID %d keeps platform bits set", value)
	}
}

func TestE2EEEditSendsEditStanza(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, is_e2ee) VALUES ('42', 1)`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	sender := &captureE2EESender{}
	state.e2eeActionSenderOverride = sender
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/messages/msg1/edit", `{"threadID":"42","text":"hello edited"}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	var payload map[string]string
	_ = json.Unmarshal(recorder.Body.Bytes(), &payload)
	if payload["state"] != "edited" {
		t.Fatalf("state = %q", payload["state"])
	}
	if sender.calls != 1 {
		t.Fatalf("expected 1 stanza, got %d", sender.calls)
	}
	if got := sender.jids[0].String(); got != "42@msgr" {
		t.Fatalf("chat JID = %q, want 42@msgr", got)
	}
	edit := decodeEditPayload(t, sender.apps[0])
	if got := edit.GetKey().GetRemoteJID(); got != "42@msgr" {
		t.Fatalf("key RemoteJID = %q", got)
	}
	if got := edit.GetKey().GetID(); got != "msg1" {
		t.Fatalf("key ID = %q", got)
	}
	if !edit.GetKey().GetFromMe() {
		t.Fatal("key FromMe = false, want true for own message")
	}
	if edit.GetKey().GetParticipant() != "" {
		t.Fatalf("DM key must not carry Participant, got %q", edit.GetKey().GetParticipant())
	}
	if got := edit.GetMessage().GetText(); got != "hello edited" {
		t.Fatalf("edited text = %q", got)
	}
	if edit.GetTimestampMS() <= 0 {
		t.Fatal("TimestampMS must be set")
	}
	assertStanzaIDShape(t, sender.extraIDs[0])
	var body string
	var isEdited int
	if err := db.QueryRow(`SELECT body, is_edited FROM messages WHERE id='msg1'`).Scan(&body, &isEdited); err != nil {
		t.Fatal(err)
	}
	if body != "hello edited" || isEdited != 1 {
		t.Fatalf("local state not applied: body=%q is_edited=%d", body, isEdited)
	}
}

func TestE2EEEditGroupIncludesSelfParticipant(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, is_e2ee, is_group) VALUES ('77', 1, 1)`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','77','100','hello',1000,1,2)`)
	sender := &captureE2EESender{}
	state.e2eeActionSenderOverride = sender
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/messages/msg1/edit", `{"threadID":"77","text":"edited"}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if got := sender.jids[0].String(); got != "77@g.us" {
		t.Fatalf("chat JID = %q, want 77@g.us", got)
	}
	edit := decodeEditPayload(t, sender.apps[0])
	// Connector messageIDToWAKey (events.go:435): groups carry the sender as
	// Participant; for own messages that is the user's own msgr JID.
	if got := edit.GetKey().GetParticipant(); got != "100@msgr" {
		t.Fatalf("key Participant = %q, want 100@msgr", got)
	}
}

func TestE2EEEditFailedUpstreamKeepsLocal(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, is_e2ee) VALUES ('42', 1)`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	sender := &captureE2EESender{err: whatsmeow.ErrServerReturnedError}
	state.e2eeActionSenderOverride = sender
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/messages/msg1/edit", `{"threadID":"42","text":"edited"}`)
	if recorder.Code != http.StatusBadGateway {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	var body string
	var isEdited int
	_ = db.QueryRow(`SELECT body, is_edited FROM messages WHERE id='msg1'`).Scan(&body, &isEdited)
	if body != "hello" || isEdited != 1-1 {
		t.Fatalf("local state must stay unchanged: body=%q is_edited=%d", body, isEdited)
	}
}

func TestE2EEEditUncertainNotAppliedLocally(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, is_e2ee) VALUES ('42', 1)`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	sender := &captureE2EESender{mismatchID: true}
	state.e2eeActionSenderOverride = sender
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/messages/msg1/edit", `{"threadID":"42","text":"edited"}`)
	if recorder.Code != http.StatusBadGateway {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if !strings.Contains(recorder.Body.String(), "could not be confirmed") {
		t.Fatalf("expected unconfirmed error, got %q", recorder.Body.String())
	}
	var body string
	_ = db.QueryRow(`SELECT body FROM messages WHERE id='msg1'`).Scan(&body)
	if body != "hello" {
		t.Fatalf("uncertain edit must not touch local state: body=%q", body)
	}
}

func TestE2EEEditNoopSkipsStanza(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, is_e2ee) VALUES ('42', 1)`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	sender := &captureE2EESender{}
	state.e2eeActionSenderOverride = sender
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/messages/msg1/edit", `{"threadID":"42","text":"hello"}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	var payload map[string]string
	_ = json.Unmarshal(recorder.Body.Bytes(), &payload)
	if payload["state"] != "noop" || sender.calls != 0 {
		t.Fatalf("expected noop without stanza: state=%q calls=%d", payload["state"], sender.calls)
	}
}

func TestE2EEUnsendEveryoneSendsRevoke(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, is_e2ee) VALUES ('42', 1)`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	sender := &captureE2EESender{}
	state.e2eeActionSenderOverride = sender
	mux := http.NewServeMux()
	registerMessageUnsendRoute(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/messages/msg1/unsend", `{"threadID":"42","scope":"everyone"}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	var payload map[string]string
	_ = json.Unmarshal(recorder.Body.Bytes(), &payload)
	if payload["state"] != "unsent" {
		t.Fatalf("state = %q", payload["state"])
	}
	if sender.calls != 1 {
		t.Fatalf("expected 1 stanza, got %d", sender.calls)
	}
	if got := sender.jids[0].String(); got != "42@msgr" {
		t.Fatalf("chat JID = %q", got)
	}
	// Revoke travels as application data (connector wrapRevoke, handlematrix.go:294).
	revoke := sender.apps[0].GetPayload().GetApplicationData().GetRevoke()
	if revoke == nil {
		t.Fatalf("expected Revoke application data, got %T", sender.apps[0].GetPayload().GetPayload())
	}
	if got := revoke.GetKey().GetRemoteJID(); got != "42@msgr" {
		t.Fatalf("key RemoteJID = %q", got)
	}
	if got := revoke.GetKey().GetID(); got != "msg1" {
		t.Fatalf("key ID = %q", got)
	}
	if !revoke.GetKey().GetFromMe() {
		t.Fatal("key FromMe = false, want true")
	}
	assertStanzaIDShape(t, sender.extraIDs[0])
	var unsent int
	var body string
	_ = db.QueryRow(`SELECT unsent, body FROM messages WHERE id='msg1'`).Scan(&unsent, &body)
	if unsent != 1 || body != "" {
		t.Fatalf("local unsend not applied: unsent=%d body=%q", unsent, body)
	}
}

func TestE2EEUnsendEveryoneIncomingForbidden(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, is_e2ee) VALUES ('42', 1)`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','200','hello',1000,0,2)`)
	sender := &captureE2EESender{}
	state.e2eeActionSenderOverride = sender
	mux := http.NewServeMux()
	registerMessageUnsendRoute(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/messages/msg1/unsend", `{"threadID":"42","scope":"everyone"}`)
	if recorder.Code != http.StatusForbidden {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if sender.calls != 0 {
		t.Fatalf("expected no stanza for incoming message, got %d", sender.calls)
	}
}

func TestE2EEUnsendMeIsLocalOnly(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, is_e2ee) VALUES ('42', 1)`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','200','hello',1000,0,2)`)
	sender := &captureE2EESender{}
	state.e2eeActionSenderOverride = sender
	mux := http.NewServeMux()
	registerMessageUnsendRoute(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/messages/msg1/unsend", `{"threadID":"42","scope":"me"}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	var payload map[string]string
	_ = json.Unmarshal(recorder.Body.Bytes(), &payload)
	if payload["state"] != "removed_locally" {
		t.Fatalf("state = %q, want removed_locally", payload["state"])
	}
	if sender.calls != 0 {
		t.Fatalf("me-only removal must not send a stanza, got %d", sender.calls)
	}
	var unsent int
	_ = db.QueryRow(`SELECT unsent FROM messages WHERE id='msg1'`).Scan(&unsent)
	if unsent != 1 {
		t.Fatalf("local removal not applied: unsent=%d", unsent)
	}
}

func TestE2EEUnsendFailedUpstreamKeepsLocal(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, is_e2ee) VALUES ('42', 1)`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	sender := &captureE2EESender{err: context.DeadlineExceeded}
	state.e2eeActionSenderOverride = sender
	mux := http.NewServeMux()
	registerMessageUnsendRoute(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/messages/msg1/unsend", `{"threadID":"42","scope":"everyone"}`)
	if recorder.Code != http.StatusBadGateway {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	var unsent int
	_ = db.QueryRow(`SELECT unsent FROM messages WHERE id='msg1'`).Scan(&unsent)
	if unsent != 0 {
		t.Fatalf("uncertain/failed unsend must not touch local state: unsent=%d", unsent)
	}
}

func TestE2EEReactionSendsStanzaAndMirrors(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, is_e2ee) VALUES ('42', 1)`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	sender := &captureE2EESender{}
	state.e2eeActionSenderOverride = sender
	mux := http.NewServeMux()
	registerReactionRoutes(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/reactions", `{"threadID":"42","messageID":"msg1","emoji":"🔥"}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if sender.calls != 1 {
		t.Fatalf("expected 1 stanza, got %d", sender.calls)
	}
	if got := sender.jids[0].String(); got != "42@msgr" {
		t.Fatalf("chat JID = %q", got)
	}
	reaction := sender.apps[0].GetPayload().GetContent().GetReactionMessage()
	if reaction == nil {
		t.Fatalf("expected ReactionMessage content, got %T", sender.apps[0].GetPayload().GetPayload())
	}
	if got := reaction.GetText(); got != "🔥" {
		t.Fatalf("reaction text = %q", got)
	}
	if got := reaction.GetKey().GetID(); got != "msg1" {
		t.Fatalf("key ID = %q", got)
	}
	if !reaction.GetKey().GetFromMe() {
		t.Fatal("key FromMe = false, want true for own message")
	}
	if reaction.GetSenderTimestampMS() <= 0 {
		t.Fatal("SenderTimestampMS must be set")
	}
	var emoji string
	var count int
	if err := db.QueryRow(`SELECT emoji, count FROM reactions WHERE message_id='msg1' AND actor_id='100'`).Scan(&emoji, &count); err != nil {
		t.Fatalf("local reaction not mirrored: %v", err)
	}
	if emoji != "🔥" || count != 1 {
		t.Fatalf("local reaction = %q/%d", emoji, count)
	}

	// Empty emoji removes the reaction (connector HandleMatrixReactionRemove).
	recorder = postE2EEAction(t, mux, http.MethodPost, "/v1/reactions", `{"threadID":"42","messageID":"msg1","emoji":""}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("remove status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	removal := sender.apps[1].GetPayload().GetContent().GetReactionMessage()
	if removal == nil || removal.GetText() != "" {
		t.Fatalf("expected empty-text removal stanza, got %+v", removal)
	}
	var remaining int
	_ = db.QueryRow(`SELECT COUNT(*) FROM reactions WHERE message_id='msg1'`).Scan(&remaining)
	if remaining != 0 {
		t.Fatalf("local reaction not removed: %d rows", remaining)
	}
}

func TestE2EEReactionOnIncomingMessageKey(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, is_e2ee, is_group) VALUES ('77', 1, 1)`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','77','200','hello',1000,0,2)`)
	sender := &captureE2EESender{}
	state.e2eeActionSenderOverride = sender
	mux := http.NewServeMux()
	registerReactionRoutes(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/reactions", `{"threadID":"77","messageID":"msg1","emoji":"👍"}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if got := sender.jids[0].String(); got != "77@g.us" {
		t.Fatalf("chat JID = %q", got)
	}
	reaction := sender.apps[0].GetPayload().GetContent().GetReactionMessage()
	if reaction == nil {
		t.Fatal("expected ReactionMessage content")
	}
	if reaction.GetKey().GetFromMe() {
		t.Fatal("key FromMe must be false for someone else's message")
	}
	if got := reaction.GetKey().GetParticipant(); got != "200@msgr" {
		t.Fatalf("group key Participant = %q, want 200@msgr", got)
	}
}

func TestE2EEReactionRequiresE2EESender(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, is_e2ee) VALUES ('42', 1)`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	mux := http.NewServeMux()
	registerReactionRoutes(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/reactions", `{"threadID":"42","messageID":"msg1","emoji":"🔥"}`)
	if recorder.Code != http.StatusServiceUnavailable {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	var rows int
	_ = db.QueryRow(`SELECT COUNT(*) FROM reactions`).Scan(&rows)
	if rows != 0 {
		t.Fatalf("no reaction state expected without sender, got %d rows", rows)
	}
}

func TestE2EEQuickReactionUsesNewestMessage(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, is_e2ee) VALUES ('42', 1)`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES
		('old','42','200','older',900,0,2),
		('new','42','100','newer',1100,1,2)`)
	sender := &captureE2EESender{}
	state.e2eeActionSenderOverride = sender
	mux := http.NewServeMux()
	registerReactionRoutes(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/threads/42/quick-reaction", ``)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if sender.calls != 1 {
		t.Fatalf("expected 1 stanza, got %d", sender.calls)
	}
	reaction := sender.apps[0].GetPayload().GetContent().GetReactionMessage()
	if reaction == nil {
		t.Fatal("expected ReactionMessage content")
	}
	if got := reaction.GetKey().GetID(); got != "new" {
		t.Fatalf("quick reaction targeted %q, want newest message", got)
	}
	if got := reaction.GetText(); got != "👍" {
		t.Fatalf("quick reaction emoji = %q", got)
	}
}

func TestHybridMappingThreadRoutesToE2EE(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	if _, err := db.Exec(`CREATE TABLE hybrid_thread_mappings (fb_thread_key TEXT PRIMARY KEY, wa_thread_jid TEXT NOT NULL, thread_type INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL DEFAULT 0)`); err != nil {
		t.Fatal(err)
	}
	// Thread is not flagged is_e2ee but has a hybrid WA mapping — the same
	// predicate the text-send route uses (main.go POST /v1/messages).
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('55')`)
	_, _ = db.Exec(`INSERT INTO hybrid_thread_mappings (fb_thread_key, wa_thread_jid) VALUES ('999', '55')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','55','100','hello',1000,1,2)`)
	sender := &captureE2EESender{}
	state.e2eeActionSenderOverride = sender
	lightspeed := &captureEditExecutor{}
	state.editTaskExecutor = lightspeed
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/messages/msg1/edit", `{"threadID":"55","text":"edited"}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if sender.calls != 1 || len(lightspeed.tasks) != 0 {
		t.Fatalf("expected E2EE stanza only: e2ee=%d lightspeed=%d", sender.calls, len(lightspeed.tasks))
	}
	if got := sender.jids[0].String(); got != "55@msgr" {
		t.Fatalf("chat JID = %q", got)
	}
}

func TestNonE2EEThreadStillUsesLightspeedTasks(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	if _, err := db.Exec(`CREATE TABLE hybrid_thread_mappings (fb_thread_key TEXT PRIMARY KEY, wa_thread_jid TEXT NOT NULL, thread_type INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL DEFAULT 0)`); err != nil {
		t.Fatal(err)
	}
	// Hybrid table present but no mapping for this thread and is_e2ee unset =>
	// the Lightspeed path must remain in control (no behavior regression).
	_, _ = db.Exec(`INSERT INTO threads (id) VALUES ('42')`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	sender := &captureE2EESender{}
	state.e2eeActionSenderOverride = sender
	lightspeed := &captureEditExecutor{}
	state.editTaskExecutor = lightspeed
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/messages/msg1/edit", `{"threadID":"42","text":"edited"}`)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if len(lightspeed.tasks) != 1 || sender.calls != 0 {
		t.Fatalf("expected Lightspeed task only: lightspeed=%d e2ee=%d", len(lightspeed.tasks), sender.calls)
	}
}

func TestE2EEEditIncomingForbidden(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, is_e2ee) VALUES ('42', 1)`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','200','hello',1000,0,2)`)
	sender := &captureE2EESender{}
	state.e2eeActionSenderOverride = sender
	mux := http.NewServeMux()
	registerMessageEditRoute(mux, state)

	recorder := postE2EEAction(t, mux, http.MethodPost, "/v1/messages/msg1/edit", `{"threadID":"42","text":"edited"}`)
	if recorder.Code != http.StatusForbidden {
		t.Fatalf("status = %d body=%q", recorder.Code, recorder.Body.String())
	}
	if sender.calls != 0 {
		t.Fatalf("expected no stanza for incoming message, got %d", sender.calls)
	}
}

// Guard: the shared context loader must not confuse a message in a non-E2EE
// thread with an encrypted one when the hybrid table is absent (old schemas).
func TestLoadMessageActionContextWithoutHybridTable(t *testing.T) {
	state, db := newE2EEActionTestState(t)
	_, _ = db.Exec(`INSERT INTO threads (id, is_e2ee) VALUES ('42', 1)`)
	_, _ = db.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing, send_status) VALUES ('msg1','42','100','hello',1000,1,2)`)
	ctx := context.Background()
	msgCtx, err := loadMessageActionContext(ctx, state.db, "msg1")
	if err != nil {
		t.Fatal(err)
	}
	if !msgCtx.encrypted || msgCtx.threadID != "42" || !msgCtx.outgoing {
		t.Fatalf("unexpected context: %+v", msgCtx)
	}
	if _, err := loadMessageActionContext(ctx, state.db, "missing"); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("expected ErrNoRows, got %v", err)
	}
}
