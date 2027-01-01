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

func TestGetContactsRouteReturnsContactsAndGroupsExcludingSelf(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatalf("open sqlite: %v", err)
	}
	defer db.Close()

	ctx := context.Background()
	if err := schema.EnsureBaseSchema(db); err != nil {
		t.Fatalf("ensure base schema: %v", err)
	}
	if err := schema.MigrateDatabaseSchema(ctx, db); err != nil {
		t.Fatalf("migrate schema: %v", err)
	}

	stmts := []string{
		`INSERT INTO contacts (id, name, avatar_url) VALUES ('999', 'Self User', 'https://example.com/self.jpg')`,
		`INSERT INTO contacts (id, name, avatar_url) VALUES ('101', 'Binh Nguyen', 'https://example.com/binh.jpg')`,
		`INSERT INTO contacts (id, name, avatar_url) VALUES ('102', 'An Tran', '')`,
		`INSERT INTO contacts (id, name, avatar_url) VALUES ('103', '   ', '')`,
		`INSERT INTO threads (id, title, avatar_url, is_group, updated_at) VALUES ('101', 'Binh Nguyen', '', 0, 1700000000123)`,
		`INSERT INTO threads (id, title, avatar_url, is_group, updated_at) VALUES ('201', 'Nhóm Thân Thiết', 'https://example.com/g1.jpg', 1, 1700000000500)`,
		`INSERT INTO thread_participants (thread_id, contact_id, nickname) VALUES ('201', '999', '')`,
		`INSERT INTO thread_participants (thread_id, contact_id, nickname) VALUES ('201', '101', '')`,
		`INSERT INTO thread_participants (thread_id, contact_id, nickname) VALUES ('201', '102', '')`,
		`INSERT INTO threads (id, title, avatar_url, is_group, updated_at) VALUES ('202', '', '', 1, 1700000000200)`,
		`INSERT INTO thread_participants (thread_id, contact_id, nickname) VALUES ('202', '101', '')`,
		`INSERT INTO thread_participants (thread_id, contact_id, nickname) VALUES ('202', '102', '')`,
	}
	for _, stmt := range stmts {
		if _, execErr := db.ExecContext(ctx, stmt); execErr != nil {
			t.Fatalf("exec %q: %v", stmt, execErr)
		}
	}

	state := &messengerRuntime{db: db, userID: 999}
	mux := http.NewServeMux()
	registerContactsRoute(mux, state, db)

	req := httptest.NewRequest(http.MethodGet, "/v1/contacts", nil)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200: %s", rec.Code, rec.Body.String())
	}

	var resp messengerContactsDirectory
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode response: %v", err)
	}

	if len(resp.Contacts) != 2 {
		t.Fatalf("contacts count = %d, want 2 (%+v)", len(resp.Contacts), resp.Contacts)
	}
	if resp.Contacts[0].ID != "102" || resp.Contacts[0].HasThread {
		t.Fatalf("first contact = %+v, want ID 102 with HasThread=false", resp.Contacts[0])
	}
	if resp.Contacts[1].ID != "101" || !resp.Contacts[1].HasThread || resp.Contacts[1].LastActivityMs != 1700000000123 {
		t.Fatalf("second contact = %+v, want ID 101 with HasThread=true", resp.Contacts[1])
	}

	if len(resp.Groups) != 2 {
		t.Fatalf("groups count = %d, want 2 (%+v)", len(resp.Groups), resp.Groups)
	}
	if resp.Groups[0].ID != "201" || resp.Groups[0].Title != "Nhóm Thân Thiết" || resp.Groups[0].MemberCount != 3 {
		t.Fatalf("first group = %+v, want 201 with MemberCount=3", resp.Groups[0])
	}
	if resp.Groups[1].ID != "202" || resp.Groups[1].Title != "Binh Nguyen, An Tran" || resp.Groups[1].MemberCount != 2 {
		t.Fatalf("second group = %+v, want fallback title from participants", resp.Groups[1])
	}
}
