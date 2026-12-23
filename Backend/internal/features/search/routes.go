package search

import (
	"context"
	"messenger-native/backend/internal/infrastructure/httpapi"
	"net/http"
	"strconv"
	"strings"
)

type Store interface {
	SearchThreads(context.Context, string) ([]map[string]any, error)
	SearchMessagesInThread(context.Context, string, string, int) ([]map[string]any, error)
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

	mux.HandleFunc("GET /v1/threads/{threadID}/messages/search", func(w http.ResponseWriter, r *http.Request) {
		threadID := strings.TrimSpace(r.PathValue("threadID"))
		if threadID == "" {
			http.Error(w, "threadID is required", http.StatusBadRequest)
			return
		}
		query := strings.TrimSpace(r.URL.Query().Get("q"))
		if len(query) > 256 {
			http.Error(w, "search query is too long", http.StatusBadRequest)
			return
		}
		limit := 50
		if rawLimit := strings.TrimSpace(r.URL.Query().Get("limit")); rawLimit != "" {
			parsed, err := strconv.Atoi(rawLimit)
			if err != nil || parsed < 1 || parsed > 100 {
				http.Error(w, "limit must be between 1 and 100", http.StatusBadRequest)
				return
			}
			limit = parsed
		}
		if query == "" {
			httpapi.WriteJSON(w, []any{})
			return
		}
		results, err := store.SearchMessagesInThread(r.Context(), threadID, query, limit)
		if err != nil {
			http.Error(w, "database search failed", http.StatusInternalServerError)
			return
		}
		httpapi.WriteJSON(w, results)
	})
}
