package messenger

import (
	"context"
	"net/http"
	"testing"
)

func TestThreadEmojiPersistence(t *testing.T) {
	_, db := newE2EEActionTestState(t)
	if _, err := db.Exec(`ALTER TABLE threads ADD COLUMN custom_emoji TEXT NOT NULL DEFAULT '';
		ALTER TABLE threads ADD COLUMN custom_emoji_image_url TEXT NOT NULL DEFAULT '';
		INSERT INTO threads(id) VALUES ('42'),('43')`); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	apply := func(id int64, emoji, image string, full bool) {
		t.Helper()
		tx, err := db.BeginTx(ctx, nil)
		if err != nil {
			t.Fatal(err)
		}
		defer tx.Rollback()
		if err := persistThreadEmoji(ctx, tx, id, emoji, image, full); err != nil {
			t.Fatal(err)
		}
		if err := tx.Commit(); err != nil {
			t.Fatal(err)
		}
	}
	check := func(id, emoji, image string) {
		t.Helper()
		var gotEmoji, gotImage string
		if err := db.QueryRow(`SELECT custom_emoji,custom_emoji_image_url FROM threads WHERE id=?`, id).Scan(&gotEmoji, &gotImage); err != nil {
			t.Fatal(err)
		}
		if gotEmoji != emoji || gotImage != image {
			t.Fatalf("%s: got %q %q, want %q %q", id, gotEmoji, gotImage, emoji, image)
		}
	}
	apply(42, "🍄", "https://example.com/a", true)
	apply(43, "❤️", "", true)
	apply(42, "", "", false)
	check("42", "🍄", "https://example.com/a")
	apply(42, "🔥", "", false)
	check("42", "🔥", "")
	check("43", "❤️", "")
	apply(42, "", "", true)
	check("42", "", "")
}

func TestQuickSendUsesMessageContentAndLegacyReactionRouteIsGone(t *testing.T) {
	for _, emoji := range []string{"👍", "🍄"} {
		send := textSend{thread: 42, body: emoji}
		_, app, _ := send.encryptedPayload(false)
		content := app.GetPayload().GetContent()
		if content.GetMessageText().GetText() != emoji || content.GetReactionMessage() != nil {
			t.Fatalf("expected new text message for %q: %v", emoji, content)
		}
	}
	state, _ := newE2EEActionTestState(t)
	mux := http.NewServeMux()
	registerReactionRoutes(mux, state)
	rec := postE2EEAction(t, mux, http.MethodPost, "/v1/threads/42/quick-reaction", "")
	if rec.Code != http.StatusNotFound {
		t.Fatalf("legacy route status = %d", rec.Code)
	}
}
