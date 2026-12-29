package inbox

import (
	"context"
	"database/sql"
	"messenger-native/backend/internal/domain"
	"messenger-native/backend/internal/infrastructure/httpapi"
	"messenger-native/backend/internal/providers/messenger/mapping"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"net/http"
	"strconv"
	"strings"
	"time"
)

type ThreadPageCursor struct {
	UpdatedAt int64  `json:"updatedAt"`
	ThreadID  string `json:"threadID"`
}

type ThreadPageItem struct {
	ID                  string                `json:"id"`
	Title               string                `json:"title"`
	Snippet             string                `json:"snippet"`
	LastMessageOutgoing bool                  `json:"lastMessageOutgoing,omitempty"`
	LastSenderName      string                `json:"lastSenderName,omitempty"`
	LastMessageKind     string                `json:"lastMessageKind,omitempty"`
	LastAttachmentName  string                `json:"lastAttachmentName,omitempty"`
	AvatarURL           string                `json:"avatarURL,omitempty"`
	AvatarMembers       []domain.AvatarMember `json:"avatarMembers,omitempty"`
	MemberCount         int                   `json:"memberCount,omitempty"`
	UpdatedAt           int64                 `json:"updatedAt"`
	Unread              bool                  `json:"unread"`
	Muted               bool                  `json:"muted"`
	IsGroup             bool                  `json:"isGroup"`
	IsE2EE              bool                  `json:"isE2EE"`
	CustomEmoji         string                `json:"customEmoji,omitempty"`
	CustomEmojiImageURL string                `json:"customEmojiImageURL,omitempty"`
}

type ThreadPage struct {
	Threads            []ThreadPageItem  `json:"threads"`
	NextCursor         *ThreadPageCursor `json:"nextCursor"`
	HasMore            bool              `json:"hasMore"`
	UnreadCount        int               `json:"unreadCount"`
	UnreadMessageCount *int64            `json:"unreadMessageCount"`
}

// Meta's full thread snapshot supplies the base count. Messages newer than
// that snapshot are counted by ID in the message table, so replay and
// history hydration cannot count the same message twice.
func unreadMessageTotal(ctx context.Context, db *sql.DB) (*int64, error) {
	folderFilter := ""
	if schema.TableColumnExists(ctx, db, "threads", "folder") {
		folderFilter = " AND t.folder='inbox'"
	}
	var count sql.NullInt64
	err := db.QueryRowContext(ctx, `SELECT CASE
		WHEN COUNT(*)=0 THEN 0
		WHEN SUM(CASE WHEN t.unread_message_count IS NULL THEN 1 ELSE 0 END)>0 THEN NULL
		ELSE SUM((CASE WHEN t.last_read_at>=t.unread_snapshot_at AND t.unread_snapshot_at>0
			THEN 0 ELSE t.unread_message_count END) +
			(SELECT COUNT(*) FROM messages m WHERE m.thread_id=t.id AND m.outgoing=0
			 AND m.timestamp>t.unread_snapshot_at AND m.timestamp>t.last_read_at))
		END FROM threads t WHERE t.unread=1`+folderFilter).Scan(&count)
	if err != nil || !count.Valid {
		return nil, err
	}
	return &count.Int64, nil
}

func mutedExpr(hasMuteUntil bool) string {
	if hasMuteUntil {
		return `CASE WHEN COALESCE(m.muted, 0) = 1 AND (COALESCE(m.mute_until_ms, 0) = 0 OR m.mute_until_ms > ?) THEN 1 ELSE 0 END`
	}
	return `COALESCE(m.muted, 0)`
}

func RegisterThreadPageRoute(mux *http.ServeMux, db *sql.DB) {
	// Schema shape is fixed after startup migrations; cache once per route registration.
	hybrid, _ := schema.TableExists(context.Background(), db, "hybrid_thread_mappings")
	hasFolder := schema.TableColumnExists(context.Background(), db, "threads", "folder")
	hasMsgUnsent := schema.TableColumnExists(context.Background(), db, "messages", "unsent")
	hasMsgSender := schema.TableColumnExists(context.Background(), db, "messages", "sender_id")
	hasAttTable, _ := schema.TableExists(context.Background(), db, "message_attachments")
	hasAttKind := hasAttTable && schema.TableColumnExists(context.Background(), db, "message_attachments", "attachment_kind")
	hasMuteUntil := schema.TableColumnExists(context.Background(), db, "thread_mutes", "mute_until_ms")
	mux.HandleFunc("GET /v1/threads/page", func(w http.ResponseWriter, r *http.Request) {
		folderName := map[string]string{"chats": "inbox", "marketplace": "marketplace", "requests": "pending", "archive": "archived"}[r.URL.Query().Get("folder")]
		if folderName == "" {
			folderName = "inbox"
		}
		limit := 50
		if rawLimit := r.URL.Query().Get("limit"); rawLimit != "" {
			parsed, err := strconv.Atoi(rawLimit)
			if err != nil || parsed < 1 || parsed > 200 {
				http.Error(w, "limit must be between 1 and 200", http.StatusBadRequest)
				return
			}
			limit = parsed
		}
		var before *ThreadPageCursor
		rawBeforeTime, rawBeforeID := r.URL.Query().Get("beforeUpdatedAt"), r.URL.Query().Get("beforeID")
		if (rawBeforeTime == "") != (rawBeforeID == "") {
			http.Error(w, "both cursor fields are required", http.StatusBadRequest)
			return
		}
		if rawBeforeTime != "" {
			updatedAt, err := strconv.ParseInt(rawBeforeTime, 10, 64)
			if err != nil || updatedAt < 0 || rawBeforeID == "" {
				http.Error(w, "invalid thread cursor", http.StatusBadRequest)
				return
			}
			before = &ThreadPageCursor{UpdatedAt: updatedAt, ThreadID: rawBeforeID}
		}
		unreadOnly := r.URL.Query().Get("unreadOnly") == "true"
		// Optional lookup for locally pinned conversations outside the first page.
		idFilter := ""
		var idArgs []any
		if raw := r.URL.Query().Get("ids"); raw != "" {
			ids := strings.Split(raw, ",")
			if len(ids) > 200 || before != nil {
				http.Error(w, "invalid thread lookup", http.StatusBadRequest)
				return
			}
			for _, id := range ids {
				if n, err := strconv.ParseInt(id, 10, 64); err != nil || n <= 0 {
					http.Error(w, "invalid thread ID", http.StatusBadRequest)
					return
				}
			}
			// The SQLCipher SQLite build does not include json_each. Bind each
			// validated ID directly instead of relying on the JSON extension.
			idFilter = " AND t.id IN (" + strings.TrimSuffix(strings.Repeat("?,", len(ids)), ",") + ")"
			for _, id := range ids {
				idArgs = append(idArgs, id)
			}
		}
		var unreadCount int
		var unreadErr error
		if hasFolder {
			unreadErr = db.QueryRowContext(r.Context(), `SELECT COUNT(*) FROM threads WHERE unread=1 AND folder=?`, folderName).Scan(&unreadCount)
		} else {
			unreadErr = db.QueryRowContext(r.Context(), `SELECT COUNT(*) FROM threads WHERE unread=1`).Scan(&unreadCount)
		}
		if unreadErr != nil {
			http.Error(w, "unread count unavailable", http.StatusInternalServerError)
			return
		}
		var selfID string
		_ = db.QueryRowContext(r.Context(), `SELECT value FROM backend_meta WHERE key='messenger_user_id'`).Scan(&selfID)
		page := ThreadPage{Threads: make([]ThreadPageItem, 0, limit), UnreadCount: unreadCount}
		messageCount, err := unreadMessageTotal(r.Context(), db)
		if err != nil {
			http.Error(w, "unread message count unavailable", http.StatusInternalServerError)
			return
		}
		page.UnreadMessageCount = messageCount
		unsentFilter := ""
		if hasMsgUnsent {
			unsentFilter = " AND m2.unsent=0"
		}
		lastOutgoingExpr := `COALESCE((SELECT m2.outgoing FROM messages m2 WHERE m2.thread_id=t.id` + unsentFilter + ` ORDER BY m2.timestamp DESC, m2.id DESC LIMIT 1), 0)`
		lastSenderExpr := `''`
		if hasMsgSender {
			lastSenderExpr = `CASE WHEN t.is_group=1 AND ` + lastOutgoingExpr + `=0 THEN COALESCE((SELECT COALESCE(NULLIF(tp2.nickname, ''), NULLIF(c2.name, ''), '') FROM messages m2 LEFT JOIN contacts c2 ON c2.id=m2.sender_id LEFT JOIN thread_participants tp2 ON tp2.thread_id=m2.thread_id AND tp2.contact_id=m2.sender_id WHERE m2.thread_id=t.id` + unsentFilter + ` ORDER BY m2.timestamp DESC, m2.id DESC LIMIT 1), '') ELSE '' END`
		}
		lastAttKindExpr, lastAttNameExpr := `''`, `''`
		if hasAttKind {
			lastAttKindExpr = `COALESCE((SELECT a2.attachment_kind FROM messages m2 JOIN message_attachments a2 ON a2.message_id=m2.id WHERE m2.thread_id=t.id` + unsentFilter + ` AND (m2.timestamp >= t.updated_at OR (m2.timestamp >= 1000000000000 AND m2.timestamp/1000 >= t.updated_at/1000)) ORDER BY m2.timestamp DESC, m2.id DESC, CASE WHEN a2.attachment_kind='link' THEN 0 ELSE 1 END, a2.attachment_id LIMIT 1), '')`
			lastAttNameExpr = `COALESCE((SELECT a2.filename FROM messages m2 JOIN message_attachments a2 ON a2.message_id=m2.id WHERE m2.thread_id=t.id` + unsentFilter + ` AND (m2.timestamp >= t.updated_at OR (m2.timestamp >= 1000000000000 AND m2.timestamp/1000 >= t.updated_at/1000)) ORDER BY m2.timestamp DESC, m2.id DESC, CASE WHEN a2.attachment_kind='link' THEN 0 ELSE 1 END, a2.attachment_id LIMIT 1), '')`
		}
		query := `SELECT t.id,
			COALESCE(
				NULLIF(t.title, ''),
				NULLIF(c.name, ''),
				NULLIF((SELECT GROUP_CONCAT(COALESCE(NULLIF(p.nickname, ''), NULLIF(pc.name, '')), ', ')
					FROM thread_participants p
					LEFT JOIN contacts pc ON pc.id = p.contact_id
					WHERE p.thread_id = t.id
					AND (? = '' OR p.contact_id != ?)
					AND COALESCE(NULLIF(p.nickname, ''), NULLIF(pc.name, '')) != ''), ''),
				''
			) AS resolved_title,
			t.snippet,
			` + lastOutgoingExpr + ` AS last_outgoing,
			` + lastSenderExpr + ` AS last_sender_name,
			` + lastAttKindExpr + ` AS last_att_kind,
			` + lastAttNameExpr + ` AS last_att_name,
			` + mapping.ResolvedAvatarSQL(hybrid) + ` AS resolved_avatar,
			t.updated_at, t.unread, ` + mutedExpr(hasMuteUntil) + `, t.is_group, t.is_e2ee, t.custom_emoji, t.custom_emoji_image_url
			FROM threads t
			LEFT JOIN thread_mutes m ON m.thread_id=t.id
			LEFT JOIN contacts c ON c.id=t.id
			WHERE t.folder=? AND (?=0 OR t.unread=1)` + idFilter + `
			AND (? IS NULL OR t.updated_at < ? OR (t.updated_at = ? AND t.id < ?))
			ORDER BY t.updated_at DESC, t.id DESC LIMIT ?`
		args := []any{selfID, selfID, selfID, selfID}
		if hasMuteUntil {
			args = append(args, time.Now().UnixMilli())
		}
		args = append(args, folderName, unreadOnly)
		args = append(args, idArgs...)
		args = append(args, NullableThreadCursor(before), CursorTime(before), CursorTime(before), CursorID(before), limit+1)
		rows, err := db.QueryContext(r.Context(), query, args...)
		if err != nil {
			http.Error(w, "database unavailable", http.StatusInternalServerError)
			return
		}
		defer rows.Close()
		for rows.Next() {
			var item ThreadPageItem
			var lastAttKind, lastAttName string
			if err := rows.Scan(&item.ID, &item.Title, &item.Snippet, &item.LastMessageOutgoing, &item.LastSenderName, &lastAttKind, &lastAttName, &item.AvatarURL, &item.UpdatedAt, &item.Unread, &item.Muted, &item.IsGroup, &item.IsE2EE, &item.CustomEmoji, &item.CustomEmojiImageURL); err != nil {
				http.Error(w, "database read failed", http.StatusInternalServerError)
				return
			}
			if preview, kind, name := domain.InferMessagePreview(item.Snippet, lastAttKind, lastAttName); preview != "" {
				item.Snippet = preview
				item.LastMessageKind = kind
				item.LastAttachmentName = name
			}
			if len(page.Threads) == limit {
				page.HasMore = true
				break
			}
			page.Threads = append(page.Threads, item)
		}
		if err := rows.Err(); err != nil {
			http.Error(w, "database read failed", http.StatusInternalServerError)
			return
		}
		// Release the page cursor before querying members, including with a single DB connection.
		if err := rows.Close(); err != nil {
			http.Error(w, "database read failed", http.StatusInternalServerError)
			return
		}
		if err := loadAvatarMembers(r.Context(), db, page.Threads, selfID); err != nil {
			http.Error(w, "group members unavailable", http.StatusInternalServerError)
			return
		}
		if page.HasMore && len(page.Threads) > 0 {
			last := page.Threads[len(page.Threads)-1]
			page.NextCursor = &ThreadPageCursor{UpdatedAt: last.UpdatedAt, ThreadID: last.ID}
		}
		httpapi.WriteJSON(w, page)
	})
}

// Load only groups without a picture, in one query for the whole page.
func loadAvatarMembers(ctx context.Context, db *sql.DB, threads []ThreadPageItem, selfID string) error {
	indexes := make(map[string]int)
	var args []any
	for i, thread := range threads {
		if thread.IsGroup && thread.AvatarURL == "" {
			indexes[thread.ID] = i
			args = append(args, thread.ID)
		}
	}
	if len(args) == 0 {
		return nil
	}
	placeholders := strings.TrimSuffix(strings.Repeat("?,", len(args)), ",")
	args = append(args, selfID)
	rows, err := db.QueryContext(ctx, `SELECT p.thread_id, p.contact_id,
		COALESCE(NULLIF(p.nickname,''), NULLIF(c.name,''), p.contact_id),
		COALESCE(c.avatar_url,'')
		FROM thread_participants p LEFT JOIN contacts c ON c.id=p.contact_id
		WHERE p.thread_id IN (`+placeholders+`)
		ORDER BY p.thread_id, CASE WHEN p.contact_id=? THEN 1 ELSE 0 END, p.contact_id`, args...)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var threadID string
		var member domain.AvatarMember
		if err := rows.Scan(&threadID, &member.ID, &member.Name, &member.AvatarURL); err != nil {
			return err
		}
		i := indexes[threadID]
		threads[i].MemberCount++
		if len(threads[i].AvatarMembers) < 4 {
			member.AvatarURL = mapping.AvatarURLForDisplay(member.AvatarURL)
			threads[i].AvatarMembers = append(threads[i].AvatarMembers, member)
		}
	}
	return rows.Err()
}

func NullableThreadCursor(cursor *ThreadPageCursor) any {
	if cursor == nil {
		return nil
	}
	return cursor.ThreadID
}

func CursorTime(cursor *ThreadPageCursor) int64 {
	if cursor == nil {
		return 0
	}
	return cursor.UpdatedAt
}

func CursorID(cursor *ThreadPageCursor) string {
	if cursor == nil {
		return ""
	}
	return cursor.ThreadID
}
