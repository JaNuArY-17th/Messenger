package messenger

import (
	"errors"
	"net/http"

	"maunium.net/go/mautrix"
)

// writeNativeLoginFailure forwards only mautrix's structured, user-facing
// login errors. Unknown errors stay generic so transport details, request
// contents, or credentials can never leak through the local API.
func writeNativeLoginFailure(w http.ResponseWriter, err error, fallbackStatus int, fallbackMessage string) {
	var responseError mautrix.RespError
	if errors.As(err, &responseError) && responseError.ErrCode != "" && responseError.Err != "" {
		writeAPIErrorEnvelope(w, responseError.StatusCode, responseError.ErrCode, responseError.Err)
		return
	}
	http.Error(w, fallbackMessage, fallbackStatus)
}
