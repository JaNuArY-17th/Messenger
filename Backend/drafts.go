package main

import (
	"database/sql"
	"encoding/json"
	"net/http"
	"strings"
	"time"
)

type draftResponse struct {
	Body string `json:"body"`
}

type draftRequest struct {
	Body string `json:"body"`
}

func registerDraftRoutes(mux *http.ServeMux, state *backendState) {
	mux.HandleFunc("GET /v1/threads/{threadID}/draft", func(w http.ResponseWriter, r *http.Request) {
		accountID := accountIDFromContext(r.Context())
		if accountID == "" {
			http.Error(w, "request account ID is required", http.StatusBadRequest)
			return
		}
		var draft draftResponse
		err := state.db.QueryRowContext(r.Context(), `SELECT body FROM drafts WHERE account_id=? AND thread_id=?`, accountID, r.PathValue("threadID")).Scan(&draft.Body)
		if err != nil && err != sql.ErrNoRows {
			http.Error(w, "draft unavailable", http.StatusInternalServerError)
			return
		}
		writeJSON(w, draft)
	})
	mux.HandleFunc("PUT /v1/threads/{threadID}/draft", func(w http.ResponseWriter, r *http.Request) {
		accountID := accountIDFromContext(r.Context())
		if accountID == "" {
			http.Error(w, "request account ID is required", http.StatusBadRequest)
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, 64*1024)
		var input draftRequest
		if err := json.NewDecoder(r.Body).Decode(&input); err != nil {
			http.Error(w, "invalid draft request", http.StatusBadRequest)
			return
		}
		if strings.TrimSpace(r.PathValue("threadID")) == "" {
			http.Error(w, "thread ID is required", http.StatusBadRequest)
			return
		}
		if input.Body == "" {
			if _, err := state.db.ExecContext(r.Context(), `DELETE FROM drafts WHERE account_id=? AND thread_id=?`, accountID, r.PathValue("threadID")); err != nil {
				http.Error(w, "draft unavailable", http.StatusInternalServerError)
				return
			}
		} else if _, err := state.db.ExecContext(r.Context(), `INSERT INTO drafts(account_id, thread_id, body, updated_at) VALUES(?, ?, ?, ?) ON CONFLICT(account_id, thread_id) DO UPDATE SET body=excluded.body, updated_at=excluded.updated_at`, accountID, r.PathValue("threadID"), input.Body, time.Now().UnixMilli()); err != nil {
			http.Error(w, "draft unavailable", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]string{"state": "saved"})
	})
	mux.HandleFunc("DELETE /v1/threads/{threadID}/draft", func(w http.ResponseWriter, r *http.Request) {
		accountID := accountIDFromContext(r.Context())
		if accountID == "" {
			http.Error(w, "request account ID is required", http.StatusBadRequest)
			return
		}
		if _, err := state.db.ExecContext(r.Context(), `DELETE FROM drafts WHERE account_id=? AND thread_id=?`, accountID, r.PathValue("threadID")); err != nil {
			http.Error(w, "draft unavailable", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]string{"state": "deleted"})
	})
}
