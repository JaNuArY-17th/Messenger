package schema

import (
	"context"
	"database/sql"
	"fmt"
	"strings"
)

const CurrentDatabaseSchemaVersion = 20

func CheckDatabaseSchemaVersion(db *sql.DB) error {
	var version int
	if err := db.QueryRow(`PRAGMA user_version`).Scan(&version); err != nil {
		return err
	}
	if version > CurrentDatabaseSchemaVersion {
		return fmt.Errorf("database schema version %d is newer than supported version %d", version, CurrentDatabaseSchemaVersion)
	}
	return nil
}

// MigrateDatabaseSchema applies idempotent upgrades, recording each version
// only after its migration succeeds so interrupted upgrades can be retried.
// EnsureBaseSchema creates the original app tables. The SQL is extracted
// verbatim from main() so tests can bootstrap the exact production schema
// before running migrations.
func EnsureBaseSchema(db *sql.DB) error {
	_, err := db.Exec(`PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; CREATE TABLE IF NOT EXISTS backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); CREATE TABLE IF NOT EXISTS threads (id TEXT PRIMARY KEY, title TEXT NOT NULL, snippet TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, unread INTEGER NOT NULL DEFAULT 0, folder TEXT NOT NULL DEFAULT 'inbox', last_read_at INTEGER NOT NULL DEFAULT 0, is_group INTEGER NOT NULL DEFAULT 0, is_e2ee INTEGER NOT NULL DEFAULT 0); CREATE INDEX IF NOT EXISTS threads_folder_updated_id ON threads(folder, updated_at DESC, id DESC); CREATE INDEX IF NOT EXISTS threads_unread_folder_updated_id ON threads(unread, folder, updated_at DESC, id DESC); CREATE TABLE IF NOT EXISTS thread_mutes (thread_id TEXT PRIMARY KEY REFERENCES threads(id) ON DELETE CASCADE, muted INTEGER NOT NULL); CREATE TABLE IF NOT EXISTS contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT ''); CREATE TABLE IF NOT EXISTS thread_participants (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '', PRIMARY KEY(thread_id, contact_id)); CREATE INDEX IF NOT EXISTS thread_participants_thread ON thread_participants(thread_id); CREATE TABLE IF NOT EXISTS messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0); CREATE INDEX IF NOT EXISTS messages_thread_timestamp ON messages(thread_id, timestamp DESC); CREATE TABLE IF NOT EXISTS thread_message_ranges (thread_id TEXT PRIMARY KEY, has_more_before INTEGER NOT NULL, updated_at INTEGER NOT NULL); CREATE TABLE IF NOT EXISTS message_attachments (attachment_id TEXT PRIMARY KEY, message_id TEXT NOT NULL, filename TEXT NOT NULL DEFAULT '', mime_type TEXT NOT NULL DEFAULT '', playable_url TEXT NOT NULL DEFAULT '', preview_url TEXT NOT NULL DEFAULT '', preview_width INTEGER NOT NULL DEFAULT 0, preview_height INTEGER NOT NULL DEFAULT 0); CREATE INDEX IF NOT EXISTS attachments_message ON message_attachments(message_id); CREATE TABLE IF NOT EXISTS reactions (message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE, actor_id TEXT NOT NULL, emoji TEXT NOT NULL, count INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(message_id, actor_id)); CREATE INDEX IF NOT EXISTS reactions_message ON reactions(message_id); CREATE TABLE IF NOT EXISTS outbox (request_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, body TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'queued', created_at INTEGER NOT NULL, payload_hash TEXT NOT NULL DEFAULT ''); CREATE INDEX IF NOT EXISTS outbox_state_created ON outbox(state, created_at); CREATE TABLE IF NOT EXISTS sync_events (sequence INTEGER PRIMARY KEY AUTOINCREMENT, thread_id TEXT NOT NULL); CREATE INDEX IF NOT EXISTS sync_events_thread_sequence ON sync_events(thread_id, sequence);`)
	return err
}

func MigrateDatabaseSchema(ctx context.Context, db *sql.DB) error {
	var version int
	if err := db.QueryRowContext(ctx, `PRAGMA user_version`).Scan(&version); err != nil {
		return err
	}
	if version > CurrentDatabaseSchemaVersion {
		return fmt.Errorf("database schema version %d is newer than supported version %d", version, CurrentDatabaseSchemaVersion)
	}
	for version < CurrentDatabaseSchemaVersion {
		next := version + 1
		switch next {
		case 1:
			if err := EnsureThreadColumns(db); err != nil {
				return fmt.Errorf("schema migration %d: upgrade thread columns: %w", next, err)
			}
			if err := EnsureMessageIndexes(ctx, db); err != nil {
				return fmt.Errorf("schema migration %d: create message indexes: %w", next, err)
			}
			if err := EnsureMessageSearch(ctx, db); err != nil {
				return fmt.Errorf("schema migration %d: initialize message search: %w", next, err)
			}
		case 2:
			if err := EnsureTableColumn(db, "outbox", "payload_hash", `ALTER TABLE outbox ADD COLUMN payload_hash TEXT NOT NULL DEFAULT ''`); err != nil {
				return fmt.Errorf("schema migration %d: add outbox payload fingerprint: %w", next, err)
			}
		case 3:
			if _, err := db.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS typing_indicators (thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, expires_at INTEGER NOT NULL, PRIMARY KEY(thread_id, sender_id)); CREATE INDEX IF NOT EXISTS typing_indicators_expiry ON typing_indicators(expires_at)`); err != nil {
				return fmt.Errorf("schema migration %d: create typing indicator storage: %w", next, err)
			}
		case 4:
			if _, err := db.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS drafts (account_id TEXT NOT NULL, thread_id TEXT NOT NULL, body TEXT NOT NULL, updated_at INTEGER NOT NULL, PRIMARY KEY(account_id, thread_id)); CREATE INDEX IF NOT EXISTS drafts_updated_at ON drafts(account_id, updated_at)`); err != nil {
				return fmt.Errorf("schema migration %d: create draft storage: %w", next, err)
			}
		case 5:
			if _, err := db.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT ''); CREATE TABLE IF NOT EXISTS thread_participants (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '', PRIMARY KEY(thread_id, contact_id)); CREATE INDEX IF NOT EXISTS thread_participants_thread ON thread_participants(thread_id)`); err != nil {
				return fmt.Errorf("schema migration %d: create contact and participant storage: %w", next, err)
			}
		case 6:
			columnUpgrades := []struct {
				table     string
				column    string
				statement string
			}{
				{"threads", "avatar_url", `ALTER TABLE threads ADD COLUMN avatar_url TEXT NOT NULL DEFAULT ''`},
				{"messages", "send_status", `ALTER TABLE messages ADD COLUMN send_status INTEGER NOT NULL DEFAULT 0`},
				{"messages", "reply_to_id", `ALTER TABLE messages ADD COLUMN reply_to_id TEXT NOT NULL DEFAULT ''`},
				{"messages", "reply_to_sender_id", `ALTER TABLE messages ADD COLUMN reply_to_sender_id TEXT NOT NULL DEFAULT ''`},
				{"messages", "reply_to_snippet", `ALTER TABLE messages ADD COLUMN reply_to_snippet TEXT NOT NULL DEFAULT ''`},
				{"messages", "unsent", `ALTER TABLE messages ADD COLUMN unsent INTEGER NOT NULL DEFAULT 0`},
				{"message_attachments", "attachment_kind", `ALTER TABLE message_attachments ADD COLUMN attachment_kind TEXT NOT NULL DEFAULT ''`},
				{"message_attachments", "file_size", `ALTER TABLE message_attachments ADD COLUMN file_size INTEGER NOT NULL DEFAULT 0`},
				{"message_attachments", "duration_ms", `ALTER TABLE message_attachments ADD COLUMN duration_ms INTEGER NOT NULL DEFAULT 0`},
				{"message_attachments", "media_key", `ALTER TABLE message_attachments ADD COLUMN media_key BLOB`},
				{"message_attachments", "file_sha256", `ALTER TABLE message_attachments ADD COLUMN file_sha256 BLOB`},
				{"message_attachments", "file_enc_sha256", `ALTER TABLE message_attachments ADD COLUMN file_enc_sha256 BLOB`},
				{"message_attachments", "direct_path", `ALTER TABLE message_attachments ADD COLUMN direct_path TEXT NOT NULL DEFAULT ''`},
				{"message_attachments", "media_type", `ALTER TABLE message_attachments ADD COLUMN media_type TEXT NOT NULL DEFAULT ''`},
				{"message_attachments", "is_encrypted", `ALTER TABLE message_attachments ADD COLUMN is_encrypted INTEGER NOT NULL DEFAULT 0`},
			}
			for _, upgrade := range columnUpgrades {
				if err := EnsureTableColumn(db, upgrade.table, upgrade.column, upgrade.statement); err != nil {
					return fmt.Errorf("schema migration %d: add %s.%s: %w", next, upgrade.table, upgrade.column, err)
				}
			}
			if _, err := db.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS thread_read_receipts (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, read_at INTEGER NOT NULL, PRIMARY KEY(thread_id, contact_id)); CREATE INDEX IF NOT EXISTS thread_read_receipts_thread ON thread_read_receipts(thread_id)`); err != nil {
				return fmt.Errorf("schema migration %d: create read receipts storage: %w", next, err)
			}
		case 7:
			if err := EnsureTableColumn(db, "message_attachments", "local_data", `ALTER TABLE message_attachments ADD COLUMN local_data BLOB`); err != nil {
				return fmt.Errorf("schema migration %d: add message_attachments.local_data: %w", next, err)
			}
		case 8:
			v8Columns := []struct {
				table     string
				column    string
				statement string
			}{
				{"message_attachments", "object_id", `ALTER TABLE message_attachments ADD COLUMN object_id TEXT NOT NULL DEFAULT ''`},
				{"message_attachments", "server_media_type", `ALTER TABLE message_attachments ADD COLUMN server_media_type TEXT NOT NULL DEFAULT ''`},
				{"message_attachments", "url_expires_at", `ALTER TABLE message_attachments ADD COLUMN url_expires_at INTEGER NOT NULL DEFAULT 0`},
			}
			for _, upgrade := range v8Columns {
				if err := EnsureTableColumn(db, upgrade.table, upgrade.column, upgrade.statement); err != nil {
					return fmt.Errorf("schema migration %d: add %s.%s: %w", next, upgrade.table, upgrade.column, err)
				}
			}
			if _, err := db.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS hybrid_thread_mappings (fb_thread_key TEXT PRIMARY KEY, wa_thread_jid TEXT NOT NULL, thread_type INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL); CREATE INDEX IF NOT EXISTS hybrid_thread_mappings_wa ON hybrid_thread_mappings(wa_thread_jid); CREATE TABLE IF NOT EXISTS thread_cutovers (e2ee_thread_id TEXT PRIMARY KEY, open_thread_id TEXT NOT NULL, show_open_history INTEGER NOT NULL DEFAULT 1, timestamp_ms INTEGER NOT NULL DEFAULT 0)`); err != nil {
				return fmt.Errorf("schema migration %d: create hybrid mapping and cutover storage: %w", next, err)
			}
			// Reset prematurely poisoned pagination bounds and incomplete/empty E2EE backfill cursors.
			if exists, err := TableExists(ctx, db, "thread_message_ranges"); err != nil {
				return fmt.Errorf("schema migration %d: check thread_message_ranges: %w", next, err)
			} else if exists {
				if _, err := db.ExecContext(ctx, `DELETE FROM thread_message_ranges`); err != nil {
					return fmt.Errorf("schema migration %d: reset message ranges: %w", next, err)
				}
			}
			if err := ClearPoisonedEncryptedBackfillCursors(ctx, db); err != nil {
				return fmt.Errorf("schema migration %d: reset E2EE backfill cursors: %w", next, err)
			}
		case 9:
			if err := EnsureTableColumn(db, "messages", "sticker_id", `ALTER TABLE messages ADD COLUMN sticker_id INTEGER NOT NULL DEFAULT 0`); err != nil {
				return fmt.Errorf("schema migration %d: add messages.sticker_id: %w", next, err)
			}
		case 10:
			if err := EnsureTableColumn(db, "messages", "is_edited", `ALTER TABLE messages ADD COLUMN is_edited INTEGER NOT NULL DEFAULT 0`); err != nil {
				return fmt.Errorf("schema migration %d: add messages.is_edited: %w", next, err)
			}
		case 11:
			if _, err := db.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS polls (poll_id INTEGER PRIMARY KEY, thread_id TEXT NOT NULL DEFAULT '', message_id TEXT NOT NULL DEFAULT '', question TEXT NOT NULL DEFAULT '', updated_at_ms INTEGER NOT NULL DEFAULT 0); CREATE TABLE IF NOT EXISTS poll_options (poll_id INTEGER NOT NULL, option_id INTEGER NOT NULL, option_text TEXT NOT NULL DEFAULT '', sort_key INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(poll_id, option_id)); CREATE TABLE IF NOT EXISTS poll_votes (poll_id INTEGER NOT NULL, option_id INTEGER NOT NULL, voter_id INTEGER NOT NULL, voted_at_ms INTEGER NOT NULL DEFAULT 0, vote_count INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(poll_id, option_id, voter_id)); CREATE INDEX IF NOT EXISTS polls_message ON polls(message_id); CREATE INDEX IF NOT EXISTS polls_thread ON polls(thread_id)`); err != nil {
				return fmt.Errorf("schema migration %d: create poll storage: %w", next, err)
			}
		case 12:
			// Group member admin status. Nullable on purpose: NULL means
			// Messenger has not reported admin status for that member yet,
			// and the app must not claim a role it has not observed.
			if err := EnsureTableColumn(db, "thread_participants", "is_admin", `ALTER TABLE thread_participants ADD COLUMN is_admin INTEGER`); err != nil {
				return fmt.Errorf("schema migration %d: add thread_participants.is_admin: %w", next, err)
			}
		case 13:
			if _, err := db.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS pinned_messages (thread_id TEXT NOT NULL, message_id TEXT NOT NULL, pinned_at INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(thread_id, message_id));
                CREATE TABLE IF NOT EXISTS forward_requests (request_id TEXT PRIMARY KEY, source_id TEXT NOT NULL, target_id TEXT NOT NULL, offline_id TEXT NOT NULL, state TEXT NOT NULL, message_id TEXT NOT NULL DEFAULT '');
                CREATE UNIQUE INDEX IF NOT EXISTS forward_offline_id ON forward_requests(offline_id);
                CREATE UNIQUE INDEX IF NOT EXISTS forward_pending_pair ON forward_requests(source_id,target_id) WHERE state='uncertain'`); err != nil {
				return fmt.Errorf("schema migration %d: create message action storage: %w", next, err)
			}
		case 14:
			if err := EnsureTableColumn(db, "threads", "unread_message_count", `ALTER TABLE threads ADD COLUMN unread_message_count INTEGER`); err != nil {
				return fmt.Errorf("schema migration %d: add unread message count: %w", next, err)
			}
			if err := EnsureTableColumn(db, "threads", "unread_snapshot_at", `ALTER TABLE threads ADD COLUMN unread_snapshot_at INTEGER NOT NULL DEFAULT 0`); err != nil {
				return fmt.Errorf("schema migration %d: add unread snapshot timestamp: %w", next, err)
			}
			if TableColumnExists(ctx, db, "threads", "updated_at") {
				if _, err := db.ExecContext(ctx, `UPDATE threads SET unread_message_count=0,
					unread_snapshot_at=MAX(updated_at,last_read_at)
					WHERE unread=0 AND unread_message_count IS NULL`); err != nil {
					return fmt.Errorf("schema migration %d: initialize read threads: %w", next, err)
				}
			}
		case 15:
			if err := EnsureTableColumn(db, "message_attachments", "link_description", `ALTER TABLE message_attachments ADD COLUMN link_description TEXT NOT NULL DEFAULT ''`); err != nil {
				return fmt.Errorf("schema migration %d: add link description: %w", next, err)
			}
		case 16:
			for _, col := range []string{"custom_emoji", "custom_emoji_image_url"} {
				if err := EnsureTableColumn(db, "threads", col, "ALTER TABLE threads ADD COLUMN "+col+" TEXT NOT NULL DEFAULT ''"); err != nil {
					return fmt.Errorf("schema migration %d: add %s: %w", next, col, err)
				}
			}
		case 17:
			if err := EnsureTableColumn(db, "messages", "mentions", `ALTER TABLE messages ADD COLUMN mentions TEXT NOT NULL DEFAULT ''`); err != nil {
				return fmt.Errorf("schema migration %d: add message mentions: %w", next, err)
			}
		case 18:
			if _, err := db.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS thread_delivery_receipts (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, delivered_at INTEGER NOT NULL, PRIMARY KEY(thread_id, contact_id)); CREATE INDEX IF NOT EXISTS thread_delivery_receipts_thread ON thread_delivery_receipts(thread_id)`); err != nil {
				return fmt.Errorf("schema migration %d: create delivery receipts storage: %w", next, err)
			}
			if err := EnsureTableColumn(db, "messages", "delivered_at", `ALTER TABLE messages ADD COLUMN delivered_at INTEGER NOT NULL DEFAULT 0`); err != nil {
				return fmt.Errorf("schema migration %d: add messages.delivered_at: %w", next, err)
			}
		case 19:
			if err := EnsureTableColumn(db, "messages", "is_admin", `ALTER TABLE messages ADD COLUMN is_admin INTEGER NOT NULL DEFAULT 0`); err != nil {
				return fmt.Errorf("schema migration %d: add messages.is_admin: %w", next, err)
			}
		case 20:
			if err := EnsureTableColumn(db, "thread_mutes", "mute_until_ms", `ALTER TABLE thread_mutes ADD COLUMN mute_until_ms INTEGER NOT NULL DEFAULT 0`); err != nil {
				return fmt.Errorf("schema migration %d: add thread_mutes.mute_until_ms: %w", next, err)
			}
		default:
			return fmt.Errorf("no migration registered for schema version %d", next)
		}
		if _, err := db.ExecContext(ctx, fmt.Sprintf(`PRAGMA user_version = %d`, next)); err != nil {
			return fmt.Errorf("record schema version %d: %w", next, err)
		}
		version = next
	}
	return nil
}

func EnsureTableColumn(db *sql.DB, table, column, alterStatement string) error {
	var tableCount int
	if err := db.QueryRow(`SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name=?`, table).Scan(&tableCount); err != nil {
		return err
	}
	if tableCount == 0 {
		return nil
	}
	rows, err := db.Query(fmt.Sprintf(`PRAGMA table_info("%s")`, table))
	if err != nil {
		return err
	}
	for rows.Next() {
		var cid, notNull, primaryKey int
		var name, dataType string
		var defaultValue any
		if err := rows.Scan(&cid, &name, &dataType, &notNull, &defaultValue, &primaryKey); err != nil {
			_ = rows.Close()
			return err
		}
		if name == column {
			return rows.Close()
		}
	}
	if err := rows.Err(); err != nil {
		_ = rows.Close()
		return err
	}
	if err := rows.Close(); err != nil {
		return err
	}
	_, err = db.Exec(alterStatement)
	return err
}

func TableColumnExists(ctx context.Context, db *sql.DB, table, column string) bool {
	rows, err := db.QueryContext(ctx, fmt.Sprintf(`PRAGMA table_info("%s")`, table))
	if err != nil {
		return false
	}
	defer rows.Close()
	for rows.Next() {
		var cid, notNull, primaryKey int
		var name, dataType string
		var defaultValue any
		if err := rows.Scan(&cid, &name, &dataType, &notNull, &defaultValue, &primaryKey); err != nil {
			return false
		}
		if name == column {
			return true
		}
	}
	return false
}

func TableExists(ctx context.Context, db *sql.DB, table string) (bool, error) {
	var count int
	if err := db.QueryRowContext(ctx, `SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name=?`, table).Scan(&count); err != nil {
		return false, err
	}
	return count > 0, nil
}

func ClearPoisonedEncryptedBackfillCursors(ctx context.Context, db *sql.DB) error {
	hasMeta, err := TableExists(ctx, db, "backend_meta")
	if err != nil || !hasMeta {
		return err
	}
	if _, err := db.ExecContext(ctx, `DELETE FROM backend_meta WHERE key LIKE 'secure_history_backfill:%' AND (value = 'failed' OR value NOT LIKE '%"complete":true%')`); err != nil {
		return err
	}
	hasMessages, err := TableExists(ctx, db, "messages")
	if err != nil || !hasMessages {
		return err
	}
	rows, err := db.QueryContext(ctx, `SELECT key FROM backend_meta WHERE key LIKE 'secure_history_backfill:%'`)
	if err != nil {
		return err
	}
	var keys []string
	for rows.Next() {
		var key string
		if err := rows.Scan(&key); err != nil {
			_ = rows.Close()
			return err
		}
		keys = append(keys, key)
	}
	if err := rows.Err(); err != nil {
		_ = rows.Close()
		return err
	}
	if err := rows.Close(); err != nil {
		return err
	}
	for _, key := range keys {
		// Key format: secure_history_backfill:<userID>:<threadID>
		parts := strings.SplitN(key, ":", 3)
		if len(parts) != 3 || parts[2] == "" {
			continue
		}
		var msgCount int
		if err := db.QueryRowContext(ctx, `SELECT COUNT(*) FROM messages WHERE thread_id=?`, parts[2]).Scan(&msgCount); err != nil {
			return err
		}
		if msgCount == 0 {
			if _, err := db.ExecContext(ctx, `DELETE FROM backend_meta WHERE key=?`, key); err != nil {
				return err
			}
		}
	}
	return nil
}
