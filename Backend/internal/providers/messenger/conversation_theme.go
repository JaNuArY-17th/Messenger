package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"strconv"
	"strings"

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

// resolveThemeThreadIDs returns candidate thread IDs for theme lookup in priority order:
// the exact thread ID first, then linked hybrid/cutover aliases for 1-on-1 E2EE chats.
func resolveThemeThreadIDs(ctx context.Context, db *sql.DB, threadID string) []string {
	ids := make([]string, 0, 4)
	seen := make(map[string]struct{}, 4)
	add := func(id string) {
		id = strings.TrimSpace(id)
		if id == "" {
			return
		}
		if _, exists := seen[id]; exists {
			return
		}
		seen[id] = struct{}{}
		ids = append(ids, id)
	}
	add(threadID)
	if hasHybrid, err := schema.TableExists(ctx, db, "hybrid_thread_mappings"); err == nil && hasHybrid {
		var fbID string
		if err := db.QueryRowContext(ctx, `SELECT fb_thread_key FROM hybrid_thread_mappings WHERE wa_thread_jid=? LIMIT 1`, threadID).Scan(&fbID); err == nil {
			add(fbID)
		}
	}
	if hasCutovers, err := schema.TableExists(ctx, db, "thread_cutovers"); err == nil && hasCutovers {
		var openID string
		if err := db.QueryRowContext(ctx, `SELECT open_thread_id FROM thread_cutovers WHERE e2ee_thread_id=? LIMIT 1`, threadID).Scan(&openID); err == nil {
			add(openID)
		}
	}
	if hasHybrid, err := schema.TableExists(ctx, db, "hybrid_thread_mappings"); err == nil && hasHybrid {
		var waID string
		if err := db.QueryRowContext(ctx, `SELECT wa_thread_jid FROM hybrid_thread_mappings WHERE fb_thread_key=? LIMIT 1`, threadID).Scan(&waID); err == nil {
			add(waID)
		}
	}
	return ids
}

// Keep gradient kinds separate when upstream supplies multiple representations.
func readThemeResponse(ctx context.Context, db *sql.DB, threadID string) map[string]any {
	for _, candidateID := range resolveThemeThreadIDs(ctx, db, threadID) {
		if result := readThemeResponseForExactThread(ctx, db, candidateID); result != nil {
			return result
		}
	}
	return nil
}

func readThemeResponseForExactThread(ctx context.Context, db *sql.DB, threadID string) map[string]any {
	palette, themeID := readThreadThemeWithID(ctx, db, threadID)
	if palette == nil {
		return nil
	}
	result := make(map[string]any, len(palette)+2)
	for key, value := range palette {
		result[key] = value
	}
	if themeID != 0 {
		result["themeId"] = themeID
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
		"name":                    strings.TrimSpace(theme.AccessibilityLabel),
		"outgoing":                themeColor(theme.FallbackColor),
		"header":                  themeColor(theme.TitlebarBackgroundColor),
		"headerButtons":           themeColor(theme.TitlebarButtonTintColor),
		"title":                   themeColor(theme.TitlebarTextColor),
		"controls":                themeColor(theme.ComposerTintColor),
		"input":                   themeColor(theme.ComposerInputBackgroundColor),
		"composer":                themeColor(theme.ComposerBackgroundColor),
		"composerSecondaryButton": themeColor(theme.ComposerSecondaryButtonColor),
		"placeholder":             firstNonEmpty(themeColor(theme.ComposerInputTextPlaceholderColor), themeColor(theme.ComposerPlaceholderTextColor)),
		"outgoingText":            themeColor(theme.MessageTextColor),
		"incomingText":            themeColor(theme.IncomingMessageTextColor),
		"quotedIncoming":          themeColor(theme.QuotedIncomingMessageBubbleColor),
		"subtitle":                themeColor(theme.SecondaryTextColor),
		"tertiaryText":            themeColor(theme.TertiaryTextColor),
		"deliveryReceipt":         themeColor(theme.DeliveryReceiptColor),
		"primaryButton":           themeColor(theme.PrimaryButtonBackgroundColor),
		"hotLike":                 themeColor(theme.HotLikeColor),
	}
	if theme.AppColorMode != 0 {
		palette["appColorMode"] = strconv.FormatInt(theme.AppColorMode, 10)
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

func persistThreadTheme(ctx context.Context, tx *sql.Tx, threadID, themeID, outgoing int64, clearWhenEmpty bool) error {
	if themeID == 0 && outgoing == 0 {
		if !clearWhenEmpty || !schema.TxTableExists(ctx, tx, "thread_themes") {
			return nil
		}
		_, err := tx.ExecContext(ctx, "DELETE FROM thread_themes WHERE thread_id=?", strconv.FormatInt(threadID, 10))
		return err
	}
	_, err := tx.ExecContext(ctx, "INSERT OR REPLACE INTO thread_themes(thread_id,theme_id,outgoing) VALUES (?,?,?)", strconv.FormatInt(threadID, 10), themeID, outgoing)
	return err
}

// A missing or invalid palette should never block reading the conversation.
func readThreadTheme(ctx context.Context, db *sql.DB, threadID string) map[string]string {
	palette, _ := readThreadThemeWithID(ctx, db, threadID)
	return palette
}

func readThreadThemeWithID(ctx context.Context, db *sql.DB, threadID string) (map[string]string, int64) {
	var data string
	var themeID, outgoing int64
	err := db.QueryRowContext(ctx, "SELECT COALESCE(c.palette,'{}'),t.theme_id,t.outgoing FROM thread_themes t LEFT JOIN conversation_themes c ON c.id=t.theme_id WHERE t.thread_id=?", threadID).Scan(&data, &themeID, &outgoing)
	var palette map[string]string
	if err != nil || json.Unmarshal([]byte(data), &palette) != nil || palette == nil {
		return nil, 0
	}
	if outgoing != 0 {
		palette["outgoing"] = themeColor(outgoing)
	}
	return palette, themeID
}
