package messenger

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
CREATE TABLE IF NOT EXISTS conversation_theme_gradients (
    theme_id INTEGER NOT NULL, kind INTEGER NOT NULL, position INTEGER NOT NULL,
    color TEXT NOT NULL, PRIMARY KEY(theme_id,kind,position)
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

func persistThemeGradient(ctx context.Context, tx *sql.Tx, gradient *table.LSUpsertGradientColor) error {
	if gradient == nil || gradient.ThemeFbid == 0 || gradient.Color == 0 {
		return nil
	}
	_, err := tx.ExecContext(ctx, `INSERT OR REPLACE INTO conversation_theme_gradients(theme_id,kind,position,color) VALUES (?,?,?,?)`, gradient.ThemeFbid, gradient.Type, gradient.GradientIndex, themeColor(gradient.Color))
	return err
}

func touchThemeThreads(ctx context.Context, tx *sql.Tx, touched map[string]struct{}, themeID int64) error {
	rows, err := tx.QueryContext(ctx, `SELECT thread_id FROM thread_themes WHERE theme_id=?`, themeID)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			return err
		}
		touched[id] = struct{}{}
	}
	return rows.Err()
}

// Keep gradient kinds separate when upstream supplies multiple representations.
func readThemeResponse(ctx context.Context, db *sql.DB, threadID string) map[string]any {
	palette := readThreadTheme(ctx, db, threadID)
	if palette == nil {
		return nil
	}
	result := make(map[string]any, len(palette)+1)
	for key, value := range palette {
		result[key] = value
	}
	rows, err := db.QueryContext(ctx, `SELECT g.kind,g.color FROM conversation_theme_gradients g JOIN thread_themes t ON t.theme_id=g.theme_id WHERE t.thread_id=? ORDER BY g.kind,g.position`, threadID)
	if err != nil {
		return result
	}
	defer rows.Close()
	var firstKind int64
	var colors []string
	for rows.Next() {
		var kind int64
		var color string
		if rows.Scan(&kind, &color) != nil {
			return result
		}
		if len(colors) == 0 {
			firstKind = kind
		}
		if kind != firstKind {
			break
		}
		colors = append(colors, color)
	}
	if rows.Err() == nil && len(colors) >= 2 {
		result["gradient"] = colors
	}
	return result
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
