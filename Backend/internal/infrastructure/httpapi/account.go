package httpapi

import (
	"context"
	"net/http"
)

const AccountIDHeader = "X-Account-ID"

type AccountIDKey struct{}

func AccountID(ctx context.Context) string {
	id, _ := ctx.Value(AccountIDKey{}).(string)
	return id
}

// AccountScope binds requests to the active account before handlers run.
func AccountScope(next http.Handler, active func() string, public func(*http.Request) bool) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if public(r) {
			next.ServeHTTP(w, r)
			return
		}
		current := active()
		if current == "" {
			http.Error(w, "Messaging account is not signed in", http.StatusUnauthorized)
			return
		}
		requested := r.Header.Get(AccountIDHeader)
		if requested == "" {
			http.Error(w, "request account ID is required", http.StatusBadRequest)
			return
		}
		if requested != current {
			http.Error(w, "request account does not match the active messaging session", http.StatusConflict)
			return
		}
		next.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), AccountIDKey{}, requested)))
	})
}
