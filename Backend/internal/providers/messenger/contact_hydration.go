package messenger

import (
	"context"
	"database/sql"
	msgstore "messenger-native/backend/internal/providers/messenger/storage/messages"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/types"
	"go.mau.fi/whatsmeow"
	waTypes "go.mau.fi/whatsmeow/types"
)

const contactHydrationCooldown = 10 * time.Minute

func persistSelfContact(ctx context.Context, db *sql.DB, account types.UserInfo) {
	if db == nil || account == nil || account.GetFBID() <= 0 {
		return
	}
	id := strconv.FormatInt(account.GetFBID(), 10)
	name := strings.TrimSpace(account.GetName())
	avatar := strings.TrimSpace(account.GetAvatarURL())
	_, _ = db.ExecContext(ctx, `INSERT INTO contacts (id, name, avatar_url) VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET name=CASE WHEN excluded.name='' THEN contacts.name ELSE excluded.name END, avatar_url=CASE WHEN excluded.avatar_url='' THEN contacts.avatar_url ELSE excluded.avatar_url END`, id, name, avatar)
}

func resetHydrationCooldowns(state *messengerRuntime) {
	if state == nil {
		return
	}
	state.hydrationMu.Lock()
	state.hydratedContacts = nil
	state.hydratedGroups = nil
	state.bulkContactsSyncedUserID = 0
	state.joinedGroupsSyncedUserID = 0
	state.hydrationMu.Unlock()
}

func queryPendingContactIDs(ctx context.Context, db *sql.DB, hydrated map[int64]time.Time, now time.Time, limit int) ([]int64, error) {
	hasHybrid := false
	if ok, err := msgstore.TableExistsInDB(ctx, db, "hybrid_thread_mappings"); err == nil {
		hasHybrid = ok
	}
	hybridUnion := ""
	if hasHybrid {
		hybridUnion = `
			UNION ALL
			SELECT hm.fb_thread_key AS candidate_id, t.updated_at AS sort_ts, 0 AS prio
			FROM hybrid_thread_mappings hm
			JOIN threads t ON t.id = hm.wa_thread_jid
			LEFT JOIN contacts c ON c.id = hm.fb_thread_key
			WHERE t.is_group = 0 AND hm.fb_thread_key != ''
			  AND (c.id IS NULL OR c.name = '' OR c.avatar_url = '')`
	}
	e2eeFilter := ""
	if colRows, colErr := db.QueryContext(ctx, `PRAGMA table_info(threads)`); colErr == nil {
		for colRows.Next() {
			var cid int
			var name, ctype string
			var notnull int
			var dflt sql.NullString
			var pk int
			if colRows.Scan(&cid, &name, &ctype, &notnull, &dflt, &pk) == nil && name == "is_e2ee" {
				e2eeFilter = " AND t.is_e2ee = 0"
				break
			}
		}
		_ = colRows.Close()
	}
	// Fetch a broad window (LIMIT 200) before filtering cooldowns so unresolved IDs in the top 20 never starve older threads.
	// Note: 1:1 E2EE threads (is_e2ee = 1) use Armadillo Thread JIDs as threads.id, not Facebook User IDs,
	// so we skip t.id for is_e2ee = 1 and resolve via hybrid_thread_mappings, thread_participants, or messages.sender_id.
	query := `
		SELECT candidate_id FROM (
			SELECT t.id AS candidate_id, t.updated_at AS sort_ts, 0 AS prio
			FROM threads t
			LEFT JOIN contacts c ON c.id = t.id
			WHERE t.is_group = 0` + e2eeFilter + `
			  AND (t.title = '' OR COALESCE(NULLIF(t.avatar_url, ''), NULLIF(c.avatar_url, '')) IS NULL)` + hybridUnion + `
			UNION ALL
			SELECT p.contact_id AS candidate_id, 0 AS sort_ts, 1 AS prio
			FROM thread_participants p
			LEFT JOIN contacts c ON c.id = p.contact_id
			WHERE p.contact_id != ''
			  AND (c.id IS NULL OR c.name = '' OR c.avatar_url = '')
			UNION ALL
			SELECT m.sender_id AS candidate_id, MAX(m.timestamp) AS sort_ts, 2 AS prio
			FROM messages m
			LEFT JOIN contacts c ON c.id = m.sender_id
			WHERE m.sender_id != ''
			  AND (c.id IS NULL OR c.name = '' OR c.avatar_url = '')
			GROUP BY m.sender_id
		)
		GROUP BY candidate_id
		ORDER BY MIN(prio) ASC, MAX(sort_ts) DESC
		LIMIT 200`
	rows, err := db.QueryContext(ctx, query)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var pending []int64
	for rows.Next() {
		var rawID string
		if err := rows.Scan(&rawID); err != nil {
			continue
		}
		parsedID, err := strconv.ParseInt(strings.TrimSpace(rawID), 10, 64)
		if err != nil || parsedID <= 0 {
			continue
		}
		if hydrated != nil {
			if lastAttempt, ok := hydrated[parsedID]; ok && now.Sub(lastAttempt) < contactHydrationCooldown {
				continue
			}
		}
		pending = append(pending, parsedID)
		if limit > 0 && len(pending) >= limit {
			break
		}
	}
	return pending, rows.Err()
}

func hydrateMissingContactsAsync(state *messengerRuntime) {
	if state == nil || state.db == nil {
		return
	}
	state.hydrationMu.Lock()
	if state.hydratingContacts {
		state.hydrationMu.Unlock()
		return
	}
	state.hydratingContacts = true
	state.hydrationMu.Unlock()
	defer func() {
		state.hydrationMu.Lock()
		state.hydratingContacts = false
		state.hydrationMu.Unlock()
	}()

	// Debounce rapid burst table updates so we coalesce contact and E2EE group queries.
	time.Sleep(300 * time.Millisecond)

	state.mu.RLock()
	client, status, userID, waClient := state.client, state.status, state.userID, state.waClient
	state.mu.RUnlock()
	if client == nil || status != "connected" || userID <= 0 {
		return
	}

	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()

	// Step 1: Hydrate E2EE groups in bulk via GetJoinedGroups once per session, then fallback per-group via GetGroupInfo.
	if waClient != nil && waClient.IsConnected() {
		hydrateE2EEJoinedGroups(ctx, state, waClient, userID)
		hydrateE2EEGroupMetadata(ctx, state, waClient)
	}

	// Step 2: Bulk contact directory fetch once per session/force-sync.
	hydrateBulkContactsOnce(ctx, state, client, userID)

	// Step 3: Hydrate missing contacts one-by-one via GetContactsFullTask (matching mautrix-meta userinfo.go).
	for pass := 0; pass < 4; pass++ {
		if ctx.Err() != nil {
			return
		}
		now := time.Now()
		state.hydrationMu.Lock()
		if state.hydratedContacts == nil {
			state.hydratedContacts = make(map[int64]time.Time)
		}
		pendingIDs, err := queryPendingContactIDs(ctx, state.db, state.hydratedContacts, now, 25)
		for _, id := range pendingIDs {
			state.hydratedContacts[id] = now
		}
		state.hydrationMu.Unlock()
		if err != nil || len(pendingIDs) == 0 {
			return
		}

		for _, contactID := range pendingIDs {
			if ctx.Err() != nil {
				return
			}
			batch, execErr := client.ExecuteTasks(ctx, &socket.GetContactsFullTask{ContactID: contactID})
			if execErr != nil {
				state.recordDiagnosticError("contact_hydration", execErr)
				continue
			}
			if batch != nil {
				_ = persistTable(ctx, state.db, batch, state.events)
			}
			select {
			case <-time.After(40 * time.Millisecond):
			case <-ctx.Done():
				return
			}
		}
	}
}

func hydrateBulkContactsOnce(ctx context.Context, state *messengerRuntime, client *messagix.Client, userID int64) {
	state.hydrationMu.Lock()
	alreadyDone := state.bulkContactsSyncedUserID == userID
	if !alreadyDone {
		state.bulkContactsSyncedUserID = userID
	}
	state.hydrationMu.Unlock()
	if alreadyDone {
		return
	}
	batch, err := client.ExecuteTasks(ctx, &socket.GetContactsTask{Limit: 500})
	if err != nil {
		state.recordDiagnosticError("bulk_contacts", err)
		return
	}
	if batch != nil {
		_ = persistTable(ctx, state.db, batch, state.events)
	}
}

func hydrateE2EEJoinedGroups(ctx context.Context, state *messengerRuntime, waClient *whatsmeow.Client, userID int64) {
	state.hydrationMu.Lock()
	alreadyDone := state.joinedGroupsSyncedUserID == userID
	if !alreadyDone {
		state.joinedGroupsSyncedUserID = userID
	}
	state.hydrationMu.Unlock()
	if alreadyDone {
		return
	}
	groups, err := waClient.GetJoinedGroups(ctx)
	if err != nil {
		state.recordDiagnosticError("wa_joined_groups", err)
		return
	}
	if len(groups) == 0 {
		return
	}
	tx, err := state.db.BeginTx(ctx, nil)
	if err != nil {
		return
	}
	defer tx.Rollback()
	changed := false
	for _, info := range groups {
		if info == nil || info.JID.User == "" {
			continue
		}
		groupStr := info.JID.User
		if name := strings.TrimSpace(info.Name); name != "" {
			if res, uErr := tx.ExecContext(ctx, `UPDATE threads SET title=? WHERE id=? AND title=''`, name, groupStr); uErr == nil {
				if n, _ := res.RowsAffected(); n > 0 {
					changed = true
				}
			}
		}
		for _, member := range info.Participants {
			if member.JID.User != "" {
				if res, iErr := tx.ExecContext(ctx, `INSERT OR IGNORE INTO thread_participants (thread_id, contact_id, nickname) VALUES (?, ?, '')`, groupStr, member.JID.User); iErr == nil {
					if n, _ := res.RowsAffected(); n > 0 {
						changed = true
					}
				}
			}
		}
		if changed {
			_, _ = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, groupStr)
		}
	}
	if err := tx.Commit(); err == nil && changed && state.events != nil {
		state.events.Notify()
	}
}

func hydrateE2EEGroupMetadata(ctx context.Context, state *messengerRuntime, waClient *whatsmeow.Client) {
	rows, err := state.db.QueryContext(ctx, `
		SELECT t.id
		FROM threads t
		WHERE t.is_e2ee = 1 AND t.is_group = 1
		  AND (t.title = '' OR NOT EXISTS (SELECT 1 FROM thread_participants p WHERE p.thread_id = t.id))
		ORDER BY t.updated_at DESC
		LIMIT 20`)
	if err != nil {
		return
	}
	var candidateGroups []int64
	now := time.Now()
	state.hydrationMu.Lock()
	if state.hydratedGroups == nil {
		state.hydratedGroups = make(map[int64]time.Time)
	}
	for rows.Next() {
		var rawID string
		if scanErr := rows.Scan(&rawID); scanErr != nil {
			continue
		}
		parsedID, parseErr := strconv.ParseInt(strings.TrimSpace(rawID), 10, 64)
		if parseErr != nil || parsedID <= 0 {
			continue
		}
		if lastAttempt, ok := state.hydratedGroups[parsedID]; ok && now.Sub(lastAttempt) < contactHydrationCooldown {
			continue
		}
		state.hydratedGroups[parsedID] = now
		candidateGroups = append(candidateGroups, parsedID)
	}
	_ = rows.Close()
	state.hydrationMu.Unlock()

	for _, groupID := range candidateGroups {
		if ctx.Err() != nil {
			return
		}
		groupStr := strconv.FormatInt(groupID, 10)
		info, err := waClient.GetGroupInfo(ctx, waTypes.NewJID(groupStr, waTypes.GroupServer))
		if err != nil {
			state.recordDiagnosticError("wa_group_info", err)
			continue
		}
		if info == nil {
			continue
		}
		tx, err := state.db.BeginTx(ctx, nil)
		if err != nil {
			continue
		}
		changed := false
		if name := strings.TrimSpace(info.Name); name != "" {
			_, _ = tx.ExecContext(ctx, `UPDATE threads SET title=? WHERE id=? AND title=''`, name, groupStr)
			changed = true
		}
		for _, member := range info.Participants {
			if member.JID.User != "" {
				_, _ = tx.ExecContext(ctx, `INSERT OR IGNORE INTO thread_participants (thread_id, contact_id, nickname) VALUES (?, ?, '')`, groupStr, member.JID.User)
				changed = true
			}
		}
		if changed {
			_, _ = tx.ExecContext(ctx, `INSERT INTO sync_events (thread_id) VALUES (?)`, groupStr)
		}
		if err := tx.Commit(); err == nil && changed && state.events != nil {
			state.events.Notify()
		}
	}
}
