package telegram

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"sync"
	"time"
)

const (
	configKeyAPIID   = "api_id"
	configKeyAPIHash = "api_hash"
	configKeyAccount = "active_account_id"
)

type storedPeer struct {
	ThreadID   string
	PeerType   string // user|chat|channel
	PeerID     int64
	AccessHash int64
}

func initTelegramSchema(db *sql.DB) error {
	stmts := []string{
		`CREATE TABLE IF NOT EXISTS telegram_config (
			key TEXT PRIMARY KEY,
			value TEXT NOT NULL
		)`,
		`CREATE TABLE IF NOT EXISTS telegram_sessions (
			account_id TEXT PRIMARY KEY,
			session_data BLOB NOT NULL,
			username TEXT NOT NULL DEFAULT '',
			display_name TEXT NOT NULL DEFAULT '',
			phone TEXT NOT NULL DEFAULT '',
			is_premium INTEGER NOT NULL DEFAULT 0,
			updated_at INTEGER NOT NULL
		)`,
		`CREATE TABLE IF NOT EXISTS telegram_peers (
			account_id TEXT NOT NULL,
			thread_id TEXT NOT NULL,
			peer_type TEXT NOT NULL,
			peer_id INTEGER NOT NULL,
			access_hash INTEGER NOT NULL DEFAULT 0,
			PRIMARY KEY (account_id, thread_id)
		)`,
		`CREATE TABLE IF NOT EXISTS telegram_threads (
			account_id TEXT NOT NULL,
			thread_id TEXT NOT NULL,
			title TEXT NOT NULL,
			type TEXT NOT NULL,
			username TEXT NOT NULL DEFAULT '',
			avatar_url TEXT NOT NULL DEFAULT '',
			is_verified INTEGER NOT NULL DEFAULT 0,
			is_forum INTEGER NOT NULL DEFAULT 0,
			is_broadcast INTEGER NOT NULL DEFAULT 0,
			is_pinned INTEGER NOT NULL DEFAULT 0,
			is_muted INTEGER NOT NULL DEFAULT 0,
			is_archived INTEGER NOT NULL DEFAULT 0,
			unread_count INTEGER NOT NULL DEFAULT 0,
			member_count INTEGER NOT NULL DEFAULT 0,
			last_message_preview TEXT NOT NULL DEFAULT '',
			last_message_timestamp INTEGER NOT NULL DEFAULT 0,
			auto_delete_seconds INTEGER NOT NULL DEFAULT 0,
			folder_ids_json TEXT NOT NULL DEFAULT '[]',
			last_seen_text TEXT NOT NULL DEFAULT '',
			PRIMARY KEY (account_id, thread_id)
		)`,
		`CREATE TABLE IF NOT EXISTS telegram_messages (
			account_id TEXT NOT NULL,
			thread_id TEXT NOT NULL,
			msg_id INTEGER NOT NULL,
			sender_id TEXT NOT NULL,
			sender_name TEXT NOT NULL DEFAULT '',
			is_outgoing INTEGER NOT NULL DEFAULT 0,
			timestamp INTEGER NOT NULL,
			text TEXT NOT NULL DEFAULT '',
			topic_id INTEGER NOT NULL DEFAULT 0,
			reply_to_id INTEGER NOT NULL DEFAULT 0,
			is_pinned INTEGER NOT NULL DEFAULT 0,
			payload_json TEXT NOT NULL,
			PRIMARY KEY (account_id, thread_id, msg_id)
		)`,
		`CREATE INDEX IF NOT EXISTS idx_telegram_messages_thread_ts
			ON telegram_messages (account_id, thread_id, timestamp DESC)`,
		`CREATE INDEX IF NOT EXISTS idx_telegram_messages_thread_topic
			ON telegram_messages (account_id, thread_id, topic_id, msg_id DESC)`,
		`CREATE TABLE IF NOT EXISTS telegram_folders (
			account_id TEXT NOT NULL,
			folder_id INTEGER NOT NULL,
			title TEXT NOT NULL,
			payload_json TEXT NOT NULL,
			PRIMARY KEY (account_id, folder_id)
		)`,
		`CREATE TABLE IF NOT EXISTS telegram_topics (
			account_id TEXT NOT NULL,
			thread_id TEXT NOT NULL,
			topic_id INTEGER NOT NULL,
			title TEXT NOT NULL,
			is_closed INTEGER NOT NULL DEFAULT 0,
			payload_json TEXT NOT NULL,
			PRIMARY KEY (account_id, thread_id, topic_id)
		)`,
		`CREATE TABLE IF NOT EXISTS telegram_scheduled (
			account_id TEXT NOT NULL,
			thread_id TEXT NOT NULL,
			msg_id INTEGER NOT NULL,
			text TEXT NOT NULL DEFAULT '',
			schedule_date INTEGER NOT NULL,
			topic_id INTEGER NOT NULL DEFAULT 0,
			PRIMARY KEY (account_id, thread_id, msg_id)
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
	_, err := db.Exec(`INSERT INTO telegram_config(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value`, key, value)
	return err
}

func loadConfig(db *sql.DB, key string) (string, error) {
	if db == nil {
		return "", nil
	}
	var value string
	err := db.QueryRow(`SELECT value FROM telegram_config WHERE key = ?`, key).Scan(&value)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return value, err
}

func saveSessionRecord(db *sql.DB, user AuthUser, data []byte) error {
	if db == nil || user.AccountID == "" {
		return nil
	}
	premium := 0
	if user.IsPremium {
		premium = 1
	}
	_, err := db.Exec(`INSERT INTO telegram_sessions(account_id, session_data, username, display_name, phone, is_premium, updated_at)
		VALUES(?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(account_id) DO UPDATE SET
			session_data = excluded.session_data,
			username = excluded.username,
			display_name = excluded.display_name,
			phone = excluded.phone,
			is_premium = excluded.is_premium,
			updated_at = excluded.updated_at`,
		user.AccountID, data, user.Username, user.DisplayName, user.Phone, premium, time.Now().Unix())
	if err != nil {
		return err
	}
	return saveConfig(db, configKeyAccount, user.AccountID)
}

func loadSessionRecord(db *sql.DB, accountID string) (AuthUser, []byte, error) {
	if db == nil || accountID == "" {
		return AuthUser{}, nil, sql.ErrNoRows
	}
	var user AuthUser
	var data []byte
	var premium int
	err := db.QueryRow(`SELECT account_id, session_data, username, display_name, phone, is_premium FROM telegram_sessions WHERE account_id = ?`, accountID).
		Scan(&user.AccountID, &data, &user.Username, &user.DisplayName, &user.Phone, &premium)
	if err != nil {
		return AuthUser{}, nil, err
	}
	user.IsPremium = premium != 0
	return user, data, nil
}

func deleteSessionRecord(db *sql.DB, accountID string) error {
	if db == nil {
		return nil
	}
	if accountID != "" {
		_, _ = db.Exec(`DELETE FROM telegram_sessions WHERE account_id = ?`, accountID)
		_, _ = db.Exec(`DELETE FROM telegram_peers WHERE account_id = ?`, accountID)
	}
	return saveConfig(db, configKeyAccount, "")
}

func upsertPeer(db *sql.DB, accountID string, p storedPeer) error {
	if db == nil || accountID == "" || p.ThreadID == "" || p.PeerType == "" {
		return nil
	}
	_, err := db.Exec(`INSERT INTO telegram_peers(account_id, thread_id, peer_type, peer_id, access_hash)
		VALUES(?,?,?,?,?)
		ON CONFLICT(account_id, thread_id) DO UPDATE SET
			peer_type=excluded.peer_type, peer_id=excluded.peer_id, access_hash=excluded.access_hash`,
		accountID, p.ThreadID, p.PeerType, p.PeerID, p.AccessHash)
	return err
}

func loadPeers(db *sql.DB, accountID string) ([]storedPeer, error) {
	if db == nil || accountID == "" {
		return nil, nil
	}
	rows, err := db.Query(`SELECT thread_id, peer_type, peer_id, access_hash FROM telegram_peers WHERE account_id = ?`, accountID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []storedPeer
	for rows.Next() {
		var p storedPeer
		if err := rows.Scan(&p.ThreadID, &p.PeerType, &p.PeerID, &p.AccessHash); err != nil {
			return nil, err
		}
		out = append(out, p)
	}
	return out, rows.Err()
}

func upsertThread(db *sql.DB, accountID string, t Thread) error {
	if db == nil || accountID == "" || t.ID == "" {
		return nil
	}
	folderJSON, _ := json.Marshal(t.FolderIDs)
	if len(folderJSON) == 0 {
		folderJSON = []byte("[]")
	}
	_, err := db.Exec(`INSERT INTO telegram_threads(
		account_id, thread_id, title, type, username, avatar_url,
		is_verified, is_forum, is_broadcast, is_pinned, is_muted, is_archived,
		unread_count, member_count, last_message_preview, last_message_timestamp,
		auto_delete_seconds, folder_ids_json, last_seen_text
	) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
	ON CONFLICT(account_id, thread_id) DO UPDATE SET
		title=excluded.title, type=excluded.type, username=excluded.username,
		avatar_url=excluded.avatar_url, is_verified=excluded.is_verified,
		is_forum=excluded.is_forum, is_broadcast=excluded.is_broadcast,
		is_pinned=excluded.is_pinned, is_muted=excluded.is_muted,
		is_archived=excluded.is_archived, unread_count=excluded.unread_count,
		member_count=excluded.member_count,
		last_message_preview=excluded.last_message_preview,
		last_message_timestamp=excluded.last_message_timestamp,
		auto_delete_seconds=excluded.auto_delete_seconds,
		folder_ids_json=excluded.folder_ids_json,
		last_seen_text=excluded.last_seen_text`,
		accountID, t.ID, t.Title, t.Type, t.Username, t.AvatarURL,
		boolToInt(t.IsVerified), boolToInt(t.IsForum), boolToInt(t.IsBroadcast),
		boolToInt(t.IsPinned), boolToInt(t.IsMuted), boolToInt(t.IsArchived),
		t.UnreadCount, t.MemberCount, t.LastMessagePreview, t.LastMessageTimestamp,
		t.AutoDeleteSeconds, string(folderJSON), t.LastSeenText)
	return err
}

func upsertMessage(db *sql.DB, accountID string, m Message) error {
	if db == nil || accountID == "" || m.ThreadID == "" || m.ID == 0 {
		return nil
	}
	payload, err := json.Marshal(m)
	if err != nil {
		return err
	}
	_, err = db.Exec(`INSERT INTO telegram_messages(
		account_id, thread_id, msg_id, sender_id, sender_name, is_outgoing,
		timestamp, text, topic_id, reply_to_id, is_pinned, payload_json
	) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)
	ON CONFLICT(account_id, thread_id, msg_id) DO UPDATE SET
		sender_id=excluded.sender_id, sender_name=excluded.sender_name,
		is_outgoing=excluded.is_outgoing, timestamp=excluded.timestamp,
		text=excluded.text, topic_id=excluded.topic_id,
		reply_to_id=excluded.reply_to_id, is_pinned=excluded.is_pinned,
		payload_json=excluded.payload_json`,
		accountID, m.ThreadID, m.ID, m.SenderID, m.SenderName, boolToInt(m.IsOutgoing),
		m.Timestamp, m.Text, m.TopicID, m.ReplyToID, boolToInt(m.IsPinned), string(payload))
	return err
}

func deleteMessageRecord(db *sql.DB, accountID, threadID string, msgID int64) error {
	if db == nil || accountID == "" || threadID == "" || msgID == 0 {
		return nil
	}
	_, err := db.Exec(`DELETE FROM telegram_messages WHERE account_id = ? AND thread_id = ? AND msg_id = ?`, accountID, threadID, msgID)
	return err
}

func upsertFolders(db *sql.DB, accountID string, folders []Folder) error {
	if db == nil || accountID == "" || len(folders) == 0 {
		return nil
	}
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	for _, f := range folders {
		payload, err := json.Marshal(f)
		if err != nil {
			_ = tx.Rollback()
			return err
		}
		if _, err := tx.Exec(`INSERT INTO telegram_folders(account_id, folder_id, title, payload_json)
			VALUES(?,?,?,?)
			ON CONFLICT(account_id, folder_id) DO UPDATE SET title=excluded.title, payload_json=excluded.payload_json`,
			accountID, f.ID, f.Title, string(payload)); err != nil {
			_ = tx.Rollback()
			return err
		}
	}
	return tx.Commit()
}

func upsertTopics(db *sql.DB, accountID, threadID string, topics []ForumTopic) error {
	if db == nil || accountID == "" || threadID == "" || len(topics) == 0 {
		return nil
	}
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	for _, t := range topics {
		payload, err := json.Marshal(t)
		if err != nil {
			_ = tx.Rollback()
			return err
		}
		if _, err := tx.Exec(`INSERT INTO telegram_topics(account_id, thread_id, topic_id, title, is_closed, payload_json)
			VALUES(?,?,?,?,?,?)
			ON CONFLICT(account_id, thread_id, topic_id) DO UPDATE SET title=excluded.title, is_closed=excluded.is_closed, payload_json=excluded.payload_json`,
			accountID, threadID, t.ID, t.Title, boolToInt(t.IsClosed), string(payload)); err != nil {
			_ = tx.Rollback()
			return err
		}
	}
	return tx.Commit()
}

func upsertScheduled(db *sql.DB, accountID, threadID string, items []ScheduledMessage) error {
	if db == nil || accountID == "" || threadID == "" || len(items) == 0 {
		return nil
	}
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	for _, s := range items {
		if _, err := tx.Exec(`INSERT INTO telegram_scheduled(account_id, thread_id, msg_id, text, schedule_date, topic_id)
			VALUES(?,?,?,?,?,?)
			ON CONFLICT(account_id, thread_id, msg_id) DO UPDATE SET text=excluded.text, schedule_date=excluded.schedule_date, topic_id=excluded.topic_id`,
			accountID, threadID, s.ID, s.Text, s.ScheduleDate, s.TopicID); err != nil {
			_ = tx.Rollback()
			return err
		}
	}
	return tx.Commit()
}

func deleteScheduledRecord(db *sql.DB, accountID, threadID string, msgID int64) error {
	if db == nil || accountID == "" || threadID == "" || msgID == 0 {
		return nil
	}
	_, err := db.Exec(`DELETE FROM telegram_scheduled WHERE account_id = ? AND thread_id = ? AND msg_id = ?`, accountID, threadID, msgID)
	return err
}

// dbSessionStorage implements gotd session.Storage backed by SQLite.
type dbSessionStorage struct {
	mu        sync.Mutex
	db        *sql.DB
	accountID func() string
	mem       []byte
}

func (s *dbSessionStorage) LoadSession(_ context.Context) ([]byte, error) {
	s.mu.Lock()
	if len(s.mem) > 0 {
		out := make([]byte, len(s.mem))
		copy(out, s.mem)
		s.mu.Unlock()
		return out, nil
	}
	s.mu.Unlock()
	if s.db == nil || s.accountID == nil {
		return nil, nil
	}
	acct := s.accountID()
	if acct == "" {
		return nil, nil
	}
	_, data, err := loadSessionRecord(s.db, acct)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if len(data) > 0 {
		s.mu.Lock()
		s.mem = make([]byte, len(data))
		copy(s.mem, data)
		s.mu.Unlock()
	}
	return data, nil
}

func (s *dbSessionStorage) StoreSession(_ context.Context, data []byte) error {
	s.mu.Lock()
	s.mem = make([]byte, len(data))
	copy(s.mem, data)
	s.mu.Unlock()
	if s.db == nil || s.accountID == nil {
		return nil
	}
	acct := s.accountID()
	if acct == "" {
		return nil
	}
	_, err := s.db.Exec(
		`INSERT INTO telegram_sessions(account_id, session_data, updated_at)
		 VALUES(?, ?, ?)
		 ON CONFLICT(account_id) DO UPDATE SET session_data = excluded.session_data, updated_at = excluded.updated_at`,
		acct, data, time.Now().Unix(),
	)
	return err
}

func (s *dbSessionStorage) Clear() {
	s.mu.Lock()
	for i := range s.mem {
		s.mem[i] = 0
	}
	s.mem = nil
	s.mu.Unlock()
}

func boolToInt(v bool) int {
	if v {
		return 1
	}
	return 0
}
