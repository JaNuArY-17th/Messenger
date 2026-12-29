//go:build sqlite_fts5

package search

import (
	"database/sql"
	"testing"

	_ "github.com/mutecomm/go-sqlcipher/v4"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
)

func TestThreadSearchAfterMigration(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	if err := schema.EnsureBaseSchema(db); err != nil {
		t.Fatal(err)
	}
	if err := schema.MigrateDatabaseSchema(t.Context(), db); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`
        INSERT INTO threads(id, title) VALUES ('t1',''), ('t2','Alice');
        INSERT INTO contacts(id, name) VALUES ('fb1','Thanh Thủy');
        INSERT INTO hybrid_thread_mappings(fb_thread_key, wa_thread_jid, updated_at) VALUES ('fb1','t1',1);
        INSERT INTO messages(id, thread_id, sender_id, body, timestamp, unsent) VALUES
            ('m1','t1','u','needle',1,0), ('m2','t2','u','needle',2,1);
    `); err != nil {
		t.Fatal(err)
	}

	store := NewStore(db)
	for _, q := range []string{"Th", "needle", "%", "_"} {
		rows, err := store.SearchThreads(t.Context(), q)
		if err != nil {
			t.Fatal(err)
		}
		if q == "%" || q == "_" {
			if len(rows) != 0 {
				t.Errorf("literal %q matched %v", q, rows)
			}
			continue
		}
		if len(rows) != 1 || rows[0]["threadID"] != "t1" || rows[0]["title"] != "Thanh Thủy" {
			t.Errorf("search %q returned %v, want only t1 with mapped contact name", q, rows)
		}
	}
}

func TestThreadSearchDeduplicatesMatchingAliases(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	if err := schema.EnsureBaseSchema(db); err != nil {
		t.Fatal(err)
	}
	if err := schema.MigrateDatabaseSchema(t.Context(), db); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`
  INSERT INTO threads(id,title,snippet,updated_at) VALUES ('t1','','hello',100);
  INSERT INTO contacts(id,name,avatar_url) VALUES ('old','Alpha','a'),('b','Beta','b'),('c','Charlie','c');
  INSERT INTO hybrid_thread_mappings(fb_thread_key,wa_thread_jid,updated_at)
    VALUES ('old','t1',1),('c','t1',2),('b','t1',2);
  INSERT INTO messages(id,thread_id,sender_id,body,timestamp) VALUES ('m1','t1','u','needle',1);
 `); err != nil {
		t.Fatal(err)
	}
	store := NewStore(db)
	for _, tc := range []struct{ query, title, avatar string }{
		{"he", "Beta", "b"}, {"needle", "Beta", "b"}, {"Al", "Alpha", "a"}, {"Charl", "Charlie", "c"},
	} {
		got, err := store.SearchThreads(t.Context(), tc.query)
		if err != nil {
			t.Fatal(err)
		}
		if len(got) != 1 || got[0]["threadID"] != "t1" || got[0]["title"] != tc.title || got[0]["avatarURL"] != tc.avatar {
			t.Errorf("search %q: got %v, want only t1 with %s (%s)", tc.query, got, tc.title, tc.avatar)
		}
	}
	if _, err := db.Exec(`WITH RECURSIVE seq(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM seq WHERE x<29)
 INSERT INTO threads(id,title,updated_at) SELECT 'other'||x,'hello',x FROM seq`); err != nil {
		t.Fatal(err)
	}
	got, err := store.SearchThreads(t.Context(), "he")
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 30 || got[29]["threadID"] != "other1" {
		t.Errorf("expected 30 distinct threads through other1, got %d rows", len(got))
	}
}
