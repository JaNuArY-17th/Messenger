package main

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
