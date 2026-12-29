//go:build sqlite_fts5

package messenger

import (
	"database/sql"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/securehistory"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
)

func TestHistoryReplaySkipsUnchangedRows(t *testing.T) {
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
	if _, err := db.Exec(`INSERT INTO backend_meta(key,value) VALUES('messenger_user_id','200');
 INSERT INTO threads(id,title,is_e2ee) VALUES('9001','Test',1);
 CREATE TABLE updates(id TEXT);
 CREATE TRIGGER count_changes AFTER UPDATE OF body ON messages BEGIN INSERT INTO updates VALUES(new.id); END;`); err != nil {
		t.Fatal(err)
	}
	write := func(body string) {
		t.Helper()
		msg := makeTestBackupTextMessage(t, "1000", "300", 1700000000000, body)
		if err := persistEncryptedHistoryPage(t.Context(), db, 200, "9001", []*securehistory.DecryptedMessage{msg}, &securehistory.Device{}, "cursor", encryptedBackfillCursor{}, nil); err != nil {
			t.Fatal(err)
		}
	}
	write("first")
	if _, err := db.Exec("UPDATE messages SET reply_to_id='prior'"); err != nil {
		t.Fatal(err)
	}
	write("first")
	write("second")
	var n int
	var body, reply string
	if err := db.QueryRow("SELECT body,reply_to_id,(SELECT count(*) FROM updates) FROM messages WHERE id='1000'").Scan(&body, &reply, &n); err != nil {
		t.Fatal(err)
	}
	if n != 1 || body != "second" || reply != "prior" {
		t.Fatalf("updates=%d body=%q reply=%q", n, body, reply)
	}
}
