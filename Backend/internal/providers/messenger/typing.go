package messenger

import (
	"database/sql"
	"messenger-native/backend/internal/features/typing"
	typingstore "messenger-native/backend/internal/providers/messenger/storage/typing"
	"net/http"
)

func registerTypingRoute(mux *http.ServeMux, db *sql.DB) {
	typing.Register(mux, typingstore.Store{DB: db})
}
