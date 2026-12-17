package messenger

import (
	"database/sql"
	"messenger-native/backend/internal/features/search"
	searchstore "messenger-native/backend/internal/providers/messenger/storage/search"
	"net/http"
)

func registerThreadSearchRoute(mux *http.ServeMux, db *sql.DB) {
	search.Register(mux, searchstore.Store{DB: db})
}
