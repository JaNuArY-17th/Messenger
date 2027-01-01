package zalo

import (
	"context"
	"database/sql"
	"net/http"
	"net/url"
	"os"
	"strings"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

// A portable archive contains only the selected account's conversation data.
// Credentials, outbox, drafts and assistant permissions are deliberately excluded.
type backupTable struct{ name, columns, schema string }

var backupTables = []backupTable{
	{"zalo_threads", "account,id,title,avatar,snippet,updated,unread,is_group", "account TEXT,id TEXT,title TEXT,avatar TEXT,snippet TEXT,updated INTEGER,unread INTEGER,is_group INTEGER,PRIMARY KEY(account,id)"},
	{"zalo_messages", "account,thread,id,sender,name,body,ts,outgoing,recalled", "account TEXT,thread TEXT,id TEXT,sender TEXT,name TEXT,body TEXT,ts INTEGER,outgoing INTEGER,recalled INTEGER,PRIMARY KEY(account,thread,id)"},
	{"zalo_message_media", "account,thread,message,attachments", "account TEXT,thread TEXT,message TEXT,attachments TEXT,PRIMARY KEY(account,thread,message)"},
	{"zalo_message_meta", "account,thread,message,data", "account TEXT,thread TEXT,message TEXT,data TEXT,PRIMARY KEY(account,thread,message)"},
	{"zalo_message_replies", "account,thread,message,data", "account TEXT,thread TEXT,message TEXT,data TEXT,PRIMARY KEY(account,thread,message)"},
	{"zalo_message_reactions", "account,thread,message,reactor_id,icon,updated_at", "account TEXT,thread TEXT,message TEXT,reactor_id TEXT,icon TEXT,updated_at INTEGER,PRIMARY KEY(account,thread,message,reactor_id)"},
	{"zalo_message_flags", "account,thread,message,starred,local_pinned", "account TEXT,thread TEXT,message TEXT,starred INTEGER,local_pinned INTEGER,PRIMARY KEY(account,thread,message)"},
	{"zalo_quick_replies", "account,id,shortcut,text", "account TEXT,id TEXT,shortcut TEXT,text TEXT,PRIMARY KEY(account,id),UNIQUE(account,shortcut)"},
	{"zalo_local_reminders", "account,id,thread,title,remind_at,completed", "account TEXT,id TEXT,thread TEXT,title TEXT,remind_at INTEGER,completed INTEGER,PRIMARY KEY(account,id)"},
	{"zalo_read_receipts", "account,thread,contact_id,read_at", "account TEXT,thread TEXT,contact_id TEXT,read_at INTEGER,PRIMARY KEY(account,thread,contact_id)"},
}

// copyBackupRows uses fixed table and column names, with the account bound as a parameter.
type backupReader interface {
	QueryContext(context.Context, string, ...any) (*sql.Rows, error)
}

func copyBackupRows(ctx *http.Request, source backupReader, dest *sql.Tx, account string) error {
	for _, table := range backupTables {
		if table.name == "zalo_quick_replies" || table.name == "zalo_local_reminders" || table.name == "zalo_read_receipts" {
			// Backups created before local quick replies do not contain this table.
			rows, err := source.QueryContext(ctx.Context(), "SELECT name FROM sqlite_master WHERE type='table' AND name=?", table.name)
			if err != nil {
				return err
			}
			exists := rows.Next()
			err = rows.Err()
			rows.Close()
			if err != nil {
				return err
			}
			if !exists {
				continue
			}
		}
		rows, err := source.QueryContext(ctx.Context(), "SELECT "+table.columns+" FROM "+table.name+" WHERE account=?", account)
		if err != nil {
			return err
		}
		cols := strings.Split(table.columns, ",")
		placeholders := strings.TrimSuffix(strings.Repeat("?,", len(cols)), ",")
		stmt, err := dest.PrepareContext(ctx.Context(), "INSERT OR IGNORE INTO "+table.name+" ("+table.columns+") VALUES("+placeholders+")")
		if err != nil {
			rows.Close()
			return err
		}
		for rows.Next() {
			values := make([]any, len(cols))
			pointers := make([]any, len(cols))
			for i := range values {
				pointers[i] = &values[i]
			}
			if err = rows.Scan(pointers...); err != nil {
				break
			}
			if _, err = stmt.ExecContext(ctx.Context(), values...); err != nil {
				break
			}
		}
		if err == nil {
			err = rows.Err()
		}
		rows.Close()
		stmt.Close()
		if err != nil {
			return err
		}
	}
	return nil
}

func archiveDSN(path, mode string) string {
	q := url.Values{}
	q.Set("mode", mode)
	if mode == "ro" {
		q.Set("immutable", "1")
	}
	return (&url.URL{Scheme: "file", Path: path, RawQuery: q.Encode()}).String()
}

func (s *state) sqliteBackup(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	var in struct {
		Path string `json:"path"`
	}
	if account == "" {
		http.Error(w, "Account required", 401)
		return
	}
	if !decode(w, r, &in) {
		return
	}
	safePath, info, pathErr := s.resolveSafeUserFile(in.Path, []string{".db", ".sqlite", ".sqlite3"}, r.Method != "POST")
	if pathErr != nil {
		http.Error(w, "Invalid path", 400)
		return
	}
	if r.Method == "POST" {
		// Create exclusively so an existing user file can never be overwritten.
		file, err := os.OpenFile(safePath, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
		if err != nil {
			http.Error(w, "Cannot create backup", 409)
			return
		}
		file.Close()
		ok := false
		defer func() {
			if !ok {
				_ = os.Remove(safePath)
			}
		}()
		db, err := sql.Open("sqlite3", archiveDSN(safePath, "rw"))
		if err != nil {
			http.Error(w, "Cannot open backup", 500)
			return
		}
		defer db.Close()
		tx, err := db.BeginTx(r.Context(), nil)
		if err != nil {
			http.Error(w, "Cannot create backup", 500)
			return
		}
		defer tx.Rollback()
		_, err = tx.ExecContext(r.Context(), "CREATE TABLE zalo_backup_info(version INTEGER NOT NULL,account TEXT NOT NULL)")
		if err == nil {
			_, err = tx.ExecContext(r.Context(), "INSERT INTO zalo_backup_info VALUES(1,?)", account)
		}
		for _, table := range backupTables {
			if err != nil {
				break
			}
			_, err = tx.ExecContext(r.Context(), "CREATE TABLE "+table.name+" ("+table.schema+")")
		}
		if err == nil {
			var snapshot *sql.Tx
			snapshot, err = s.db.BeginTx(r.Context(), &sql.TxOptions{ReadOnly: true})
			if err == nil {
				err = copyBackupRows(r, snapshot, tx, account)
				_ = snapshot.Rollback()
			}
		}
		if err != nil || tx.Commit() != nil {
			http.Error(w, "Backup failed", 500)
			return
		}
		ok = true
		httpapi.WriteJSON(w, map[string]string{"state": "exported"})
		return
	}
	if info == nil || info.Size() > 2<<30 {
		http.Error(w, "Invalid backup", 400)
		return
	}
	db, err := sql.Open("sqlite3", archiveDSN(safePath, "ro"))
	if err != nil {
		http.Error(w, "Invalid backup", 400)
		return
	}
	defer db.Close()
	var version int
	var owner string
	if db.QueryRowContext(r.Context(), "SELECT version,account FROM zalo_backup_info LIMIT 1").Scan(&version, &owner) != nil || version != 1 || owner != account {
		http.Error(w, "Backup does not match this account", 400)
		return
	}
	tx, err := s.db.BeginTx(r.Context(), nil)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer tx.Rollback()
	if err = copyBackupRows(r, db, tx, account); err != nil {
		http.Error(w, "Invalid backup", 400)
		return
	}
	// Some development builds do not include SQLite FTS5.
	var hasFTS int
	if err = tx.QueryRowContext(r.Context(), "SELECT count(*) FROM sqlite_master WHERE name='zalo_messages_fts'").Scan(&hasFTS); err != nil {
		http.Error(w, "Could not inspect search index", 500)
		return
	}
	if hasFTS != 0 {
		if _, err = tx.ExecContext(r.Context(), "DELETE FROM zalo_messages_fts WHERE account=?", account); err != nil {
			http.Error(w, "Could not update search index", 500)
			return
		}
		if _, err = tx.ExecContext(r.Context(), `INSERT INTO zalo_messages_fts(account,thread,id,body)
			SELECT account,thread,id,body FROM zalo_messages WHERE account=? AND body<>'' AND recalled=0`, account); err != nil {
			http.Error(w, "Could not update search index", 500)
			return
		}
	}
	if err = tx.Commit(); err != nil {
		http.Error(w, "Import failed", 500)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "imported"})
}
