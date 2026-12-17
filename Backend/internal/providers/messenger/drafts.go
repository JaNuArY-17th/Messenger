package messenger

import (
	"messenger-native/backend/internal/features/drafts"
	draftstore "messenger-native/backend/internal/providers/messenger/storage/drafts"
	"net/http"
)

func registerDraftRoutes(mux *http.ServeMux, state *messengerRuntime) {
	drafts.Register(mux, draftstore.Store{DB: state.db}, accountIDFromContext)
}
