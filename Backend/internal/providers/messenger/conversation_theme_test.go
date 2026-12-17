package messenger

import (
	"context"
	"database/sql"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	_ "modernc.org/sqlite"
)

func TestConversationThemeFollowsThread(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	ctx := context.Background()
	if _, err = db.Exec("PRAGMA foreign_keys=ON; CREATE TABLE threads(id TEXT PRIMARY KEY); INSERT INTO threads VALUES ('11'),('12');" + conversationThemeSchema); err != nil {
		t.Fatal(err)
	}
	tx, err := db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	if err = persistThreadTheme(ctx, tx, 11, 42, 0xff123456); err != nil {
		t.Fatal(err)
	}
	if err = tx.Commit(); err != nil {
		t.Fatal(err)
	}
	if got := readThreadTheme(ctx, db, "11"); got["outgoing"] != "#123456" {
		t.Fatalf("missing thread color: %v", got)
	}
	tx, err = db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	const wallpaper = "https://scontent.fbcdn.net/background.png"
	if err = persistTheme(ctx, tx, &table.LSUpsertTheme{Fbid: 42, BackgroundUrl: wallpaper, FallbackColor: 0xff010203, TitlebarTextColor: -1}); err != nil {
		t.Fatal(err)
	}
	if err = persistTheme(ctx, tx, &table.LSUpsertTheme{Fbid: 43, BackgroundUrl: "https://example.org/other.png", FallbackColor: 0xff654321}); err != nil {
		t.Fatal(err)
	}
	if err = persistThreadTheme(ctx, tx, 12, 43, 0); err != nil {
		t.Fatal(err)
	}
	if err = tx.Commit(); err != nil {
		t.Fatal(err)
	}
	got := readThreadTheme(ctx, db, "11")
	if got["wallpaper"] != wallpaper || got["outgoing"] != "#123456" || got["title"] != "#ffffff" {
		t.Fatalf("incorrect merged theme: %v", got)
	}
	if other := readThreadTheme(ctx, db, "12"); other["wallpaper"] != "" || other["outgoing"] != "#654321" {
		t.Fatalf("incorrect fallback: %v", other)
	}
	if _, err = db.Exec("DELETE FROM threads WHERE id='11'"); err != nil {
		t.Fatal(err)
	}
	if readThreadTheme(ctx, db, "11") != nil {
		t.Fatal("theme survived thread removal")
	}
}

func TestConversationThemeGradientOrderingAndIsolation(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	ctx := context.Background()
	if _, err := db.Exec(`CREATE TABLE threads(id TEXT PRIMARY KEY); INSERT INTO threads VALUES ('1'),('2');` + conversationThemeSchema); err != nil {
		t.Fatal(err)
	}
	tx, err := db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	for _, id := range []int64{1, 2} {
		if err := persistThreadTheme(ctx, tx, id, id+10, 0); err != nil {
			t.Fatal(err)
		}
	}
	for _, gradient := range []*table.LSUpsertGradientColor{
		{ThemeFbid: 11, GradientIndex: 1, Color: 0xffabcdef},
		{ThemeFbid: 11, GradientIndex: 0, Color: 0xff123456},
		{ThemeFbid: 11, Type: 1, GradientIndex: 0, Color: 0xff999999},
		{ThemeFbid: 12, GradientIndex: 0, Color: 0xff654321},
	} {
		if err := persistThemeGradient(ctx, tx, gradient); err != nil {
			t.Fatal(err)
		}
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	colors, ok := readThemeResponse(ctx, db, "1")["gradient"].([]string)
	if !ok || len(colors) != 2 || colors[0] != "#123456" || colors[1] != "#abcdef" {
		t.Fatalf("unexpected gradient: %v", colors)
	}
	if _, ok := readThemeResponse(ctx, db, "2")["gradient"]; ok {
		t.Fatal("single color should use solid fallback")
	}
}
