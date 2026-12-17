package messenger

import (
	"messenger-native/backend/internal/infrastructure/httpapi"
	"net/http"
	"regexp"
)

const requestIDHeader = "X-Request-ID"

var validRequestID = regexp.MustCompile(`^[A-Za-z0-9._:-]{1,128}$`)

type apiError struct {
	Error struct {
		Code      string `json:"code"`
		Message   string `json:"message"`
		RequestID string `json:"requestID"`
	} `json:"error"`
}

func errorEnvelopeHandler(next http.Handler) http.Handler { return httpapi.ErrorEnvelopeHandler(next) }
func writeAPIErrorEnvelope(w http.ResponseWriter, status int, code, message string) {
	httpapi.WriteAPIErrorEnvelope(w, status, code, message)
}
