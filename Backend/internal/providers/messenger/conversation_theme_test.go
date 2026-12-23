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
	if err = persistThreadTheme(ctx, tx, 11, 42, 0xff123456, true); err != nil {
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
	if err = persistThreadTheme(ctx, tx, 12, 43, 0, true); err != nil {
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
		if err := persistThreadTheme(ctx, tx, id, id+10, 0, true); err != nil {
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

func TestConversationThemeResetAndExtendedMetadata(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	ctx := context.Background()
	if _, err := db.Exec(`CREATE TABLE threads(id TEXT PRIMARY KEY); INSERT INTO threads VALUES ('10');` + conversationThemeSchema); err != nil {
		t.Fatal(err)
	}
	tx, err := db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	if err := persistTheme(ctx, tx, &table.LSUpsertTheme{
		Fbid:                         77,
		AccessibilityLabel:           "Ocean",
		AppColorMode:                 2,
		FallbackColor:                0xff0088ff,
		HotLikeColor:                 0xffff3366,
		DeliveryReceiptColor:         0xff00aa44,
		QuotedIncomingMessageBubbleColor: 0xff222222,
		PrimaryButtonBackgroundColor: 0xff112233,
		TertiaryTextColor:            0xff777777,
		ComposerSecondaryButtonColor: 0xff888888,
		ComposerPlaceholderTextColor: 0xff999999,
	}); err != nil {
		t.Fatal(err)
	}
	if err := persistThreadTheme(ctx, tx, 10, 77, 0, true); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	resp := readThemeResponse(ctx, db, "10")
	if resp["themeId"] != int64(77) || resp["name"] != "Ocean" || resp["appColorMode"] != "2" ||
		resp["hotLike"] != "#ff3366" || resp["deliveryReceipt"] != "#00aa44" ||
		resp["quotedIncoming"] != "#222222" || resp["primaryButton"] != "#112233" ||
		resp["tertiaryText"] != "#777777" || resp["composerSecondaryButton"] != "#888888" ||
		resp["placeholder"] != "#999999" {
		t.Fatalf("unexpected theme metadata response: %v", resp)
	}

	// Partial update with empty theme fields should preserve existing theme.
	tx, err = db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	if err := persistThreadTheme(ctx, tx, 10, 0, 0, false); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	if readThemeResponse(ctx, db, "10") == nil {
		t.Fatal("partial update unexpectedly cleared thread theme")
	}

	// Full thread snapshot with empty theme fields should clear stale theme.
	tx, err = db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	if err := persistThreadTheme(ctx, tx, 10, 0, 0, true); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	if readThemeResponse(ctx, db, "10") != nil {
		t.Fatal("full thread snapshot failed to reset theme")
	}
}

func TestConversationThemeFallbackForHybridAndCutoverDirectThreads(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	ctx := context.Background()
	schemaSQL := `
		CREATE TABLE threads(id TEXT PRIMARY KEY);
		CREATE TABLE hybrid_thread_mappings(fb_thread_key TEXT PRIMARY KEY, wa_thread_jid TEXT NOT NULL, thread_type INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL DEFAULT 0);
		CREATE TABLE thread_cutovers(e2ee_thread_id TEXT PRIMARY KEY, open_thread_id TEXT NOT NULL, show_open_history INTEGER NOT NULL DEFAULT 1, timestamp_ms INTEGER NOT NULL DEFAULT 0);
		INSERT INTO threads VALUES ('100'), ('200'), ('300'), ('400');
		INSERT INTO hybrid_thread_mappings VALUES ('100', '200', 15, 1);
		INSERT INTO thread_cutovers VALUES ('300', '400', 1, 1);
	` + conversationThemeSchema
	if _, err := db.Exec(schemaSQL); err != nil {
		t.Fatal(err)
	}
	tx, err := db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	if err := persistTheme(ctx, tx, &table.LSUpsertTheme{Fbid: 55, FallbackColor: 0xffaa00ff}); err != nil {
		t.Fatal(err)
	}
	if err := persistTheme(ctx, tx, &table.LSUpsertTheme{Fbid: 66, FallbackColor: 0xff00aaff}); err != nil {
		t.Fatal(err)
	}
	if err := persistThreadTheme(ctx, tx, 100, 55, 0, true); err != nil {
		t.Fatal(err)
	}
	if err := persistThreadTheme(ctx, tx, 400, 66, 0, true); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}

	// Looking up WA thread 200 falls back to fb_thread_key 100.
	if got := readThemeResponse(ctx, db, "200"); got == nil || got["outgoing"] != "#aa00ff" || got["themeId"] != int64(55) {
		t.Fatalf("expected hybrid fallback theme, got %v", got)
	}
	// Looking up E2EE thread 300 falls back to open_thread_id 400.
	if got := readThemeResponse(ctx, db, "300"); got == nil || got["outgoing"] != "#00aaff" || got["themeId"] != int64(66) {
		t.Fatalf("expected cutover fallback theme, got %v", got)
	}
	// Reverse hybrid lookup: fb_thread_key finds wa_thread_jid theme if migrated.
	if _, err := db.Exec(`INSERT INTO threads VALUES ('500'), ('600'); INSERT INTO hybrid_thread_mappings VALUES ('500', '600', 15, 1);`); err != nil {
		t.Fatal(err)
	}
	tx, err = db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	if err := persistThreadTheme(ctx, tx, 600, 55, 0, true); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	if got := readThemeResponse(ctx, db, "500"); got == nil || got["outgoing"] != "#aa00ff" {
		t.Fatalf("expected reverse hybrid fallback theme, got %v", got)
	}
}
