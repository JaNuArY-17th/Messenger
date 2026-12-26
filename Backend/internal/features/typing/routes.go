package typing

import (
	"context"
	"messenger-native/backend/internal/infrastructure/httpapi"
	"net/http"
)

type Sender struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	AvatarURL string `json:"avatarURL,omitempty"`
}

type Store interface {
	IsTyping(context.Context, string) (bool, error)
}

type SenderStore interface {
	TypingSenders(context.Context, string) ([]Sender, error)
}

func Register(mux *http.ServeMux, store Store) {
	mux.HandleFunc("GET /v1/threads/{threadID}/typing", func(w http.ResponseWriter, r *http.Request) {
		threadID := r.PathValue("threadID")
		if senderStore, ok := store.(SenderStore); ok {
			senders, err := senderStore.TypingSenders(r.Context(), threadID)
			if err != nil {
				http.Error(w, "typing indicator unavailable", http.StatusInternalServerError)
				return
			}
			if senders == nil {
				senders = []Sender{}
			}
			httpapi.WriteJSON(w, struct {
				IsTyping bool     `json:"isTyping"`
				Senders  []Sender `json:"senders"`
			}{
				IsTyping: len(senders) > 0,
				Senders:  senders,
			})
			return
		}
		active, err := store.IsTyping(r.Context(), threadID)
		if err != nil {
			http.Error(w, "typing indicator unavailable", http.StatusInternalServerError)
			return
		}
		httpapi.WriteJSON(w, map[string]bool{"isTyping": active})
	})
}
