package messenger

import (
	"messenger-native/backend/internal/infrastructure/httpapi"
	"net/http"
)

func writeJSON(w http.ResponseWriter, value any) { httpapi.WriteJSON(w, value) }

func firstNonEmpty(values ...string) string {
	for _, value := range values {
		if value != "" {
			return value
		}
	}
	return ""
}
