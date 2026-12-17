package drafts

import (
	"context"
	"encoding/json"
	"messenger-native/backend/internal/infrastructure/httpapi"
	"net/http"
	"strings"
)

// Store owns persistence for an account's conversation drafts.
type Store interface {
	Load(ctx context.Context, account, thread string) (string, error)
	Save(ctx context.Context, account, thread, body string) error
	Delete(ctx context.Context, account, thread string) error
}

func Register(mux *http.ServeMux, store Store, accountFromContext func(context.Context) string) {
	withAccount := func(action func(http.ResponseWriter, *http.Request, string, string)) http.HandlerFunc {
		return func(w http.ResponseWriter, r *http.Request) {
			account := accountFromContext(r.Context())
			if account == "" {
				http.Error(w, "request account ID is required", http.StatusBadRequest)
				return
			}
			action(w, r, account, r.PathValue("threadID"))
		}
	}
	mux.HandleFunc("GET /v1/threads/{threadID}/draft", withAccount(func(w http.ResponseWriter, r *http.Request, account, thread string) {
		body, err := store.Load(r.Context(), account, thread)
		if err != nil {
			http.Error(w, "draft unavailable", http.StatusInternalServerError)
			return
		}
		httpapi.WriteJSON(w, struct {
			Body string `json:"body"`
		}{body})
	}))
	mux.HandleFunc("PUT /v1/threads/{threadID}/draft", withAccount(func(w http.ResponseWriter, r *http.Request, account, thread string) {
		r.Body = http.MaxBytesReader(w, r.Body, 64*1024)
		var input struct {
			Body string `json:"body"`
		}
		if err := json.NewDecoder(r.Body).Decode(&input); err != nil {
			http.Error(w, "invalid draft request", http.StatusBadRequest)
			return
		}
		if strings.TrimSpace(thread) == "" {
			http.Error(w, "thread ID is required", http.StatusBadRequest)
			return
		}
		var err error
		if input.Body == "" {
			err = store.Delete(r.Context(), account, thread)
		} else {
			err = store.Save(r.Context(), account, thread, input.Body)
		}
		if err != nil {
			http.Error(w, "draft unavailable", http.StatusInternalServerError)
			return
		}
		httpapi.WriteJSON(w, map[string]string{"state": "saved"})
	}))
	mux.HandleFunc("DELETE /v1/threads/{threadID}/draft", withAccount(func(w http.ResponseWriter, r *http.Request, account, thread string) {
		if err := store.Delete(r.Context(), account, thread); err != nil {
			http.Error(w, "draft unavailable", http.StatusInternalServerError)
			return
		}
		httpapi.WriteJSON(w, map[string]string{"state": "deleted"})
	}))
}
