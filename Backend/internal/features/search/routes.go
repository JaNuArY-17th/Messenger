package search

import (
	"context"
	"messenger-native/backend/internal/infrastructure/httpapi"
	"net/http"
	"strings"
)

type Store interface {
	SearchThreads(context.Context, string) ([]map[string]any, error)
}

func Register(mux *http.ServeMux, store Store) {
	mux.HandleFunc("GET /v1/search/threads", func(w http.ResponseWriter, r *http.Request) {
		query := strings.TrimSpace(r.URL.Query().Get("q"))
		if len(query) > 256 {
			http.Error(w, "search query is too long", http.StatusBadRequest)
			return
		}
		if query == "" {
			httpapi.WriteJSON(w, []any{})
			return
		}
		results, err := store.SearchThreads(r.Context(), query)
		if err != nil {
			http.Error(w, "database search failed", http.StatusInternalServerError)
			return
		}
		httpapi.WriteJSON(w, results)
	})
}
