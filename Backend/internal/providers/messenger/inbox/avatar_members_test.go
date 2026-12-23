package inbox

import (
	"context"
	"database/sql"
	"testing"

	_ "modernc.org/sqlite"
)

func TestLoadAvatarMembersOnlyForGroupsWithoutPictures(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	_, err = db.Exec(`
		CREATE TABLE contacts(id TEXT PRIMARY KEY, name TEXT, avatar_url TEXT);
		CREATE TABLE thread_participants(thread_id TEXT, contact_id TEXT, nickname TEXT);
		INSERT INTO contacts VALUES ('self','Me','https://example.com/me'),('a','Alice','https://example.com/a'),('b','Bob','bad-url'),('c','Carol',''),('d','Dan',''),('z','Other','https://example.com/z');
		INSERT INTO thread_participants VALUES ('group','self',''),('group','a','Al'),('group','b',''),('group','c',''),('group','d',''),('picture','z',''),('direct','z','');`)
	if err != nil {
		t.Fatal(err)
	}
	threads := []ThreadPageItem{
		{ID: "group", IsGroup: true},
		{ID: "picture", IsGroup: true, AvatarURL: "https://example.com/group"},
		{ID: "direct"},
	}
	if err := loadAvatarMembers(context.Background(), db, threads, "self"); err != nil {
		t.Fatal(err)
	}
	members := threads[0].AvatarMembers
	if len(members) != 4 || members[0].ID != "a" || members[0].Name != "Al" ||
		members[0].AvatarURL != "https://example.com/a" || members[1].AvatarURL != "" || members[2].ID != "c" || members[3].ID != "d" {
		t.Fatalf("unexpected members: %+v", members)
	}
	if len(threads[1].AvatarMembers) != 0 || len(threads[2].AvatarMembers) != 0 {
		t.Fatalf("unexpected members: %+v", threads)
	}
}
