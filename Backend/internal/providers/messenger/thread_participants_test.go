//go:build sqlite_fts5

package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"net/http"
	"net/http/httptest"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	_ "modernc.org/sqlite"
)

// newParticipantsTestDB bootstraps the production schema (base + migrations)
// with a self account and one group thread (key 101).
func newParticipantsTestDB(t *testing.T) *sql.DB {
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
	if _, err := db.Exec(`INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '7'); INSERT INTO threads (id, title, is_group) VALUES ('101', 'Group', 1), ('102', 'One to one', 0)`); err != nil {
		t.Fatal(err)
	}
	return db
}

func getThreadParticipants(t *testing.T, state *messengerRuntime, threadID string) (*httptest.ResponseRecorder, map[string]any) {
	t.Helper()
	mux := http.NewServeMux()
	registerThreadParticipantsRoute(mux, state)
	request := httptest.NewRequest(http.MethodGet, "/v1/threads/"+threadID+"/participants", nil)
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

func TestParticipantSyncEventsRemoveAndFlagAdmin(t *testing.T) {
	db := newParticipantsTestDB(t)
	ctx := context.Background()

	// Batch 1: two members join (self 7 without nickname, contact 8 with one).
	batch := &table.LSTable{
		LSAddParticipantIdToGroupThread: []*table.LSAddParticipantIdToGroupThread{
			{ThreadKey: 101, ContactId: 7},
			{ThreadKey: 101, ContactId: 8, Nickname: "B"},
		},
		LSVerifyContactRowExists: []*table.LSVerifyContactRowExists{
			{ContactId: 8, Name: "Betty"},
		},
	}
	if err := persistTable(ctx, db, batch); err != nil {
		t.Fatalf("persist add batch: %v", err)
	}
	var count int
	if err := db.QueryRow(`SELECT COUNT(*) FROM thread_participants WHERE thread_id='101'`).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 2 {
		t.Fatalf("participants after add = %d, want 2", count)
	}
	var selfAdmin sql.NullInt64
	if err := db.QueryRow(`SELECT is_admin FROM thread_participants WHERE thread_id='101' AND contact_id='7'`).Scan(&selfAdmin); err != nil {
		t.Fatal(err)
	}
	if selfAdmin.Valid {
		t.Fatalf("new member admin status = %v, want NULL (unreported)", selfAdmin.Int64)
	}

	// Batch 2: admin flag for member 8, a status event for an unknown contact
	// (must not create a phantom member), and self departure (row removed,
	// thread kept — the app does not delete threads on leave without UAT).
	batch = &table.LSTable{
		LSUpdateThreadParticipantAdminStatus: []*table.LSUpdateThreadParticipantAdminStatus{
			{ThreadKey: 101, ContactId: 8, IsAdmin: true},
			{ThreadKey: 101, ContactId: 999, IsAdmin: true},
		},
		LSRemoveParticipantFromThread: []*table.LSRemoveParticipantFromThread{
			{ThreadKey: 101, ParticipantId: 7},
		},
	}
	if err := persistTable(ctx, db, batch); err != nil {
		t.Fatalf("persist update/remove batch: %v", err)
	}
	var isAdmin int
	if err := db.QueryRow(`SELECT is_admin FROM thread_participants WHERE thread_id='101' AND contact_id='8'`).Scan(&isAdmin); err != nil {
		t.Fatal(err)
	}
	if isAdmin != 1 {
		t.Fatalf("member 8 admin status = %d, want 1", isAdmin)
	}
	if err := db.QueryRow(`SELECT COUNT(*) FROM thread_participants WHERE thread_id='101' AND contact_id='999'`).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 0 {
		t.Fatal("admin status event created a phantom member")
	}
	if err := db.QueryRow(`SELECT COUNT(*) FROM thread_participants WHERE thread_id='101' AND contact_id='7'`).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 0 {
		t.Fatal("departure event did not remove self participant row")
	}
	var threadTitle string
	if err := db.QueryRow(`SELECT title FROM threads WHERE id='101'`).Scan(&threadTitle); err != nil {
		t.Fatal(err)
	}
	if threadTitle != "Group" {
		t.Fatalf("thread title = %q, want the thread itself preserved", threadTitle)
	}

	// Batch 3: remove-all clears the remaining members.
	batch = &table.LSTable{
		LSRemoveAllParticipantsForThread: []*table.LSRemoveAllParticipantsForThread{
			{ThreadKey: 101},
		},
	}
	if err := persistTable(ctx, db, batch); err != nil {
		t.Fatalf("persist remove-all batch: %v", err)
	}
	if err := db.QueryRow(`SELECT COUNT(*) FROM thread_participants WHERE thread_id='101'`).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 0 {
		t.Fatalf("participants after remove-all = %d, want 0", count)
	}
}

func TestParticipantSyncEventsIgnoreLegacySchemaWithoutAdminColumn(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	// Legacy layout: thread_participants without the is_admin column and no
	// polls tables — persistence must not fail on old schemas.
	if _, err := db.Exec(`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL); CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT ''); CREATE TABLE thread_participants (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '', PRIMARY KEY(thread_id, contact_id)); CREATE TABLE sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL); INSERT INTO threads (id, title) VALUES ('101', 'Group')`); err != nil {
		t.Fatal(err)
	}
	batch := &table.LSTable{
		LSAddParticipantIdToGroupThread: []*table.LSAddParticipantIdToGroupThread{
			{ThreadKey: 101, ContactId: 8},
		},
		LSUpdateThreadParticipantAdminStatus: []*table.LSUpdateThreadParticipantAdminStatus{
			{ThreadKey: 101, ContactId: 8, IsAdmin: true},
		},
	}
	if err := persistTable(context.Background(), db, batch); err != nil {
		t.Fatalf("persist on legacy schema: %v", err)
	}
	// Removal still applies on legacy schemas (no is_admin dependency).
	batch = &table.LSTable{
		LSRemoveParticipantFromThread: []*table.LSRemoveParticipantFromThread{
			{ThreadKey: 101, ParticipantId: 8},
		},
	}
	if err := persistTable(context.Background(), db, batch); err != nil {
		t.Fatalf("persist removal on legacy schema: %v", err)
	}
	var count int
	if err := db.QueryRow(`SELECT COUNT(*) FROM thread_participants WHERE thread_id='101'`).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 0 {
		t.Fatalf("participants after removal = %d, want 0", count)
	}
}

func TestThreadParticipantsRouteReturnsLocalMembers(t *testing.T) {
	db := newParticipantsTestDB(t)
	if _, err := db.Exec(`INSERT INTO contacts (id, name, avatar_url) VALUES ('7', 'Self', ''), ('8', 'Betty', 'https://example.invalid/b.png');
		INSERT INTO thread_participants (thread_id, contact_id, nickname, is_admin) VALUES ('101', '7', '', 1), ('101', '8', 'B', 0), ('101', '9', '', NULL)`); err != nil {
		t.Fatal(err)
	}
	state := &messengerRuntime{db: db, status: "connected"}
	response, body := getThreadParticipants(t, state, "101")
	if response.Code != http.StatusOK {
		t.Fatalf("status = %d: %s", response.Code, response.Body.String())
	}
	if body["threadID"] != "101" {
		t.Errorf("threadID = %v, want 101", body["threadID"])
	}
	participants, ok := body["participants"].([]any)
	if !ok || len(participants) != 3 {
		t.Fatalf("participants = %v, want 3 entries", body["participants"])
	}
	byID := map[string]map[string]any{}
	for _, entry := range participants {
		row := entry.(map[string]any)
		byID[row["contactID"].(string)] = row
	}
	self, ok := byID["7"]
	if !ok {
		t.Fatal("self participant missing")
	}
	if self["name"] != "Self" || self["isSelf"] != true {
		t.Errorf("self row = %v, want name Self and isSelf true", self)
	}
	if admin, ok := self["isAdmin"].(bool); !ok || !admin {
		t.Errorf("self isAdmin = %v, want true", self["isAdmin"])
	}
	betty, ok := byID["8"]
	if !ok {
		t.Fatal("member 8 missing")
	}
	if betty["profileName"] != "Betty" || betty["name"] != "B" || betty["nickname"] != "B" {
		t.Errorf("member 8 name/nickname = %v/%v, want B/B (nickname wins)", betty["name"], betty["nickname"])
	}
	if betty["avatarURL"] != "https://example.invalid/b.png" {
		t.Errorf("member 8 avatar = %v", betty["avatarURL"])
	}
	if admin, ok := betty["isAdmin"].(bool); !ok || admin {
		t.Errorf("member 8 isAdmin = %v, want false", betty["isAdmin"])
	}
	unknown, ok := byID["9"]
	if !ok {
		t.Fatal("member 9 missing")
	}
	if unknown["isAdmin"] != nil {
		t.Errorf("member 9 isAdmin = %v, want JSON null (unreported)", unknown["isAdmin"])
	}
	if unknown["name"] != "" {
		t.Errorf("member 9 name = %v, want empty (no contact row)", unknown["name"])
	}
}

func TestThreadParticipantsRouteGatesAndLegacySchema(t *testing.T) {
	db := newParticipantsTestDB(t)
	state := &messengerRuntime{db: db, status: "connected"}

	if response, _ := getThreadParticipants(t, state, "nope"); response.Code != http.StatusNotFound {
		t.Fatalf("unknown thread status = %d, want 404", response.Code)
	}
	if response, _ := getThreadParticipants(t, state, "102"); response.Code != http.StatusUnprocessableEntity {
		t.Fatalf("one-to-one thread status = %d, want 422", response.Code)
	}

	// Legacy schema without is_admin: route must still serve (all isAdmin null).
	legacy, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = legacy.Close() })
	if _, err := legacy.Exec(`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL, is_group INTEGER NOT NULL DEFAULT 0); CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT ''); CREATE TABLE thread_participants (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '', PRIMARY KEY(thread_id, contact_id)); INSERT INTO threads (id, title, is_group) VALUES ('101', 'Group', 1); INSERT INTO thread_participants (thread_id, contact_id) VALUES ('101', '8')`); err != nil {
		t.Fatal(err)
	}
	legacyState := &messengerRuntime{db: legacy, status: "connected"}
	response, body := getThreadParticipants(t, legacyState, "101")
	if response.Code != http.StatusOK {
		t.Fatalf("legacy status = %d: %s", response.Code, response.Body.String())
	}
	participants := body["participants"].([]any)
	row := participants[0].(map[string]any)
	if row["isAdmin"] != nil {
		t.Errorf("legacy isAdmin = %v, want JSON null", row["isAdmin"])
	}
}
