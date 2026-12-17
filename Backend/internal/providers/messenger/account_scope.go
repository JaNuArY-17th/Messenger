package messenger

import (
	"context"
	"messenger-native/backend/internal/infrastructure/httpapi"
	"net/http"
	"strconv"
	"strings"
)

const accountIDHeader = httpapi.AccountIDHeader

type accountIDContextKey = httpapi.AccountIDKey

func accountIDFromContext(ctx context.Context) string { return httpapi.AccountID(ctx) }
func accountScopeHandler(next http.Handler, state *messengerRuntime) http.Handler {
	return httpapi.AccountScope(next, func() string {
		state.mu.RLock()
		defer state.mu.RUnlock()
		if state.userID <= 0 {
			return ""
		}
		return strconv.FormatInt(state.userID, 10)
	}, func(r *http.Request) bool {
		path := r.URL.Path
		return !strings.HasPrefix(path, "/v1/") || path == "/v1/health" || path == "/v1/logout" || path == "/v1/login/native/steps" || path == "/v1/login/native/cancel" || path == "/v1/login/native/back" || path == "/v1/login/cookies"
	})
}
