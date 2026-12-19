package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
)

// The pinned mautrix-meta does not yet expose this task. The wire format is
// documented by meta-extra v0.260910.0 (SetThreadNicknameTask).
type setThreadNicknameTask struct {
	ThreadKey string `json:"thread_key"`
	ContactID int64  `json:"contact_id"`
	Nickname  string `json:"nickname"`
	SyncGroup int64  `json:"sync_group"`
}

func (*setThreadNicknameTask) GetLabel() string        { return "44" }
func (t *setThreadNicknameTask) Create() (any, string) { return t, "thread_participant_nickname" }

var _ socket.Task = (*setThreadNicknameTask)(nil)

type nicknameMember struct {
	ContactID string `json:"contactID"`
	Name      string `json:"name"`
	Nickname  string `json:"nickname"`
	AvatarURL string `json:"avatarURL"`
	IsSelf    bool   `json:"isSelf"`
}

func nicknameMembers(ctx context.Context, state *messengerRuntime, id string) ([]nicknameMember, bool, error) {
	var group, encrypted bool
	if err := state.db.QueryRowContext(ctx, `SELECT is_group, is_e2ee FROM threads WHERE id=?`, id).Scan(&group, &encrypted); err != nil {
		return nil, false, err
	}
	state.mu.RLock()
	self := state.userID
	state.mu.RUnlock()
	if self <= 0 {
		return nil, false, nil
	}
	var memberQuery string
	var args []any
	if group {
		memberQuery = `SELECT contact_id AS id FROM thread_participants WHERE thread_id=?`
		args = []any{id}
	} else {
		peer, err := directThreadPeer(ctx, state, id)
		if err != nil {
			return nil, false, nil
		}
		memberQuery = `SELECT ? AS id UNION SELECT ?`
		args = []any{strconv.FormatInt(self, 10), strconv.FormatInt(peer, 10)}
	}
	query := `WITH members AS (` + memberQuery + `)
		SELECT m.id, COALESCE(c.name,''), COALESCE(c.avatar_url,''), COALESCE(p.nickname,'')
		FROM members m LEFT JOIN contacts c ON c.id=m.id
		LEFT JOIN thread_participants p ON p.contact_id=m.id AND p.thread_id=? ORDER BY m.id`
	args = append(args, id)
	rows, err := state.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, false, err
	}
	defer rows.Close()
	members := make([]nicknameMember, 0)
	for rows.Next() {
		var m nicknameMember
		if err := rows.Scan(&m.ContactID, &m.Name, &m.AvatarURL, &m.Nickname); err != nil {
			return nil, false, err
		}
		if n, err := strconv.ParseInt(m.ContactID, 10, 64); err != nil || n <= 0 {
			continue
		}
		m.IsSelf = m.ContactID == strconv.FormatInt(self, 10)
		members = append(members, m)
	}
	if err := rows.Err(); err != nil {
		return nil, false, err
	}
	hasSelf := false
	for _, member := range members {
		if member.IsSelf {
			hasSelf = true
			break
		}
	}
	return members, !encrypted && hasSelf && len(members) > 1, nil
}

func nicknameThreadKey(ctx context.Context, state *messengerRuntime, id string) (int64, error) {
	key, err := strconv.ParseInt(id, 10, 64)
	if err != nil || key <= 0 {
		return 0, sql.ErrNoRows
	}
	if mapped, _ := threadMappingExists(ctx, state, id); mapped != "" {
		key, err = strconv.ParseInt(mapped, 10, 64)
		if err != nil || key <= 0 {
			return 0, sql.ErrNoRows
		}
	}
	return key, nil
}

func registerThreadNicknameRoutes(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/threads/{threadID}/nicknames", func(w http.ResponseWriter, r *http.Request) {
		members, supported, err := nicknameMembers(r.Context(), state, r.PathValue("threadID"))
		if err != nil {
			http.Error(w, "thread unavailable", http.StatusNotFound)
			return
		}
		if members == nil {
			members = []nicknameMember{}
		}
		writeJSON(w, map[string]any{"supported": supported, "participants": members})
	})
	mux.HandleFunc("PUT /v1/threads/{threadID}/nicknames/{contactID}", func(w http.ResponseWriter, r *http.Request) {
		id, contact := r.PathValue("threadID"), r.PathValue("contactID")
		cid, err := strconv.ParseInt(contact, 10, 64)
		var command struct {
			Nickname *string `json:"nickname"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 2048)
		if err != nil || cid <= 0 || json.NewDecoder(r.Body).Decode(&command) != nil || command.Nickname == nil {
			http.Error(w, "invalid nickname request", http.StatusBadRequest)
			return
		}
		nickname := strings.TrimSpace(*command.Nickname)
		if !utf8.ValidString(nickname) || utf8.RuneCountInString(nickname) > 100 || strings.ContainsAny(nickname, "\x00\r\n") {
			http.Error(w, "invalid nickname", http.StatusBadRequest)
			return
		}
		state.nicknameMu.Lock()
		defer state.nicknameMu.Unlock()
		members, supported, err := nicknameMembers(r.Context(), state, id)
		if err != nil {
			http.Error(w, "thread unavailable", http.StatusNotFound)
			return
		}
		if !supported {
			http.Error(w, "nicknames unavailable for this conversation", http.StatusUnprocessableEntity)
			return
		}
		found := false
		for _, m := range members {
			if m.ContactID == contact {
				found = true
				break
			}
		}
		if !found {
			http.Error(w, "participant unavailable", http.StatusNotFound)
			return
		}
		key, err := nicknameThreadKey(r.Context(), state, id)
		if err != nil {
			http.Error(w, "thread unavailable", http.StatusUnprocessableEntity)
			return
		}
		state.mu.RLock()
		client, status, executor := state.client, state.status, state.threadMgmtTaskExecutor
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		if executor == nil {
			executor = client
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		response, err := executor.ExecuteTasks(ctx, &setThreadNicknameTask{ThreadKey: strconv.FormatInt(key, 10), ContactID: cid, Nickname: nickname, SyncGroup: 1})
		if err != nil || (response != nil && len(response.LSHandleFailedTask) > 0) {
			http.Error(w, "Messenger rejected nickname update", http.StatusBadGateway)
			return
		}
		state.clientEventMu.Lock()
		defer state.clientEventMu.Unlock()
		state.mu.RLock()
		current := state.client == client
		state.mu.RUnlock()
		if !current {
			http.Error(w, "account changed", http.StatusConflict)
			return
		}
		if response != nil {
			if err := persistTableWithRemap(ctx, state.db, response, state.backfill.snapshotRemap(), state.events); err != nil {
				http.Error(w, "nickname sent but sync failed", http.StatusInternalServerError)
				return
			}
		}
		if err := storeThreadNickname(ctx, state, id, contact, nickname); err != nil {
			http.Error(w, "nickname sent but local update failed", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]string{"state": "updated", "nickname": nickname})
	})
	mux.HandleFunc("POST /v1/threads/{threadID}/nicknames/refresh", func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("threadID")
		state.nicknameMu.Lock()
		defer state.nicknameMu.Unlock()
		_, supported, err := nicknameMembers(r.Context(), state, id)
		if err != nil {
			http.Error(w, "thread unavailable", http.StatusNotFound)
			return
		}
		if !supported {
			http.Error(w, "nicknames unavailable for this conversation", http.StatusUnprocessableEntity)
			return
		}
		key, err := nicknameThreadKey(r.Context(), state, id)
		if err != nil {
			http.Error(w, "thread unavailable", http.StatusUnprocessableEntity)
			return
		}
		state.mu.RLock()
		client, status, executor := state.client, state.status, state.threadMgmtTaskExecutor
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		if executor == nil {
			executor = client
		}
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		batch, err := executor.ExecuteTasks(ctx, &socket.FetchAdditionalThreadData{ThreadKey: key})
		if err != nil || batch == nil || len(batch.LSHandleFailedTask) > 0 {
			http.Error(w, "nickname refresh failed", http.StatusBadGateway)
			return
		}
		state.clientEventMu.Lock()
		defer state.clientEventMu.Unlock()
		state.mu.RLock()
		current := state.client == client
		state.mu.RUnlock()
		if !current {
			http.Error(w, "account changed", http.StatusConflict)
			return
		}
		changed := false
		// Only a fresh participant record is authoritative for clearing a nickname.
		for _, participant := range batch.LSAddParticipantIdToGroupThread {
			if participant.ThreadKey != key || participant.ContactId <= 0 {
				continue
			}
			contact := strconv.FormatInt(participant.ContactId, 10)
			var old string
			err := state.db.QueryRowContext(ctx, `SELECT nickname FROM thread_participants WHERE thread_id=? AND contact_id=?`, id, contact).Scan(&old)
			if err != nil && err != sql.ErrNoRows {
				http.Error(w, "nickname read failed", 500)
				return
			}
			nick := strings.TrimSpace(participant.Nickname)
			if old != nick {
				if err := storeThreadNickname(ctx, state, id, contact, nick); err != nil {
					http.Error(w, "nickname update failed", 500)
					return
				}
				changed = true
			}
		}
		writeJSON(w, map[string]bool{"changed": changed})
	})
}

func storeThreadNickname(ctx context.Context, state *messengerRuntime, id, contact, nickname string) error {
	return persistLocalThreadMutation(ctx, state.db, state.events, id, func(tx *sql.Tx) error {
		_, err := tx.ExecContext(ctx, `INSERT INTO thread_participants(thread_id,contact_id,nickname) VALUES(?,?,?) ON CONFLICT(thread_id,contact_id) DO UPDATE SET nickname=excluded.nickname`, id, contact, nickname)
		return err
	})
}
