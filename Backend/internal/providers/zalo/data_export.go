package zalo

import (
	"context"
	"database/sql"
	"encoding/json"
	"io"
	"net/http"
	"os"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

// exportHistory writes only the selected account's locally stored conversation data.
// Session credentials, drafts and pending sends are excluded.
func exportHistory(ctx context.Context, db *sql.DB, account string, writer io.Writer) error {
	tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return err
	}
	defer tx.Rollback()
	rows, err := tx.QueryContext(ctx, `SELECT m.thread,m.id,m.sender,m.name,m.body,m.ts,m.outgoing,m.recalled,
        coalesce(a.attachments,'[]'),coalesce(t.title,''),coalesce(t.avatar,''),coalesce(f.starred,0),coalesce(f.local_pinned,0),coalesce(r.data,'')
        FROM zalo_messages m LEFT JOIN zalo_message_media a
        ON a.account=m.account AND a.thread=m.thread AND a.message=m.id
        LEFT JOIN zalo_threads t ON t.account=m.account AND t.id=m.thread
        LEFT JOIN zalo_message_flags f ON f.account=m.account AND f.thread=m.thread AND f.message=m.id
        LEFT JOIN zalo_message_replies r ON r.account=m.account AND r.thread=m.thread AND r.message=m.id
        WHERE m.account=? ORDER BY m.thread,m.ts,m.id`, account)
	if err != nil {
		return err
	}
	defer rows.Close()
	encoder := json.NewEncoder(writer)
	for rows.Next() {
		var thread, id, sender, name, body, attachments, title, avatar, replyJSON string
		var timestamp int64
		var outgoing, recalled, starred, pinned bool
		if err := rows.Scan(&thread, &id, &sender, &name, &body, &timestamp, &outgoing, &recalled, &attachments, &title, &avatar, &starred, &pinned, &replyJSON); err != nil {
			return err
		}
		var media json.RawMessage = []byte(attachments)
		if !json.Valid(media) {
			media = []byte("[]")
		}
		item := map[string]any{"account": account, "threadID": thread, "id": id, "senderID": sender, "senderName": name, "body": body,
			"timestamp": timestamp, "outgoing": outgoing, "recalled": recalled, "attachments": media,
			"threadTitle": title, "threadAvatar": avatar, "starred": starred, "pinned": pinned}
		if json.Valid([]byte(replyJSON)) {
			item["replyTo"] = json.RawMessage(replyJSON)
		}
		if err := encoder.Encode(item); err != nil {
			return err
		}
	}
	if err := rows.Err(); err != nil {
		return err
	}
	return tx.Commit()
}

func (s *state) exportData(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	if account == "" {
		http.Error(w, "Account required", 401)
		return
	}
	var in struct {
		Path string `json:"path"`
	}
	if !decode(w, r, &in) {
		http.Error(w, "Invalid export path", 400)
		return
	}
	safePath, _, pathErr := s.resolveSafeUserFile(in.Path, []string{".jsonl", ".json"}, false)
	if pathErr != nil {
		http.Error(w, "Invalid export path", 400)
		return
	}
	file, err := os.OpenFile(safePath, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		http.Error(w, "Cannot create export file", 409)
		return
	}
	err = exportHistory(r.Context(), s.db, account, file)
	closeErr := file.Close()
	if err != nil || closeErr != nil {
		_ = os.Remove(safePath)
		http.Error(w, "Export failed", 500)
		return
	}
	httpapi.WriteJSON(w, map[string]string{"state": "exported"})
}
