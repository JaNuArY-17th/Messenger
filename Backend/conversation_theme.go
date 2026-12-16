package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"strconv"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

// Theme definitions and thread references can arrive in different sync batches.
const conversationThemeSchema = `CREATE TABLE IF NOT EXISTS conversation_themes (
    id INTEGER PRIMARY KEY, palette TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS thread_themes (
    thread_id TEXT PRIMARY KEY REFERENCES threads(id) ON DELETE CASCADE,
    theme_id INTEGER NOT NULL, outgoing INTEGER NOT NULL
);`

func themeColor(value int64) string {
	if value == 0 {
		return ""
	}
	return fmt.Sprintf("#%06x", value&0xffffff)
}

func persistTheme(ctx context.Context, tx *sql.Tx, theme *table.LSUpsertTheme) error {
	if theme == nil || theme.Fbid == 0 {
		return nil
	}
	palette := map[string]string{
		"outgoing":      themeColor(theme.FallbackColor),
		"header":        themeColor(theme.TitlebarBackgroundColor),
		"headerButtons": themeColor(theme.TitlebarButtonTintColor),
		"title":         themeColor(theme.TitlebarTextColor),
		"controls":      themeColor(theme.ComposerTintColor),
		"input":         themeColor(theme.ComposerInputBackgroundColor),
		"composer":      themeColor(theme.ComposerBackgroundColor),
		"outgoingText":  themeColor(theme.MessageTextColor),
		"incomingText":  themeColor(theme.IncomingMessageTextColor),
		"subtitle":      themeColor(theme.SecondaryTextColor),
	}
	if _, err := validateMetaMediaURL(theme.BackgroundUrl); err == nil {
		palette["wallpaper"] = theme.BackgroundUrl
	}
	for k, v := range palette {
		if v == "" {
			delete(palette, k)
		}
	}
	data, err := json.Marshal(palette)
	if err != nil {
		return err
	}
	_, err = tx.ExecContext(ctx, "INSERT OR REPLACE INTO conversation_themes(id,palette) VALUES (?,?)", theme.Fbid, string(data))
	return err
}

func persistThreadTheme(ctx context.Context, tx *sql.Tx, threadID, themeID, outgoing int64) error {
	if themeID == 0 && outgoing == 0 {
		return nil
	}
	_, err := tx.ExecContext(ctx, "INSERT OR REPLACE INTO thread_themes(thread_id,theme_id,outgoing) VALUES (?,?,?)", strconv.FormatInt(threadID, 10), themeID, outgoing)
	return err
}

// A missing or invalid palette should never block reading the conversation.
func readThreadTheme(ctx context.Context, db *sql.DB, threadID string) map[string]string {
	var data string
	var outgoing int64
	err := db.QueryRowContext(ctx, "SELECT COALESCE(c.palette,'{}'),t.outgoing FROM thread_themes t LEFT JOIN conversation_themes c ON c.id=t.theme_id WHERE t.thread_id=?", threadID).Scan(&data, &outgoing)
	var palette map[string]string
	if err != nil || json.Unmarshal([]byte(data), &palette) != nil || palette == nil {
		return nil
	}
	if outgoing != 0 {
		palette["outgoing"] = themeColor(outgoing)
	}
	return palette
}
