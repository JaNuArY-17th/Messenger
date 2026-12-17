package messenger

import (
	"context"
	"database/sql"
	"errors"
	"net/http"
)

type uncertainSend struct {
	ClientRequestID string `json:"clientRequestID"`
	ThreadID        string `json:"threadID"`
	Body            string `json:"body"`
	CreatedAt       int64  `json:"createdAt"`
}

func recoverInterruptedOutbox(ctx context.Context, db *sql.DB) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err := tx.ExecContext(ctx, `UPDATE outbox SET state='failed' WHERE state='queued'`); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `UPDATE outbox SET state='uncertain' WHERE state='sending'`); err != nil {
		return err
	}
	return tx.Commit()
}

func registerOutboxRoutes(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/outbox/{requestID}", func(w http.ResponseWriter, r *http.Request) {
		var status string
		err := state.db.QueryRowContext(r.Context(), `SELECT state FROM outbox WHERE request_id=?`, r.PathValue("requestID")).Scan(&status)
		if errors.Is(err, sql.ErrNoRows) {
			http.Error(w, "outbox request not found", http.StatusNotFound)
			return
		}
		if err != nil {
			http.Error(w, "outbox unavailable", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]string{"state": status})
	})
	mux.HandleFunc("GET /v1/outbox/uncertain", func(w http.ResponseWriter, r *http.Request) {
		rows, err := state.db.QueryContext(r.Context(), `SELECT request_id, thread_id, body, created_at FROM outbox WHERE state='uncertain' ORDER BY created_at DESC`)
		if err != nil {
			http.Error(w, "outbox unavailable", http.StatusInternalServerError)
			return
		}
		defer rows.Close()
		items := make([]uncertainSend, 0)
		for rows.Next() {
			var item uncertainSend
			if err := rows.Scan(&item.ClientRequestID, &item.ThreadID, &item.Body, &item.CreatedAt); err != nil {
				http.Error(w, "outbox unavailable", http.StatusInternalServerError)
				return
			}
			items = append(items, item)
		}
		if err := rows.Err(); err != nil {
			http.Error(w, "outbox unavailable", http.StatusInternalServerError)
			return
		}
		writeJSON(w, items)
	})
	mux.HandleFunc("POST /v1/outbox/{requestID}/confirm-sent", func(w http.ResponseWriter, r *http.Request) {
		result, err := state.db.ExecContext(r.Context(), `UPDATE outbox SET state='sent' WHERE request_id=? AND state='uncertain'`, r.PathValue("requestID"))
		if err != nil {
			http.Error(w, "outbox unavailable", http.StatusInternalServerError)
			return
		}
		changed, err := result.RowsAffected()
		if err != nil {
			http.Error(w, "outbox unavailable", http.StatusInternalServerError)
			return
		}
		if changed == 0 {
			http.Error(w, "uncertain send was not found", http.StatusNotFound)
			return
		}
		writeJSON(w, map[string]string{"state": "sent"})
	})
}
