package messenger

import (
	"context"
	"database/sql"
	"messenger-native/backend/internal/providers/messenger/mapping"
	"net/http"
	"strconv"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
)

// resolveSelfAvatar only consults the signed-in account's contact.
func resolveSelfAvatar(ctx context.Context, db *sql.DB, userID int64, current string) string {
	if userID <= 0 {
		return ""
	}
	var stored string
	_ = db.QueryRowContext(ctx, `SELECT avatar_url FROM contacts WHERE id=?`, strconv.FormatInt(userID, 10)).Scan(&stored)
	return mapping.AvatarURLForDisplay(current, stored)
}

func registerProfileRoute(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/profile", func(w http.ResponseWriter, r *http.Request) {
		// Serialize hydration with login/logout so an old account cannot write into a new account.
		state.loginMu.Lock()
		defer state.loginMu.Unlock()
		state.mu.RLock()
		id, current, client, db, name := state.userID, state.avatarURL, state.client, state.db, state.name
		state.mu.RUnlock()
		if id <= 0 || strconv.FormatInt(id, 10) != accountIDFromContext(r.Context()) {
			http.Error(w, "account changed", http.StatusConflict)
			return
		}
		avatar := resolveSelfAvatar(r.Context(), db, id, current)
		if (avatar == "" || r.URL.Query().Get("refresh") == "1") && client != nil {
			ctx, cancel := context.WithTimeout(r.Context(), 10*time.Second)
			defer cancel()
			batch, err := client.ExecuteTasks(ctx, &socket.GetContactsFullTask{ContactID: id})
			if err == nil && batch != nil {
				if err = persistTable(ctx, db, batch, state.events); err == nil {
					var fresh string
					_ = db.QueryRowContext(ctx, `SELECT avatar_url FROM contacts WHERE id=?`, strconv.FormatInt(id, 10)).Scan(&fresh)
					if valid := mapping.AvatarURLForDisplay(fresh); valid != "" {
						avatar = valid
					}
				}
			}
		}
		if avatar != "" {
			state.mu.Lock()
			if state.userID == id {
				state.avatarURL = avatar
			}
			state.mu.Unlock()
		}
		writeJSON(w, map[string]string{"accountID": strconv.FormatInt(id, 10), "name": name, "avatarURL": avatar})
	})
}
