package messenger

import (
	"context"
	"database/sql"
	"log"
	msgstore "messenger-native/backend/internal/providers/messenger/storage/messages"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"net/http"
	"strconv"
	"strings"
	"time"
)

type messengerContactItem struct {
	ID             string `json:"id"`
	Name           string `json:"name"`
	AvatarURL      string `json:"avatarURL"`
	HasThread      bool   `json:"hasThread"`
	LastActivityMs int64  `json:"lastActivityMs"`
}

type messengerGroupItem struct {
	ID          string `json:"id"`
	Title       string `json:"title"`
	AvatarURL   string `json:"avatarURL"`
	MemberCount int    `json:"memberCount"`
	UpdatedAt   int64  `json:"updatedAt"`
}

type messengerContactsDirectory struct {
	Contacts []messengerContactItem `json:"contacts"`
	Groups   []messengerGroupItem   `json:"groups"`
}

func registerContactsRoute(mux *http.ServeMux, state *messengerRuntime, db *sql.DB) {
	mux.HandleFunc("GET /v1/contacts", func(w http.ResponseWriter, r *http.Request) {
		if db == nil {
			http.Error(w, "database unavailable", http.StatusServiceUnavailable)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()

		refresh := r.URL.Query().Get("refresh") == "1"
		var selfID string
		if state != nil {
			state.mu.RLock()
			client, status, userID := state.client, state.status, state.userID
			state.mu.RUnlock()
			if userID > 0 {
				selfID = strconv.FormatInt(userID, 10)
			}
			if client != nil && status == "connected" && userID > 0 {
				if refresh {
					state.hydrationMu.Lock()
					if state.bulkContactsSyncedUserID == userID {
						state.bulkContactsSyncedUserID = 0
					}
					state.hydrationMu.Unlock()
				}
				hydrateBulkContactsOnce(ctx, state, client, userID)
			}
		}

		directory, err := queryMessengerContactsDirectory(ctx, db, selfID)
		if err != nil {
			log.Printf("messenger_contacts_query error=%v", err)
			http.Error(w, "failed to load contacts", http.StatusInternalServerError)
			return
		}
		writeJSON(w, directory)
	})
}

func queryMessengerContactsDirectory(ctx context.Context, db *sql.DB, selfID string) (messengerContactsDirectory, error) {
	directory := messengerContactsDirectory{
		Contacts: []messengerContactItem{},
		Groups:   []messengerGroupItem{},
	}

	hasContacts, err := msgstore.TableExistsInDB(ctx, db, "contacts")
	if err != nil {
		return directory, err
	}
	hasThreads, err := msgstore.TableExistsInDB(ctx, db, "threads")
	if err != nil {
		return directory, err
	}

	if hasContacts {
		contactsQuery := `
			SELECT c.id, c.name, c.avatar_url, 0 AS has_thread, 0 AS last_activity_ms
			FROM contacts c
			WHERE c.id != '' AND TRIM(c.name) != '' AND (? = '' OR c.id != ?)
			ORDER BY c.name COLLATE NOCASE ASC, c.id ASC`
		if hasThreads {
			contactsQuery = `
				SELECT c.id, c.name, c.avatar_url,
				       CASE WHEN t.id IS NOT NULL THEN 1 ELSE 0 END AS has_thread,
				       COALESCE(t.updated_at, 0) AS last_activity_ms
				FROM contacts c
				LEFT JOIN threads t ON t.id = c.id AND t.is_group = 0
				WHERE c.id != '' AND TRIM(c.name) != '' AND (? = '' OR c.id != ?)
				ORDER BY c.name COLLATE NOCASE ASC, c.id ASC`
		}
		rows, qErr := db.QueryContext(ctx, contactsQuery, selfID, selfID)
		if qErr != nil {
			return directory, qErr
		}
		for rows.Next() {
			var item messengerContactItem
			var hasThreadInt int
			if scanErr := rows.Scan(&item.ID, &item.Name, &item.AvatarURL, &hasThreadInt, &item.LastActivityMs); scanErr != nil {
				_ = rows.Close()
				return directory, scanErr
			}
			item.Name = strings.TrimSpace(item.Name)
			item.HasThread = hasThreadInt != 0
			directory.Contacts = append(directory.Contacts, item)
		}
		if rowErr := rows.Err(); rowErr != nil {
			_ = rows.Close()
			return directory, rowErr
		}
		_ = rows.Close()
	}

	if hasThreads {
		hasParticipants, pErr := msgstore.TableExistsInDB(ctx, db, "thread_participants")
		if pErr != nil {
			return directory, pErr
		}
		hasAvatarURL := schema.TableColumnExists(ctx, db, "threads", "avatar_url")
		avatarExpr := `''`
		if hasAvatarURL {
			avatarExpr = `COALESCE(t.avatar_url, '')`
		}
		memberCountExpr := `0`
		if hasParticipants {
			memberCountExpr = `(SELECT COUNT(*) FROM thread_participants p WHERE p.thread_id = t.id)`
		}

		titleExpr := `COALESCE(NULLIF(TRIM(t.title), ''), t.id)`
		var args []any
		if hasParticipants && hasContacts {
			titleExpr = `COALESCE(
				NULLIF(TRIM(t.title), ''),
				NULLIF((SELECT GROUP_CONCAT(COALESCE(NULLIF(p.nickname, ''), NULLIF(pc.name, '')), ', ')
					FROM thread_participants p
					LEFT JOIN contacts pc ON pc.id = p.contact_id
					WHERE p.thread_id = t.id
					  AND (? = '' OR p.contact_id != ?)
					  AND COALESCE(NULLIF(p.nickname, ''), NULLIF(pc.name, '')) != ''), ''),
				t.id
			)`
			args = []any{selfID, selfID}
		}

		groupsQuery := `
			SELECT t.id, ` + titleExpr + ` AS title, ` + avatarExpr + ` AS avatar_url, ` + memberCountExpr + ` AS member_count, t.updated_at
			FROM threads t
			WHERE t.is_group = 1
			ORDER BY t.updated_at DESC, t.id ASC`

		rows, qErr := db.QueryContext(ctx, groupsQuery, args...)
		if qErr != nil {
			return directory, qErr
		}
		for rows.Next() {
			var group messengerGroupItem
			if scanErr := rows.Scan(&group.ID, &group.Title, &group.AvatarURL, &group.MemberCount, &group.UpdatedAt); scanErr != nil {
				_ = rows.Close()
				return directory, scanErr
			}
			group.Title = strings.TrimSpace(group.Title)
			directory.Groups = append(directory.Groups, group)
		}
		if rowErr := rows.Err(); rowErr != nil {
			_ = rows.Close()
			return directory, rowErr
		}
		_ = rows.Close()
	}

	return directory, nil
}
