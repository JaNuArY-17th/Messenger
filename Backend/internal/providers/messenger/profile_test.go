package messenger

import (
	"database/sql"
	"testing"
)

func TestResolveSelfAvatarUsesOnlyOwnContact(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err = db.Exec(`CREATE TABLE contacts(id TEXT PRIMARY KEY,avatar_url TEXT);
 INSERT INTO contacts VALUES('12','https://self.example/pic'),('13','https://other.example/pic')`); err != nil {
		t.Fatal(err)
	}
	if got := resolveSelfAvatar(t.Context(), db, 12, ""); got != "https://self.example/pic" {
		t.Fatal(got)
	}
	if got := resolveSelfAvatar(t.Context(), db, 14, "/relative"); got != "" {
		t.Fatal(got)
	}
	if got := resolveSelfAvatar(t.Context(), db, 12, "https://current.example/pic"); got != "https://current.example/pic" {
		t.Fatal(got)
	}
}
