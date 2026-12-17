package typing

import (
	"context"
	"messenger-native/backend/internal/infrastructure/httpapi"
	"net/http"
)

type Store interface {
	IsTyping(context.Context, string) (bool, error)
}

func Register(mux *http.ServeMux, store Store) {
	mux.HandleFunc("GET /v1/threads/{threadID}/typing", func(w http.ResponseWriter, r *http.Request) {
		active, err := store.IsTyping(r.Context(), r.PathValue("threadID"))
		if err != nil {
			http.Error(w, "typing indicator unavailable", http.StatusInternalServerError)
			return
		}
		httpapi.WriteJSON(w, map[string]bool{"isTyping": active})
	})
}
