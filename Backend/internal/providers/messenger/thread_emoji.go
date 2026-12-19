package messenger

import (
	"context"
	"database/sql"
	"strconv"
	"strings"
)

// Full thread snapshots may reset the custom emoji. Partial updates omit empty
// fields, so preserve the last known value when neither field is supplied.
func persistThreadEmoji(ctx context.Context, tx *sql.Tx, threadID int64, emoji, imageURL string, full bool) error {
	emoji = strings.TrimSpace(emoji)
	imageURL = strings.TrimSpace(imageURL)
	if !full && emoji == "" && imageURL == "" {
		return nil
	}
	id := strconv.FormatInt(threadID, 10)
	if full || emoji != "" {
		_, err := tx.ExecContext(ctx, `UPDATE threads SET custom_emoji_image_url=CASE
			WHEN ?=1 OR custom_emoji<>? THEN ? WHEN ?<>'' THEN ? ELSE custom_emoji_image_url END,
			custom_emoji=? WHERE id=?`, full, emoji, imageURL, imageURL, imageURL, emoji, id)
		return err
	}
	_, err := tx.ExecContext(ctx, `UPDATE threads SET custom_emoji_image_url=? WHERE id=?`, imageURL, id)
	return err
}

// The message page also carries the current emoji so an open conversation
// receives changes even when it is outside the first inbox page.
func readThreadEmoji(ctx context.Context, db *sql.DB, id string) map[string]string {
	var emoji, imageURL string
	if err := db.QueryRowContext(ctx, `SELECT custom_emoji, custom_emoji_image_url FROM threads WHERE id=?`, id).Scan(&emoji, &imageURL); err != nil {
		return nil
	}
	return map[string]string{"customEmoji": emoji, "customEmojiImageURL": imageURL}
}
