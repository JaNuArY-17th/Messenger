package messenger

import (
	"database/sql"
	"fmt"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"net/http"
)

// registerThreadParticipantsRoute serves the locally synced group member list.
//
// Data source: thread_participants, populated from the official Messenger sync
// tables (LSAddParticipantIdToGroupThread / LSVerifyContactParticipantExist for
// membership, LSRemoveParticipantFromThread / LSRemoveAllParticipantsForThread
// for departures, LSUpdateThreadParticipantAdminStatus for admin state).
//
// Admin status may be unknown until Messenger reports it: is_admin NULL is
// serialized as JSON null rather than guessed as false, so the UI never claims
// a role the server has not confirmed.
func registerThreadParticipantsRoute(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/threads/{threadID}/participants", func(w http.ResponseWriter, r *http.Request) {
		var isGroup int
		if err := state.db.QueryRowContext(r.Context(), `SELECT is_group FROM threads WHERE id=?`, r.PathValue("threadID")).Scan(&isGroup); err != nil {
			if err == sql.ErrNoRows {
				http.Error(w, "thread not found", http.StatusNotFound)
			} else {
				http.Error(w, "database read failed", http.StatusInternalServerError)
			}
			return
		}
		if isGroup == 0 {
			http.Error(w, "participants are only available in group conversations", http.StatusUnprocessableEntity)
			return
		}
		adminSelect := `NULL`
		if schema.TableColumnExists(r.Context(), state.db, "thread_participants", "is_admin") {
			adminSelect = `p.is_admin`
		}
		query := fmt.Sprintf(`SELECT p.contact_id,
			COALESCE(NULLIF(p.nickname, ''), NULLIF(c.name, ''), ''),
			COALESCE(p.nickname, ''), COALESCE(c.name,''),
			COALESCE(c.avatar_url, ''),
			%s
			FROM thread_participants p
			LEFT JOIN contacts c ON c.id = p.contact_id
			WHERE p.thread_id = ?
			ORDER BY COALESCE(NULLIF(p.nickname, ''), NULLIF(c.name, ''), p.contact_id) COLLATE NOCASE, p.contact_id`, adminSelect)
		// Read self identity before opening the member cursor so the two
		// queries do not hold two pooled connections at once.
		var selfID string
		_ = state.db.QueryRowContext(r.Context(), `SELECT value FROM backend_meta WHERE key='messenger_user_id'`).Scan(&selfID)
		rows, err := state.db.QueryContext(r.Context(), query, r.PathValue("threadID"))
		if err != nil {
			http.Error(w, "database read failed", http.StatusInternalServerError)
			return
		}
		defer rows.Close()
		type participantOut struct {
			ContactID   string `json:"contactID"`
			Name        string `json:"name"`
			ProfileName string `json:"profileName"`
			Nickname    string `json:"nickname"`
			AvatarURL   string `json:"avatarURL"`
			IsAdmin     *bool  `json:"isAdmin"`
			IsSelf      bool   `json:"isSelf"`
		}
		participants := make([]participantOut, 0)
		for rows.Next() {
			var (
				contactID, name, nickname, profileName, avatarURL string
				isAdmin                                           sql.NullInt64
			)
			if err := rows.Scan(&contactID, &name, &nickname, &profileName, &avatarURL, &isAdmin); err != nil {
				http.Error(w, "database read failed", http.StatusInternalServerError)
				return
			}
			out := participantOut{
				ContactID: contactID,
				Name:      name,
				Nickname:  nickname, ProfileName: profileName,
				AvatarURL: avatarURL,
				IsSelf:    selfID != "" && contactID == selfID,
			}
			if isAdmin.Valid {
				value := isAdmin.Int64 == 1
				out.IsAdmin = &value
			}
			participants = append(participants, out)
		}
		if err := rows.Err(); err != nil {
			http.Error(w, "database read failed", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]any{"threadID": r.PathValue("threadID"), "participants": participants})
	})
}
