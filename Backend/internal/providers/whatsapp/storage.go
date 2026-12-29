package whatsapp

import (
	"database/sql"
	"encoding/json"
	"errors"
	"sort"
	"strings"
	"time"

	"go.mau.fi/whatsmeow/types"
)

const (
	configKeyAccount             = "active_account_id"
	configKeyDefaultDisappearing = "default_disappearing_seconds"
	configKeySyncState           = "history_sync_state"
	configKeyBlocklistDHash      = "blocklist_dhash"
)

func initWhatsAppSchema(db *sql.DB) error {
	stmts := []string{
		`CREATE TABLE IF NOT EXISTS whatsapp_config (
			key TEXT PRIMARY KEY,
			value TEXT NOT NULL
		)`,
		`CREATE TABLE IF NOT EXISTS whatsapp_sessions (
			account_id TEXT PRIMARY KEY,
			jid TEXT NOT NULL,
			lid TEXT NOT NULL DEFAULT '',
			phone TEXT NOT NULL DEFAULT '',
			display_name TEXT NOT NULL DEFAULT '',
			push_name TEXT NOT NULL DEFAULT '',
			updated_at INTEGER NOT NULL
		)`,
		`CREATE TABLE IF NOT EXISTS whatsapp_contacts (
			account_id TEXT NOT NULL,
			jid TEXT NOT NULL,
			lid TEXT NOT NULL DEFAULT '',
			phone TEXT NOT NULL DEFAULT '',
			full_name TEXT NOT NULL DEFAULT '',
			first_name TEXT NOT NULL DEFAULT '',
			push_name TEXT NOT NULL DEFAULT '',
			business_name TEXT NOT NULL DEFAULT '',
			updated_at INTEGER NOT NULL,
			PRIMARY KEY (account_id, jid)
		)`,
		`CREATE TABLE IF NOT EXISTS whatsapp_threads (
			account_id TEXT NOT NULL,
			thread_id TEXT NOT NULL,
			lid TEXT NOT NULL DEFAULT '',
			phone TEXT NOT NULL DEFAULT '',
			title TEXT NOT NULL,
			type TEXT NOT NULL,
			avatar_url TEXT NOT NULL DEFAULT '',
			is_pinned INTEGER NOT NULL DEFAULT 0,
			is_muted INTEGER NOT NULL DEFAULT 0,
			mute_until INTEGER NOT NULL DEFAULT 0,
			is_archived INTEGER NOT NULL DEFAULT 0,
			is_unread INTEGER NOT NULL DEFAULT 0,
			unread_count INTEGER NOT NULL DEFAULT 0,
			member_count INTEGER NOT NULL DEFAULT 0,
			ephemeral_seconds INTEGER NOT NULL DEFAULT 0,
			is_parent_community INTEGER NOT NULL DEFAULT 0,
			linked_parent_id TEXT NOT NULL DEFAULT '',
			is_default_subgroup INTEGER NOT NULL DEFAULT 0,
			is_announce INTEGER NOT NULL DEFAULT 0,
			is_locked INTEGER NOT NULL DEFAULT 0,
			is_join_approval INTEGER NOT NULL DEFAULT 0,
			member_add_mode TEXT NOT NULL DEFAULT '',
			topic TEXT NOT NULL DEFAULT '',
			last_message_id TEXT NOT NULL DEFAULT '',
			last_message_preview TEXT NOT NULL DEFAULT '',
			last_message_timestamp INTEGER NOT NULL DEFAULT 0,
			last_message_from_me INTEGER NOT NULL DEFAULT 0,
			label_ids_json TEXT NOT NULL DEFAULT '[]',
			payload_json TEXT NOT NULL DEFAULT '{}',
			PRIMARY KEY (account_id, thread_id)
		)`,
		`CREATE INDEX IF NOT EXISTS idx_wa_threads_order ON whatsapp_threads (account_id, is_pinned DESC, last_message_timestamp DESC)`,
		`CREATE TABLE IF NOT EXISTS whatsapp_messages (
			account_id TEXT NOT NULL,
			thread_id TEXT NOT NULL,
			msg_id TEXT NOT NULL,
			server_id INTEGER NOT NULL DEFAULT 0,
			sender_id TEXT NOT NULL,
			sender_lid TEXT NOT NULL DEFAULT '',
			sender_name TEXT NOT NULL DEFAULT '',
			is_outgoing INTEGER NOT NULL DEFAULT 0,
			timestamp INTEGER NOT NULL,
			text TEXT NOT NULL DEFAULT '',
			message_type TEXT NOT NULL DEFAULT 'text',
			is_starred INTEGER NOT NULL DEFAULT 0,
			is_kept INTEGER NOT NULL DEFAULT 0,
			is_revoked INTEGER NOT NULL DEFAULT 0,
			is_view_once INTEGER NOT NULL DEFAULT 0,
			view_once_unavailable INTEGER NOT NULL DEFAULT 0,
			message_secret BLOB,
			poll_options_json TEXT NOT NULL DEFAULT '[]',
			raw_proto BLOB,
			payload_json TEXT NOT NULL,
			PRIMARY KEY (account_id, thread_id, msg_id)
		)`,
		`CREATE INDEX IF NOT EXISTS idx_wa_messages_thread_ts_id ON whatsapp_messages (account_id, thread_id, timestamp DESC, msg_id DESC)`,
		`CREATE INDEX IF NOT EXISTS idx_wa_messages_server_id ON whatsapp_messages (account_id, thread_id, server_id)`,
		`CREATE INDEX IF NOT EXISTS idx_wa_messages_starred ON whatsapp_messages (account_id, is_starred, timestamp DESC)`,
		`CREATE TABLE IF NOT EXISTS whatsapp_receipts (
			account_id TEXT NOT NULL,
			thread_id TEXT NOT NULL,
			msg_id TEXT NOT NULL,
			user_id TEXT NOT NULL,
			user_name TEXT NOT NULL DEFAULT '',
			status TEXT NOT NULL,
			timestamp INTEGER NOT NULL,
			PRIMARY KEY (account_id, thread_id, msg_id, user_id, status)
		)`,
		`CREATE TABLE IF NOT EXISTS whatsapp_labels (
			account_id TEXT NOT NULL,
			label_id TEXT NOT NULL,
			name TEXT NOT NULL,
			color INTEGER NOT NULL DEFAULT 0,
			deleted INTEGER NOT NULL DEFAULT 0,
			order_index INTEGER NOT NULL DEFAULT 0,
			PRIMARY KEY (account_id, label_id)
		)`,
		`CREATE TABLE IF NOT EXISTS whatsapp_newsletters (
			account_id TEXT NOT NULL,
			newsletter_id TEXT NOT NULL,
			name TEXT NOT NULL,
			description TEXT NOT NULL DEFAULT '',
			invite_code TEXT NOT NULL DEFAULT '',
			subscriber_count INTEGER NOT NULL DEFAULT 0,
			verification_state TEXT NOT NULL DEFAULT '',
			role TEXT NOT NULL DEFAULT '',
			muted INTEGER NOT NULL DEFAULT 0,
			picture_url TEXT NOT NULL DEFAULT '',
			PRIMARY KEY (account_id, newsletter_id)
		)`,
		`CREATE TABLE IF NOT EXISTS whatsapp_status_updates (
			account_id TEXT NOT NULL,
			status_id TEXT NOT NULL,
			sender_id TEXT NOT NULL,
			sender_name TEXT NOT NULL DEFAULT '',
			text TEXT NOT NULL DEFAULT '',
			background_hex TEXT NOT NULL DEFAULT '',
			media_type TEXT NOT NULL DEFAULT '',
			mime_type TEXT NOT NULL DEFAULT '',
			timestamp INTEGER NOT NULL,
			expires_at INTEGER NOT NULL,
			PRIMARY KEY (account_id, status_id)
		)`,
		`CREATE TABLE IF NOT EXISTS whatsapp_lid_map (
			account_id TEXT NOT NULL,
			lid TEXT NOT NULL,
			phone_jid TEXT NOT NULL,
			updated_at INTEGER NOT NULL,
			PRIMARY KEY (account_id, lid)
		)`,
		`CREATE INDEX IF NOT EXISTS idx_wa_lid_map_pn ON whatsapp_lid_map (account_id, phone_jid)`,
		`CREATE TABLE IF NOT EXISTS whatsapp_presence (
			account_id TEXT NOT NULL,
			jid TEXT NOT NULL,
			available INTEGER NOT NULL DEFAULT 0,
			last_seen INTEGER NOT NULL DEFAULT 0,
			chat_state TEXT NOT NULL DEFAULT '',
			chat_media TEXT NOT NULL DEFAULT '',
			updated_at INTEGER NOT NULL,
			PRIMARY KEY (account_id, jid)
		)`,
		`CREATE TABLE IF NOT EXISTS whatsapp_blocklist (
			account_id TEXT NOT NULL,
			jid TEXT NOT NULL,
			updated_at INTEGER NOT NULL,
			PRIMARY KEY (account_id, jid)
		)`,
		`CREATE TABLE IF NOT EXISTS whatsapp_avatar_cache (
			account_id TEXT NOT NULL,
			jid TEXT NOT NULL,
			url TEXT NOT NULL DEFAULT '',
			picture_id TEXT NOT NULL DEFAULT '',
			fetched_at INTEGER NOT NULL,
			is_missing INTEGER NOT NULL DEFAULT 0,
			PRIMARY KEY (account_id, jid)
		)`,
	}
	for _, stmt := range stmts {
		if _, err := db.Exec(stmt); err != nil {
			return err
		}
	}
	return nil
}

func saveConfig(db *sql.DB, key, value string) error {
	if db == nil {
		return nil
	}
	_, err := db.Exec(`INSERT INTO whatsapp_config(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value`, key, value)
	return err
}

func loadConfig(db *sql.DB, key string) (string, error) {
	if db == nil {
		return "", nil
	}
	var value string
	err := db.QueryRow(`SELECT value FROM whatsapp_config WHERE key = ?`, key).Scan(&value)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return value, err
}

func saveSessionRecord(db *sql.DB, user AuthUser) error {
	if db == nil || user.AccountID == "" {
		return nil
	}
	_, err := db.Exec(`INSERT INTO whatsapp_sessions(account_id, jid, lid, phone, display_name, push_name, updated_at)
		VALUES(?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(account_id) DO UPDATE SET
			jid=excluded.jid, lid=excluded.lid, phone=excluded.phone,
			display_name=excluded.display_name, push_name=excluded.push_name,
			updated_at=excluded.updated_at`,
		user.AccountID, user.JID, user.LID, user.Phone, user.DisplayName, user.PushName, time.Now().Unix())
	if err != nil {
		return err
	}
	return saveConfig(db, configKeyAccount, user.AccountID)
}

func loadSessionRecord(db *sql.DB, accountID string) (AuthUser, error) {
	if db == nil || accountID == "" {
		return AuthUser{}, sql.ErrNoRows
	}
	var u AuthUser
	err := db.QueryRow(`SELECT account_id, jid, lid, phone, display_name, push_name FROM whatsapp_sessions WHERE account_id = ?`, accountID).
		Scan(&u.AccountID, &u.JID, &u.LID, &u.Phone, &u.DisplayName, &u.PushName)
	return u, err
}

// wipeAccountData removes all account-scoped whatsapp_* rows AND explicitly
// deletes whatsmeow_privacy_tokens rows for our_jid (no FK cascade in whatsmeow).
func wipeAccountData(db *sql.DB, accountID, ourJID string) error {
	if db == nil {
		return nil
	}
	tables := []string{
		"whatsapp_sessions",
		"whatsapp_contacts",
		"whatsapp_threads",
		"whatsapp_messages",
		"whatsapp_receipts",
		"whatsapp_labels",
		"whatsapp_newsletters",
		"whatsapp_status_updates",
		"whatsapp_lid_map",
		"whatsapp_presence",
		"whatsapp_blocklist",
		"whatsapp_avatar_cache",
	}
	if accountID != "" {
		for _, tbl := range tables {
			_, _ = db.Exec(`DELETE FROM `+tbl+` WHERE account_id = ?`, accountID)
		}
	}
	deletePrivacyTokensForJID(db, ourJID)
	if accountID != "" && accountID != ourJID {
		deletePrivacyTokensForJID(db, accountID)
	}
	_ = saveConfig(db, configKeyAccount, "")
	_ = saveConfig(db, configKeySyncState, "")
	_ = saveConfig(db, configKeyBlocklistDHash, "")
	return nil
}

func deletePrivacyTokensForJID(db *sql.DB, rawJID string) {
	if db == nil || rawJID == "" {
		return
	}
	// Ignore error if whatsmeow_privacy_tokens doesn't exist in minimal test DBs.
	_, _ = db.Exec(`DELETE FROM whatsmeow_privacy_tokens WHERE our_jid = ?`, rawJID)
	if j, err := types.ParseJID(rawJID); err == nil && j.User != "" && j.Server != "" {
		nonAD := j.ToNonAD().String()
		pattern := escapeLike(j.User) + ":%@" + escapeLike(j.Server)
		_, _ = db.Exec(`DELETE FROM whatsmeow_privacy_tokens WHERE our_jid = ? OR our_jid LIKE ? ESCAPE '\'`, nonAD, pattern)
	}
}

func escapeLike(s string) string {
	r := strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`)
	return r.Replace(s)
}

func saveSyncState(db *sql.DB, st HistorySyncStatus) error {
	if db == nil {
		return nil
	}
	raw, err := json.Marshal(st)
	if err != nil {
		return err
	}
	return saveConfig(db, configKeySyncState, string(raw))
}

func loadSyncState(db *sql.DB) HistorySyncStatus {
	raw, err := loadConfig(db, configKeySyncState)
	if err != nil || raw == "" {
		return HistorySyncStatus{Phase: "idle"}
	}
	var st HistorySyncStatus
	if err := json.Unmarshal([]byte(raw), &st); err != nil {
		return HistorySyncStatus{Phase: "idle"}
	}
	if st.Phase == "" {
		st.Phase = "idle"
	}
	return st
}

func boolToInt(b bool) int {
	if b {
		return 1
	}
	return 0
}

func upsertThread(db *sql.DB, accountID string, t Thread) error {
	if db == nil || accountID == "" || t.ID == "" {
		return nil
	}
	if t.Title == "" {
		t.Title = t.ID
	}
	if t.Type == "" {
		t.Type = classifyJIDType(t.ID)
	}
	labelsJSON, _ := json.Marshal(nonNilStrings(t.LabelIDs))
	payloadJSON, _ := json.Marshal(t)
	_, err := db.Exec(`INSERT INTO whatsapp_threads(
		account_id, thread_id, lid, phone, title, type, avatar_url,
		is_pinned, is_muted, mute_until, is_archived, is_unread, unread_count,
		member_count, ephemeral_seconds, is_parent_community, linked_parent_id,
		is_default_subgroup, is_announce, is_locked, is_join_approval,
		member_add_mode, topic, last_message_id, last_message_preview,
		last_message_timestamp, last_message_from_me, label_ids_json, payload_json
	) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
	ON CONFLICT(account_id, thread_id) DO UPDATE SET
		lid=CASE WHEN excluded.lid!='' THEN excluded.lid ELSE whatsapp_threads.lid END,
		phone=CASE WHEN excluded.phone!='' THEN excluded.phone ELSE whatsapp_threads.phone END,
		title=CASE WHEN excluded.title!='' AND excluded.title!=excluded.thread_id THEN excluded.title ELSE whatsapp_threads.title END,
		type=excluded.type,
		avatar_url=CASE WHEN excluded.avatar_url!='' THEN excluded.avatar_url ELSE whatsapp_threads.avatar_url END,
		is_pinned=excluded.is_pinned,
		is_muted=excluded.is_muted,
		mute_until=excluded.mute_until,
		is_archived=excluded.is_archived,
		is_unread=excluded.is_unread,
		unread_count=excluded.unread_count,
		member_count=CASE WHEN excluded.member_count>0 THEN excluded.member_count ELSE whatsapp_threads.member_count END,
		ephemeral_seconds=excluded.ephemeral_seconds,
		is_parent_community=excluded.is_parent_community,
		linked_parent_id=CASE WHEN excluded.linked_parent_id!='' THEN excluded.linked_parent_id ELSE whatsapp_threads.linked_parent_id END,
		is_default_subgroup=excluded.is_default_subgroup,
		is_announce=excluded.is_announce,
		is_locked=excluded.is_locked,
		is_join_approval=excluded.is_join_approval,
		member_add_mode=CASE WHEN excluded.member_add_mode!='' THEN excluded.member_add_mode ELSE whatsapp_threads.member_add_mode END,
		topic=CASE WHEN excluded.topic!='' THEN excluded.topic ELSE whatsapp_threads.topic END,
		last_message_id=CASE WHEN excluded.last_message_timestamp>=whatsapp_threads.last_message_timestamp AND excluded.last_message_id!='' THEN excluded.last_message_id ELSE whatsapp_threads.last_message_id END,
		last_message_preview=CASE WHEN excluded.last_message_timestamp>=whatsapp_threads.last_message_timestamp AND excluded.last_message_preview!='' THEN excluded.last_message_preview ELSE whatsapp_threads.last_message_preview END,
		last_message_timestamp=CASE WHEN excluded.last_message_timestamp>whatsapp_threads.last_message_timestamp THEN excluded.last_message_timestamp ELSE whatsapp_threads.last_message_timestamp END,
		last_message_from_me=CASE WHEN excluded.last_message_timestamp>=whatsapp_threads.last_message_timestamp THEN excluded.last_message_from_me ELSE whatsapp_threads.last_message_from_me END,
		label_ids_json=excluded.label_ids_json,
		payload_json=excluded.payload_json`,
		accountID, t.ID, t.LID, t.Phone, t.Title, t.Type, t.AvatarURL,
		boolToInt(t.IsPinned), boolToInt(t.IsMuted), t.MuteUntil, boolToInt(t.IsArchived),
		boolToInt(t.IsUnread), t.UnreadCount, t.MemberCount, t.EphemeralSeconds,
		boolToInt(t.IsParentCommunity), t.LinkedParentID, boolToInt(t.IsDefaultSubGroup),
		boolToInt(t.IsAnnounce), boolToInt(t.IsLocked), boolToInt(t.IsJoinApproval),
		t.MemberAddMode, t.Topic, t.LastMessageID, t.LastMessagePreview,
		t.LastMessageTimestamp, boolToInt(t.LastMessageFromMe), string(labelsJSON), string(payloadJSON))
	return err
}

func getThread(db *sql.DB, accountID, threadID string) (Thread, bool, error) {
	if db == nil || accountID == "" || threadID == "" {
		return Thread{}, false, nil
	}
	var payload string
	var labelJSON string
	var t Thread
	var isPinned, isMuted, isArchived, isUnread, isParent, isDefSub, isAnn, isLock, isJoinApp, lastFromMe int
	err := db.QueryRow(`SELECT
		thread_id, lid, phone, title, type, avatar_url,
		is_pinned, is_muted, mute_until, is_archived, is_unread, unread_count,
		member_count, ephemeral_seconds, is_parent_community, linked_parent_id,
		is_default_subgroup, is_announce, is_locked, is_join_approval,
		member_add_mode, topic, last_message_id, last_message_preview,
		last_message_timestamp, last_message_from_me, label_ids_json, payload_json
		FROM whatsapp_threads WHERE account_id = ? AND thread_id = ?`, accountID, threadID).
		Scan(&t.ID, &t.LID, &t.Phone, &t.Title, &t.Type, &t.AvatarURL,
			&isPinned, &isMuted, &t.MuteUntil, &isArchived, &isUnread, &t.UnreadCount,
			&t.MemberCount, &t.EphemeralSeconds, &isParent, &t.LinkedParentID,
			&isDefSub, &isAnn, &isLock, &isJoinApp,
			&t.MemberAddMode, &t.Topic, &t.LastMessageID, &t.LastMessagePreview,
			&t.LastMessageTimestamp, &lastFromMe, &labelJSON, &payload)
	if errors.Is(err, sql.ErrNoRows) {
		return Thread{}, false, nil
	}
	if err != nil {
		return Thread{}, false, err
	}
	t.IsPinned = isPinned != 0
	t.IsMuted = isMuted != 0
	t.IsArchived = isArchived != 0
	t.IsUnread = isUnread != 0
	t.IsParentCommunity = isParent != 0
	t.IsDefaultSubGroup = isDefSub != 0
	t.IsAnnounce = isAnn != 0
	t.IsLocked = isLock != 0
	t.IsJoinApproval = isJoinApp != 0
	t.LastMessageFromMe = lastFromMe != 0
	_ = json.Unmarshal([]byte(labelJSON), &t.LabelIDs)
	return t, true, nil
}

func deleteThreadRow(db *sql.DB, accountID, threadID string) error {
	if db == nil || accountID == "" || threadID == "" {
		return nil
	}
	if _, err := db.Exec(`DELETE FROM whatsapp_messages WHERE account_id = ? AND thread_id = ?`, accountID, threadID); err != nil {
		return err
	}
	if _, err := db.Exec(`DELETE FROM whatsapp_receipts WHERE account_id = ? AND thread_id = ?`, accountID, threadID); err != nil {
		return err
	}
	_, err := db.Exec(`DELETE FROM whatsapp_threads WHERE account_id = ? AND thread_id = ?`, accountID, threadID)
	return err
}

func clearThreadMessages(db *sql.DB, accountID, threadID string) error {
	if db == nil || accountID == "" || threadID == "" {
		return nil
	}
	if _, err := db.Exec(`DELETE FROM whatsapp_messages WHERE account_id = ? AND thread_id = ?`, accountID, threadID); err != nil {
		return err
	}
	_, err := db.Exec(`UPDATE whatsapp_threads SET last_message_id='', last_message_preview='', last_message_timestamp=0 WHERE account_id = ? AND thread_id = ?`, accountID, threadID)
	return err
}

func listThreads(db *sql.DB, accountID, filter, labelID string, limit int, offset int) ([]Thread, bool, error) {
	if db == nil || accountID == "" {
		return []Thread{}, false, nil
	}
	if limit <= 0 || limit > 200 {
		limit = 50
	}
	var conds []string
	var args []any
	conds = append(conds, "account_id = ?")
	args = append(args, accountID)

	switch filter {
	case "archived":
		conds = append(conds, "is_archived = 1")
	case "unread":
		conds = append(conds, "(is_unread = 1 OR unread_count > 0)")
	case "groups":
		conds = append(conds, "type = 'group'")
	case "communities":
		conds = append(conds, "is_parent_community = 1")
	case "newsletters":
		conds = append(conds, "type = 'newsletter'")
	case "broadcasts":
		conds = append(conds, "type = 'broadcast'")
	default:
		// "all" excludes archived and status by default so inbox stays clean
		conds = append(conds, "is_archived = 0 AND type != 'status'")
	}
	if labelID != "" {
		encodedLabel, _ := json.Marshal(labelID)
		conds = append(conds, `label_ids_json LIKE ? ESCAPE '\'`)
		args = append(args, "%"+escapeLike(string(encodedLabel))+"%")
	}
	query := `SELECT
		thread_id, lid, phone, title, type, avatar_url,
		is_pinned, is_muted, mute_until, is_archived, is_unread, unread_count,
		member_count, ephemeral_seconds, is_parent_community, linked_parent_id,
		is_default_subgroup, is_announce, is_locked, is_join_approval,
		member_add_mode, topic, last_message_id, last_message_preview,
		last_message_timestamp, last_message_from_me, label_ids_json
		FROM whatsapp_threads WHERE ` + strings.Join(conds, " AND ") +
		` ORDER BY is_pinned DESC, last_message_timestamp DESC, thread_id ASC LIMIT ? OFFSET ?`
	args = append(args, limit+1, offset)

	rows, err := db.Query(query, args...)
	if err != nil {
		return nil, false, err
	}
	defer rows.Close()

	threads := make([]Thread, 0, limit)
	for rows.Next() {
		var t Thread
		var labelJSON string
		var isPinned, isMuted, isArchived, isUnread, isParent, isDefSub, isAnn, isLock, isJoinApp, lastFromMe int
		if err := rows.Scan(&t.ID, &t.LID, &t.Phone, &t.Title, &t.Type, &t.AvatarURL,
			&isPinned, &isMuted, &t.MuteUntil, &isArchived, &isUnread, &t.UnreadCount,
			&t.MemberCount, &t.EphemeralSeconds, &isParent, &t.LinkedParentID,
			&isDefSub, &isAnn, &isLock, &isJoinApp,
			&t.MemberAddMode, &t.Topic, &t.LastMessageID, &t.LastMessagePreview,
			&t.LastMessageTimestamp, &lastFromMe, &labelJSON); err != nil {
			return nil, false, err
		}
		t.IsPinned = isPinned != 0
		t.IsMuted = isMuted != 0
		t.IsArchived = isArchived != 0
		t.IsUnread = isUnread != 0
		t.IsParentCommunity = isParent != 0
		t.IsDefaultSubGroup = isDefSub != 0
		t.IsAnnounce = isAnn != 0
		t.IsLocked = isLock != 0
		t.IsJoinApproval = isJoinApp != 0
		t.LastMessageFromMe = lastFromMe != 0
		_ = json.Unmarshal([]byte(labelJSON), &t.LabelIDs)
		threads = append(threads, t)
	}
	if err := rows.Err(); err != nil {
		return nil, false, err
	}
	hasMore := len(threads) > limit
	if hasMore {
		threads = threads[:limit]
	}
	return threads, hasMore, nil
}

func upsertMessage(db *sql.DB, accountID string, m Message, msgSecret []byte, pollOptions []string, rawProto []byte) error {
	if db == nil || accountID == "" || m.ThreadID == "" || m.ID == "" {
		return nil
	}
	if m.MessageType == "" {
		m.MessageType = "text"
	}
	if m.Timestamp == 0 {
		m.Timestamp = time.Now().Unix()
	}
	payload, err := json.Marshal(m)
	if err != nil {
		return err
	}
	optsJSON, _ := json.Marshal(nonNilStrings(pollOptions))
	_, err = db.Exec(`INSERT INTO whatsapp_messages(
		account_id, thread_id, msg_id, server_id, sender_id, sender_lid, sender_name,
		is_outgoing, timestamp, text, message_type, is_starred, is_kept, is_revoked,
		is_view_once, view_once_unavailable, message_secret, poll_options_json, raw_proto, payload_json
	) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
	ON CONFLICT(account_id, thread_id, msg_id) DO UPDATE SET
		server_id=CASE WHEN excluded.server_id>0 THEN excluded.server_id ELSE whatsapp_messages.server_id END,
		sender_id=CASE WHEN excluded.sender_id!='' THEN excluded.sender_id ELSE whatsapp_messages.sender_id END,
		sender_lid=CASE WHEN excluded.sender_lid!='' THEN excluded.sender_lid ELSE whatsapp_messages.sender_lid END,
		sender_name=CASE WHEN excluded.sender_name!='' THEN excluded.sender_name ELSE whatsapp_messages.sender_name END,
		text=excluded.text,
		message_type=excluded.message_type,
		is_starred=excluded.is_starred,
		is_kept=excluded.is_kept,
		is_revoked=excluded.is_revoked,
		is_view_once=excluded.is_view_once,
		view_once_unavailable=excluded.view_once_unavailable,
		message_secret=CASE WHEN length(excluded.message_secret)>0 THEN excluded.message_secret ELSE whatsapp_messages.message_secret END,
		poll_options_json=CASE WHEN excluded.poll_options_json!='[]' THEN excluded.poll_options_json ELSE whatsapp_messages.poll_options_json END,
		raw_proto=CASE WHEN length(excluded.raw_proto)>0 THEN excluded.raw_proto ELSE whatsapp_messages.raw_proto END,
		payload_json=excluded.payload_json`,
		accountID, m.ThreadID, m.ID, m.ServerID, m.SenderID, m.SenderLID, m.SenderName,
		boolToInt(m.IsOutgoing), m.Timestamp, m.Text, m.MessageType,
		boolToInt(m.IsStarred), boolToInt(m.IsKept), boolToInt(m.IsRevoked),
		boolToInt(m.IsViewOnce), boolToInt(m.ViewOnceUnavailable),
		msgSecret, string(optsJSON), rawProto, string(payload))
	return err
}

// upsertMessageRefresh persists a message arriving from server sync or history
// without clobbering existing local flags, reactions, labels, receipt status,
// or revoked/edited state.
func upsertMessageRefresh(db *sql.DB, accountID string, m Message, msgSecret []byte, pollOptions []string, rawProto []byte) error {
	if db == nil || accountID == "" || m.ThreadID == "" || m.ID == "" {
		return nil
	}
	if existing, existSecret, existOpts, existRaw, ok, err := getMessage(db, accountID, m.ThreadID, m.ID); err == nil && ok {
		if existing.IsStarred {
			m.IsStarred = true
		}
		if existing.IsKept {
			m.IsKept = true
		}
		if len(m.Reactions) == 0 && len(existing.Reactions) > 0 {
			m.Reactions = existing.Reactions
		}
		if len(m.LabelIDs) == 0 && len(existing.LabelIDs) > 0 {
			m.LabelIDs = existing.LabelIDs
		}
		if receiptRank(existing.Status) > receiptRank(m.Status) {
			m.Status = existing.Status
		}
		if existing.IsRevoked {
			m.IsRevoked = true
			m.Text = ""
			m.MessageType = "revoked"
		} else if existing.IsEdited && !m.IsEdited {
			m.IsEdited = true
			m.Text = existing.Text
			if existing.Caption != "" {
				m.Caption = existing.Caption
			}
		}
		if m.ServerID == 0 && existing.ServerID > 0 {
			m.ServerID = existing.ServerID
		}
		if len(msgSecret) == 0 {
			msgSecret = existSecret
		}
		if len(pollOptions) == 0 {
			pollOptions = existOpts
		}
		if len(rawProto) == 0 {
			rawProto = existRaw
		}
		if existing.Poll != nil && m.Poll == nil {
			m.Poll = existing.Poll
		}
	}
	return upsertMessage(db, accountID, m, msgSecret, pollOptions, rawProto)
}

func messageExists(db *sql.DB, accountID, threadID, msgID string) bool {
	if db == nil || accountID == "" || threadID == "" || msgID == "" {
		return false
	}
	var one int
	err := db.QueryRow(`SELECT 1 FROM whatsapp_messages WHERE account_id = ? AND thread_id = ? AND msg_id = ?`, accountID, threadID, msgID).Scan(&one)
	return err == nil
}

func getMessage(db *sql.DB, accountID, threadID, msgID string) (Message, []byte, []string, []byte, bool, error) {
	if db == nil || accountID == "" || threadID == "" || msgID == "" {
		return Message{}, nil, nil, nil, false, nil
	}
	var payload, optsJSON string
	var secret, rawProto []byte
	err := db.QueryRow(`SELECT payload_json, message_secret, poll_options_json, raw_proto
		FROM whatsapp_messages WHERE account_id = ? AND thread_id = ? AND msg_id = ?`,
		accountID, threadID, msgID).Scan(&payload, &secret, &optsJSON, &rawProto)
	if errors.Is(err, sql.ErrNoRows) {
		return Message{}, nil, nil, nil, false, nil
	}
	if err != nil {
		return Message{}, nil, nil, nil, false, err
	}
	var m Message
	if err := json.Unmarshal([]byte(payload), &m); err != nil {
		return Message{}, nil, nil, nil, false, err
	}
	var opts []string
	_ = json.Unmarshal([]byte(optsJSON), &opts)
	return m, secret, opts, rawProto, true, nil
}

func getMessageByServerID(db *sql.DB, accountID, threadID string, serverID int) (Message, []byte, []string, []byte, bool, error) {
	if db == nil || accountID == "" || threadID == "" || serverID <= 0 {
		return Message{}, nil, nil, nil, false, nil
	}
	var payload, optsJSON string
	var secret, rawProto []byte
	err := db.QueryRow(`SELECT payload_json, message_secret, poll_options_json, raw_proto
		FROM whatsapp_messages WHERE account_id = ? AND thread_id = ? AND server_id = ?`,
		accountID, threadID, serverID).Scan(&payload, &secret, &optsJSON, &rawProto)
	if errors.Is(err, sql.ErrNoRows) {
		return Message{}, nil, nil, nil, false, nil
	}
	if err != nil {
		return Message{}, nil, nil, nil, false, err
	}
	var m Message
	if err := json.Unmarshal([]byte(payload), &m); err != nil {
		return Message{}, nil, nil, nil, false, err
	}
	var opts []string
	_ = json.Unmarshal([]byte(optsJSON), &opts)
	return m, secret, opts, rawProto, true, nil
}

func listMessages(db *sql.DB, accountID, threadID string, limit int, beforeID string, beforeTs int64, afterID string) ([]Message, bool, error) {
	if db == nil || accountID == "" || threadID == "" {
		return []Message{}, false, nil
	}
	if limit <= 0 || limit > 200 {
		limit = 50
	}
	var conds []string
	var args []any
	conds = append(conds, "account_id = ?", "thread_id = ?")
	args = append(args, accountID, threadID)

	if beforeID != "" {
		var ts int64
		err := db.QueryRow(`SELECT timestamp FROM whatsapp_messages WHERE account_id = ? AND thread_id = ? AND msg_id = ?`, accountID, threadID, beforeID).Scan(&ts)
		if err == nil {
			conds = append(conds, "(timestamp < ? OR (timestamp = ? AND msg_id < ?))")
			args = append(args, ts, ts, beforeID)
		} else if errors.Is(err, sql.ErrNoRows) {
			if beforeTs > 0 {
				conds = append(conds, "timestamp < ?")
				args = append(args, beforeTs)
			} else {
				return []Message{}, false, nil
			}
		} else {
			return nil, false, err
		}
	} else if beforeTs > 0 {
		conds = append(conds, "timestamp < ?")
		args = append(args, beforeTs)
	}
	if afterID != "" {
		var ts int64
		err := db.QueryRow(`SELECT timestamp FROM whatsapp_messages WHERE account_id = ? AND thread_id = ? AND msg_id = ?`, accountID, threadID, afterID).Scan(&ts)
		if err == nil {
			conds = append(conds, "(timestamp > ? OR (timestamp = ? AND msg_id > ?))")
			args = append(args, ts, ts, afterID)
		} else if errors.Is(err, sql.ErrNoRows) {
			return []Message{}, false, nil
		} else {
			return nil, false, err
		}
	}
	query := `SELECT payload_json FROM whatsapp_messages WHERE ` + strings.Join(conds, " AND ") +
		` ORDER BY timestamp DESC, msg_id DESC LIMIT ?`
	args = append(args, limit+1)

	rows, err := db.Query(query, args...)
	if err != nil {
		return nil, false, err
	}
	defer rows.Close()

	msgs := make([]Message, 0, limit)
	for rows.Next() {
		var payload string
		if err := rows.Scan(&payload); err != nil {
			return nil, false, err
		}
		var m Message
		if err := json.Unmarshal([]byte(payload), &m); err == nil {
			msgs = append(msgs, m)
		}
	}
	if err := rows.Err(); err != nil {
		return nil, false, err
	}
	hasMore := len(msgs) > limit
	if hasMore {
		msgs = msgs[:limit]
	}
	// Return chronological order (oldest -> newest)
	sort.SliceStable(msgs, func(i, j int) bool {
		if msgs[i].Timestamp != msgs[j].Timestamp {
			return msgs[i].Timestamp < msgs[j].Timestamp
		}
		return msgs[i].ID < msgs[j].ID
	})
	return msgs, hasMore, nil
}

func deleteMessageRow(db *sql.DB, accountID, threadID, msgID string) error {
	if db == nil || accountID == "" || threadID == "" || msgID == "" {
		return nil
	}
	_, _ = db.Exec(`DELETE FROM whatsapp_receipts WHERE account_id = ? AND thread_id = ? AND msg_id = ?`, accountID, threadID, msgID)
	_, err := db.Exec(`DELETE FROM whatsapp_messages WHERE account_id = ? AND thread_id = ? AND msg_id = ?`, accountID, threadID, msgID)
	return err
}

func listStarredMessages(db *sql.DB, accountID string, limit int) ([]Message, error) {
	if db == nil || accountID == "" {
		return []Message{}, nil
	}
	if limit <= 0 || limit > 200 {
		limit = 50
	}
	rows, err := db.Query(`SELECT payload_json FROM whatsapp_messages WHERE account_id = ? AND is_starred = 1 ORDER BY timestamp DESC LIMIT ?`, accountID, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]Message, 0)
	for rows.Next() {
		var payload string
		if err := rows.Scan(&payload); err != nil {
			return nil, err
		}
		var m Message
		if err := json.Unmarshal([]byte(payload), &m); err == nil {
			out = append(out, m)
		}
	}
	return out, rows.Err()
}

func searchLocal(db *sql.DB, accountID, query string, limit int) (SearchResponse, error) {
	res := SearchResponse{Threads: []Thread{}, Messages: []Message{}}
	if db == nil || accountID == "" || strings.TrimSpace(query) == "" {
		return res, nil
	}
	if limit <= 0 || limit > 100 {
		limit = 30
	}
	pat := "%" + escapeLike(strings.TrimSpace(query)) + "%"
	tRows, err := db.Query(`SELECT thread_id, lid, phone, title, type, avatar_url, is_pinned, is_muted, is_archived, is_unread, unread_count, last_message_preview, last_message_timestamp
		FROM whatsapp_threads WHERE account_id = ? AND (title LIKE ? ESCAPE '\' OR thread_id LIKE ? ESCAPE '\' OR last_message_preview LIKE ? ESCAPE '\')
		ORDER BY last_message_timestamp DESC LIMIT ?`, accountID, pat, pat, pat, limit)
	if err != nil {
		return res, err
	}
	for tRows.Next() {
		var t Thread
		var pinned, muted, archived, unread int
		if err := tRows.Scan(&t.ID, &t.LID, &t.Phone, &t.Title, &t.Type, &t.AvatarURL, &pinned, &muted, &archived, &unread, &t.UnreadCount, &t.LastMessagePreview, &t.LastMessageTimestamp); err == nil {
			t.IsPinned = pinned != 0
			t.IsMuted = muted != 0
			t.IsArchived = archived != 0
			t.IsUnread = unread != 0
			res.Threads = append(res.Threads, t)
		}
	}
	tErr := tRows.Err()
	_ = tRows.Close()
	if tErr != nil {
		return res, tErr
	}

	mRows, err := db.Query(`SELECT payload_json FROM whatsapp_messages WHERE account_id = ? AND text LIKE ? ESCAPE '\' ORDER BY timestamp DESC LIMIT ?`, accountID, pat, limit)
	if err != nil {
		return res, err
	}
	defer mRows.Close()
	for mRows.Next() {
		var payload string
		if err := mRows.Scan(&payload); err == nil {
			var m Message
			if err := json.Unmarshal([]byte(payload), &m); err == nil {
				res.Messages = append(res.Messages, m)
			}
		}
	}
	return res, mRows.Err()
}

func upsertReceipt(db *sql.DB, accountID, threadID, msgID string, item ReceiptItem) error {
	if db == nil || accountID == "" || threadID == "" || msgID == "" || item.UserID == "" {
		return nil
	}
	if item.Timestamp == 0 {
		item.Timestamp = time.Now().Unix()
	}
	_, err := db.Exec(`INSERT INTO whatsapp_receipts(account_id, thread_id, msg_id, user_id, user_name, status, timestamp)
		VALUES(?,?,?,?,?,?,?)
		ON CONFLICT(account_id, thread_id, msg_id, user_id, status) DO UPDATE SET
			user_name=CASE WHEN excluded.user_name!='' THEN excluded.user_name ELSE whatsapp_receipts.user_name END,
			timestamp=excluded.timestamp`,
		accountID, threadID, msgID, item.UserID, item.UserName, item.Status, item.Timestamp)
	return err
}

func listReceipts(db *sql.DB, accountID, threadID, msgID string) ([]ReceiptItem, error) {
	if db == nil || accountID == "" {
		return []ReceiptItem{}, nil
	}
	rows, err := db.Query(`SELECT user_id, user_name, status, timestamp FROM whatsapp_receipts
		WHERE account_id = ? AND thread_id = ? AND msg_id = ? ORDER BY timestamp ASC`,
		accountID, threadID, msgID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]ReceiptItem, 0)
	for rows.Next() {
		var it ReceiptItem
		if err := rows.Scan(&it.UserID, &it.UserName, &it.Status, &it.Timestamp); err != nil {
			return nil, err
		}
		out = append(out, it)
	}
	return out, rows.Err()
}

func upsertLabel(db *sql.DB, accountID string, l Label) error {
	if db == nil || accountID == "" || l.ID == "" {
		return nil
	}
	if l.Deleted {
		_, err := db.Exec(`DELETE FROM whatsapp_labels WHERE account_id = ? AND label_id = ?`, accountID, l.ID)
		return err
	}
	_, err := db.Exec(`INSERT INTO whatsapp_labels(account_id, label_id, name, color, deleted, order_index)
		VALUES(?,?,?,?,0,?)
		ON CONFLICT(account_id, label_id) DO UPDATE SET
			name=excluded.name, color=excluded.color, deleted=0, order_index=excluded.order_index`,
		accountID, l.ID, l.Name, l.Color, l.OrderIndex)
	return err
}

func listLabels(db *sql.DB, accountID string) ([]Label, error) {
	if db == nil || accountID == "" {
		return []Label{}, nil
	}
	rows, err := db.Query(`SELECT label_id, name, color, order_index FROM whatsapp_labels
		WHERE account_id = ? AND deleted = 0 ORDER BY order_index ASC, name ASC`, accountID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]Label, 0)
	for rows.Next() {
		var l Label
		if err := rows.Scan(&l.ID, &l.Name, &l.Color, &l.OrderIndex); err != nil {
			return nil, err
		}
		out = append(out, l)
	}
	return out, rows.Err()
}

func toggleThreadLabel(db *sql.DB, accountID, threadID, labelID string, labeled bool) error {
	t, ok, err := getThread(db, accountID, threadID)
	if err != nil || !ok {
		return err
	}
	t.LabelIDs = updateStringSet(t.LabelIDs, labelID, labeled)
	return upsertThread(db, accountID, t)
}

func toggleMessageLabel(db *sql.DB, accountID, threadID, msgID, labelID string, labeled bool) error {
	m, secret, opts, raw, ok, err := getMessage(db, accountID, threadID, msgID)
	if err != nil || !ok {
		return err
	}
	m.LabelIDs = updateStringSet(m.LabelIDs, labelID, labeled)
	return upsertMessage(db, accountID, m, secret, opts, raw)
}

func upsertContact(db *sql.DB, accountID, jid, lid, phone, fullName, firstName, pushName, businessName string) error {
	if db == nil || accountID == "" || jid == "" {
		return nil
	}
	_, err := db.Exec(`INSERT INTO whatsapp_contacts(account_id, jid, lid, phone, full_name, first_name, push_name, business_name, updated_at)
		VALUES(?,?,?,?,?,?,?,?,?)
		ON CONFLICT(account_id, jid) DO UPDATE SET
			lid=CASE WHEN excluded.lid!='' THEN excluded.lid ELSE whatsapp_contacts.lid END,
			phone=CASE WHEN excluded.phone!='' THEN excluded.phone ELSE whatsapp_contacts.phone END,
			full_name=CASE WHEN excluded.full_name!='' THEN excluded.full_name ELSE whatsapp_contacts.full_name END,
			first_name=CASE WHEN excluded.first_name!='' THEN excluded.first_name ELSE whatsapp_contacts.first_name END,
			push_name=CASE WHEN excluded.push_name!='' THEN excluded.push_name ELSE whatsapp_contacts.push_name END,
			business_name=CASE WHEN excluded.business_name!='' THEN excluded.business_name ELSE whatsapp_contacts.business_name END,
			updated_at=excluded.updated_at`,
		accountID, jid, lid, phone, fullName, firstName, pushName, businessName, time.Now().Unix())
	return err
}

func upsertLIDMapping(db *sql.DB, accountID, lid, phoneJID string) error {
	if db == nil || accountID == "" || lid == "" || phoneJID == "" {
		return nil
	}
	_, err := db.Exec(`INSERT INTO whatsapp_lid_map(account_id, lid, phone_jid, updated_at)
		VALUES(?,?,?,?)
		ON CONFLICT(account_id, lid) DO UPDATE SET phone_jid=excluded.phone_jid, updated_at=excluded.updated_at`,
		accountID, lid, phoneJID, time.Now().Unix())
	return err
}

func resolveLocalIdentity(db *sql.DB, accountID, input string) (IdentityResolveResponse, bool) {
	res := IdentityResolveResponse{Input: input, JID: input}
	if db == nil || accountID == "" || input == "" {
		return res, false
	}
	if strings.HasSuffix(input, "@lid") {
		var pn string
		if err := db.QueryRow(`SELECT phone_jid FROM whatsapp_lid_map WHERE account_id = ? AND lid = ?`, accountID, input).Scan(&pn); err == nil && pn != "" {
			res.LID = input
			res.JID = pn
			res.Phone = phoneFromJID(pn)
			return res, true
		}
		res.LID = input
		return res, false
	}
	var lid string
	if err := db.QueryRow(`SELECT lid FROM whatsapp_lid_map WHERE account_id = ? AND phone_jid = ?`, accountID, input).Scan(&lid); err == nil && lid != "" {
		res.LID = lid
		res.JID = input
		res.Phone = phoneFromJID(input)
		return res, true
	}
	res.Phone = phoneFromJID(input)
	return res, false
}

func upsertNewsletter(db *sql.DB, accountID string, n Newsletter) error {
	if db == nil || accountID == "" || n.ID == "" {
		return nil
	}
	_, err := db.Exec(`INSERT INTO whatsapp_newsletters(account_id, newsletter_id, name, description, invite_code, subscriber_count, verification_state, role, muted, picture_url)
		VALUES(?,?,?,?,?,?,?,?,?,?)
		ON CONFLICT(account_id, newsletter_id) DO UPDATE SET
			name=CASE WHEN excluded.name!='' THEN excluded.name ELSE whatsapp_newsletters.name END,
			description=CASE WHEN excluded.description!='' THEN excluded.description ELSE whatsapp_newsletters.description END,
			invite_code=CASE WHEN excluded.invite_code!='' THEN excluded.invite_code ELSE whatsapp_newsletters.invite_code END,
			subscriber_count=CASE WHEN excluded.subscriber_count>0 THEN excluded.subscriber_count ELSE whatsapp_newsletters.subscriber_count END,
			verification_state=CASE WHEN excluded.verification_state!='' THEN excluded.verification_state ELSE whatsapp_newsletters.verification_state END,
			role=CASE WHEN excluded.role!='' THEN excluded.role ELSE whatsapp_newsletters.role END,
			muted=excluded.muted,
			picture_url=CASE WHEN excluded.picture_url!='' THEN excluded.picture_url ELSE whatsapp_newsletters.picture_url END`,
		accountID, n.ID, n.Name, n.Description, n.InviteCode, n.SubscriberCount, n.VerificationState, n.Role, boolToInt(n.Muted), n.PictureURL)
	return err
}

func deleteNewsletter(db *sql.DB, accountID, id string) error {
	if db == nil || accountID == "" || id == "" {
		return nil
	}
	_, err := db.Exec(`DELETE FROM whatsapp_newsletters WHERE account_id = ? AND newsletter_id = ?`, accountID, id)
	return err
}

func listNewsletters(db *sql.DB, accountID string) ([]Newsletter, error) {
	if db == nil || accountID == "" {
		return []Newsletter{}, nil
	}
	rows, err := db.Query(`SELECT newsletter_id, name, description, invite_code, subscriber_count, verification_state, role, muted, picture_url
		FROM whatsapp_newsletters WHERE account_id = ? ORDER BY name ASC`, accountID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]Newsletter, 0)
	for rows.Next() {
		var n Newsletter
		var muted int
		if err := rows.Scan(&n.ID, &n.Name, &n.Description, &n.InviteCode, &n.SubscriberCount, &n.VerificationState, &n.Role, &muted, &n.PictureURL); err != nil {
			return nil, err
		}
		n.Muted = muted != 0
		out = append(out, n)
	}
	return out, rows.Err()
}

func upsertStatusUpdate(db *sql.DB, accountID string, st StatusUpdate) error {
	if db == nil || accountID == "" || st.ID == "" {
		return nil
	}
	if st.Timestamp == 0 {
		st.Timestamp = time.Now().Unix()
	}
	if st.ExpiresAt == 0 {
		st.ExpiresAt = st.Timestamp + 86400
	}
	_, err := db.Exec(`INSERT INTO whatsapp_status_updates(account_id, status_id, sender_id, sender_name, text, background_hex, media_type, mime_type, timestamp, expires_at)
		VALUES(?,?,?,?,?,?,?,?,?,?)
		ON CONFLICT(account_id, status_id) DO UPDATE SET
			text=excluded.text, background_hex=excluded.background_hex, media_type=excluded.media_type, mime_type=excluded.mime_type`,
		accountID, st.ID, st.SenderID, st.SenderName, st.Text, st.BackgroundHex, st.MediaType, st.MimeType, st.Timestamp, st.ExpiresAt)
	return err
}

func listStatusUpdates(db *sql.DB, accountID string) ([]StatusUpdate, error) {
	if db == nil || accountID == "" {
		return []StatusUpdate{}, nil
	}
	rows, err := db.Query(`SELECT status_id, sender_id, sender_name, text, background_hex, media_type, mime_type, timestamp, expires_at
		FROM whatsapp_status_updates WHERE account_id = ? AND expires_at > ? ORDER BY timestamp DESC`, accountID, time.Now().Unix())
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]StatusUpdate, 0)
	for rows.Next() {
		var st StatusUpdate
		if err := rows.Scan(&st.ID, &st.SenderID, &st.SenderName, &st.Text, &st.BackgroundHex, &st.MediaType, &st.MimeType, &st.Timestamp, &st.ExpiresAt); err != nil {
			return nil, err
		}
		out = append(out, st)
	}
	return out, rows.Err()
}

func upsertPresence(db *sql.DB, accountID, jid string, available bool, lastSeen int64, chatState, chatMedia string) error {
	if db == nil || accountID == "" || jid == "" {
		return nil
	}
	_, err := db.Exec(`INSERT INTO whatsapp_presence(account_id, jid, available, last_seen, chat_state, chat_media, updated_at)
		VALUES(?,?,?,?,?,?,?)
		ON CONFLICT(account_id, jid) DO UPDATE SET
			available=excluded.available,
			last_seen=CASE WHEN excluded.last_seen>0 THEN excluded.last_seen ELSE whatsapp_presence.last_seen END,
			chat_state=excluded.chat_state,
			chat_media=excluded.chat_media,
			updated_at=excluded.updated_at`,
		accountID, jid, boolToInt(available), lastSeen, chatState, chatMedia, time.Now().Unix())
	return err
}

func replaceBlocklist(db *sql.DB, accountID string, jids []string, dhash string) error {
	if db == nil || accountID == "" {
		return nil
	}
	if _, err := db.Exec(`DELETE FROM whatsapp_blocklist WHERE account_id = ?`, accountID); err != nil {
		return err
	}
	now := time.Now().Unix()
	for _, jid := range jids {
		if jid != "" {
			_, _ = db.Exec(`INSERT OR REPLACE INTO whatsapp_blocklist(account_id, jid, updated_at) VALUES(?,?,?)`, accountID, jid, now)
		}
	}
	if dhash != "" {
		_ = saveConfig(db, configKeyBlocklistDHash, dhash)
	}
	return nil
}

func listBlocklist(db *sql.DB, accountID string) ([]string, error) {
	if db == nil || accountID == "" {
		return []string{}, nil
	}
	rows, err := db.Query(`SELECT jid FROM whatsapp_blocklist WHERE account_id = ? ORDER BY jid ASC`, accountID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]string, 0)
	for rows.Next() {
		var jid string
		if err := rows.Scan(&jid); err != nil {
			return nil, err
		}
		out = append(out, jid)
	}
	return out, rows.Err()
}

func listCommunities(db *sql.DB, accountID string) ([]Community, error) {
	if db == nil || accountID == "" {
		return []Community{}, nil
	}
	rows, err := db.Query(`SELECT thread_id, title, topic, member_count FROM whatsapp_threads
		WHERE account_id = ? AND is_parent_community = 1 ORDER BY title ASC`, accountID)
	if err != nil {
		return nil, err
	}
	// Collect first so we never query inside open sql.Rows (SetMaxOpenConns(1) rule).
	var comms []Community
	for rows.Next() {
		var c Community
		if err := rows.Scan(&c.ID, &c.Name, &c.Topic, &c.MemberCount); err != nil {
			_ = rows.Close()
			return nil, err
		}
		comms = append(comms, c)
	}
	err = rows.Err()
	_ = rows.Close()
	if err != nil {
		return nil, err
	}
	for i := range comms {
		_ = db.QueryRow(`SELECT COUNT(*) FROM whatsapp_threads WHERE account_id = ? AND linked_parent_id = ?`, accountID, comms[i].ID).Scan(&comms[i].SubgroupCount)
	}
	return comms, nil
}

func listCommunitySubgroups(db *sql.DB, accountID, communityID string) ([]CommunitySubgroup, error) {
	if db == nil || accountID == "" || communityID == "" {
		return []CommunitySubgroup{}, nil
	}
	rows, err := db.Query(`SELECT thread_id, title, is_default_subgroup FROM whatsapp_threads
		WHERE account_id = ? AND linked_parent_id = ? ORDER BY is_default_subgroup DESC, title ASC`, accountID, communityID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]CommunitySubgroup, 0)
	for rows.Next() {
		var sg CommunitySubgroup
		var def int
		if err := rows.Scan(&sg.ID, &sg.Name, &def); err != nil {
			return nil, err
		}
		sg.IsDefaultSubGroup = def != 0
		out = append(out, sg)
	}
	return out, rows.Err()
}

func updateStringSet(in []string, item string, present bool) []string {
	if item == "" {
		return in
	}
	out := make([]string, 0, len(in)+1)
	found := false
	for _, s := range in {
		if s == item {
			found = true
			if present {
				out = append(out, s)
			}
			continue
		}
		out = append(out, s)
	}
	if present && !found {
		out = append(out, item)
	}
	return out
}

func nonNilStrings(in []string) []string {
	if in == nil {
		return []string{}
	}
	return in
}

func classifyJIDType(jid string) string {
	switch {
	case jid == "status@broadcast":
		return "status"
	case strings.HasSuffix(jid, "@g.us"):
		return "group"
	case strings.HasSuffix(jid, "@newsletter"):
		return "newsletter"
	case strings.HasSuffix(jid, "@broadcast"):
		return "broadcast"
	default:
		return "dm"
	}
}

func phoneFromJID(jid string) string {
	if !strings.HasSuffix(jid, "@s.whatsapp.net") {
		return ""
	}
	user := strings.TrimSuffix(jid, "@s.whatsapp.net")
	if idx := strings.IndexByte(user, ':'); idx >= 0 {
		user = user[:idx]
	}
	if user == "" {
		return ""
	}
	if strings.HasPrefix(user, "+") {
		return user
	}
	return "+" + user
}

type avatarCacheEntry struct {
	URL       string
	PictureID string
	FetchedAt int64
	IsMissing bool
}

func getAvatarCache(db *sql.DB, accountID, jid string) (avatarCacheEntry, bool) {
	if db == nil || accountID == "" || jid == "" {
		return avatarCacheEntry{}, false
	}
	var e avatarCacheEntry
	var missing int
	err := db.QueryRow(`SELECT url, picture_id, fetched_at, is_missing FROM whatsapp_avatar_cache WHERE account_id = ? AND jid = ?`, accountID, jid).
		Scan(&e.URL, &e.PictureID, &e.FetchedAt, &missing)
	if err != nil {
		return avatarCacheEntry{}, false
	}
	e.IsMissing = missing != 0
	return e, true
}

func upsertAvatarCache(db *sql.DB, accountID, jid, url, pictureID string, isMissing bool) error {
	if db == nil || accountID == "" || jid == "" {
		return nil
	}
	_, err := db.Exec(`INSERT INTO whatsapp_avatar_cache(account_id, jid, url, picture_id, fetched_at, is_missing)
		VALUES(?, ?, ?, ?, ?, ?)
		ON CONFLICT(account_id, jid) DO UPDATE SET
			url=excluded.url,
			picture_id=excluded.picture_id,
			fetched_at=excluded.fetched_at,
			is_missing=excluded.is_missing`,
		accountID, jid, url, pictureID, time.Now().Unix(), boolToInt(isMissing))
	return err
}

func updateThreadAvatarURL(db *sql.DB, accountID, threadID, avatarURL string) error {
	if db == nil || accountID == "" || threadID == "" {
		return nil
	}
	t, exists, err := getThread(db, accountID, threadID)
	if err != nil || !exists {
		return err
	}
	if t.AvatarURL == avatarURL {
		return nil
	}
	t.AvatarURL = avatarURL
	payloadJSON, _ := json.Marshal(t)
	_, err = db.Exec(`UPDATE whatsapp_threads SET avatar_url = ?, payload_json = ? WHERE account_id = ? AND thread_id = ?`,
		avatarURL, string(payloadJSON), accountID, threadID)
	return err
}

func listThreadsMissingAvatars(db *sql.DB, accountID string, limit int) ([]string, error) {
	if db == nil || accountID == "" {
		return nil, nil
	}
	if limit <= 0 || limit > 100 {
		limit = 50
	}
	rows, err := db.Query(`SELECT thread_id FROM whatsapp_threads
		WHERE account_id = ? AND avatar_url = ''
		ORDER BY is_pinned DESC, last_message_timestamp DESC LIMIT ?`, accountID, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]string, 0, limit)
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		out = append(out, id)
	}
	return out, rows.Err()
}

type contactRecord struct {
	JID          string
	LID          string
	Phone        string
	FullName     string
	FirstName    string
	PushName     string
	BusinessName string
}

func getContact(db *sql.DB, accountID, jid string) (contactRecord, bool) {
	if db == nil || accountID == "" || jid == "" {
		return contactRecord{}, false
	}
	var c contactRecord
	err := db.QueryRow(`SELECT jid, lid, phone, full_name, first_name, push_name, business_name
		FROM whatsapp_contacts WHERE account_id = ? AND jid = ?`, accountID, jid).
		Scan(&c.JID, &c.LID, &c.Phone, &c.FullName, &c.FirstName, &c.PushName, &c.BusinessName)
	if err != nil {
		return contactRecord{}, false
	}
	return c, true
}

func getLatestSenderName(db *sql.DB, accountID, threadID, senderID, senderLID string) string {
	if db == nil || accountID == "" || threadID == "" {
		return ""
	}
	var name string
	if senderID != "" && senderLID != "" {
		err := db.QueryRow(`SELECT sender_name FROM whatsapp_messages
			WHERE account_id = ? AND thread_id = ? AND sender_name != '' AND (sender_id = ? OR sender_lid = ?)
			ORDER BY timestamp DESC LIMIT 1`, accountID, threadID, senderID, senderLID).Scan(&name)
		if err == nil && strings.TrimSpace(name) != "" {
			return strings.TrimSpace(name)
		}
		return ""
	}
	target := senderID
	col := "sender_id"
	if target == "" {
		target = senderLID
		col = "sender_lid"
	}
	if target == "" {
		return ""
	}
	err := db.QueryRow(`SELECT sender_name FROM whatsapp_messages
		WHERE account_id = ? AND thread_id = ? AND sender_name != '' AND `+col+` = ?
		ORDER BY timestamp DESC LIMIT 1`, accountID, threadID, target).Scan(&name)
	if err == nil && strings.TrimSpace(name) != "" {
		return strings.TrimSpace(name)
	}
	return ""
}

func getOldestMessageAnchor(db *sql.DB, accountID, threadID string) (msgID string, ts int64, fromMe bool, ok bool) {
	if db == nil || accountID == "" || threadID == "" {
		return "", 0, false, false
	}
	var out int
	err := db.QueryRow(`SELECT msg_id, timestamp, is_outgoing FROM whatsapp_messages
		WHERE account_id = ? AND thread_id = ?
		ORDER BY timestamp ASC, msg_id ASC LIMIT 1`, accountID, threadID).
		Scan(&msgID, &ts, &out)
	if err == nil && msgID != "" {
		return msgID, ts, out != 0, true
	}
	if t, exists, terr := getThread(db, accountID, threadID); terr == nil && exists && t.LastMessageID != "" {
		return t.LastMessageID, t.LastMessageTimestamp, t.LastMessageFromMe, true
	}
	return "", 0, false, false
}

func messagePreview(m Message) string {
	if text := strings.TrimSpace(m.Text); text != "" {
		return text
	}
	if capText := strings.TrimSpace(m.Caption); capText != "" {
		return capText
	}
	if m.IsVoiceNote {
		return "[Voice message]"
	}
	if m.IsVideoNote {
		return "[Video note]"
	}
	switch strings.ToLower(m.MediaType) {
	case "image":
		return "[Photo]"
	case "video":
		return "[Video]"
	case "audio":
		return "[Audio]"
	case "sticker":
		return "[Sticker]"
	case "document", "file":
		if strings.TrimSpace(m.FileName) != "" {
			return m.FileName
		}
		return "[File]"
	}
	if m.MessageType == "poll" || m.Poll != nil {
		if m.Poll != nil && m.Poll.Question != "" {
			return "[Poll] " + m.Poll.Question
		}
		return "[Poll]"
	}
	if m.Location != nil {
		return "[Location]"
	}
	if len(m.Contacts) > 0 {
		return "[Contact]"
	}
	if m.Event != nil {
		return "[Event]"
	}
	if m.IsViewOnce {
		return "[View-once]"
	}
	return ""
}

func isWhatsAppMuteActive(muteEnd uint64, nowUnix int64) bool {
	if muteEnd == 0 {
		return false
	}
	if muteEnd == ^uint64(0) {
		return true
	}
	ts := int64(muteEnd)
	if ts > 1_000_000_000_000 {
		ts /= 1000
	}
	return ts > nowUnix
}

func normalizeWhatsAppMute(t *Thread, nowUnix int64) {
	if t.IsMuted && t.MuteUntil > 0 && t.MuteUntil <= nowUnix {
		t.IsMuted = false
		t.MuteUntil = 0
	}
}
