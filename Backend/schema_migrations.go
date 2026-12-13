package main

import (
	"context"
	"database/sql"
	"fmt"
)

const currentDatabaseSchemaVersion = 5

func checkDatabaseSchemaVersion(db *sql.DB) error {
	var version int
	if err := db.QueryRow(`PRAGMA user_version`).Scan(&version); err != nil {
		return err
	}
	if version > currentDatabaseSchemaVersion {
		return fmt.Errorf("database schema version %d is newer than supported version %d", version, currentDatabaseSchemaVersion)
	}
	return nil
}

// migrateDatabaseSchema applies idempotent upgrades, recording each version
// only after its migration succeeds so interrupted upgrades can be retried.
func migrateDatabaseSchema(ctx context.Context, db *sql.DB) error {
	var version int
	if err := db.QueryRowContext(ctx, `PRAGMA user_version`).Scan(&version); err != nil {
		return err
	}
	if version > currentDatabaseSchemaVersion {
		return fmt.Errorf("database schema version %d is newer than supported version %d", version, currentDatabaseSchemaVersion)
	}
	for version < currentDatabaseSchemaVersion {
		next := version + 1
		switch next {
		case 1:
			if err := ensureThreadColumns(db); err != nil {
				return fmt.Errorf("schema migration %d: upgrade thread columns: %w", next, err)
			}
			if err := ensureMessageIndexes(ctx, db); err != nil {
				return fmt.Errorf("schema migration %d: create message indexes: %w", next, err)
			}
			if err := ensureMessageSearch(ctx, db); err != nil {
				return fmt.Errorf("schema migration %d: initialize message search: %w", next, err)
			}
		case 2:
			if err := ensureTableColumn(db, "outbox", "payload_hash", `ALTER TABLE outbox ADD COLUMN payload_hash TEXT NOT NULL DEFAULT ''`); err != nil {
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

func ensureTableColumn(db *sql.DB, table, column, alterStatement string) error {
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
