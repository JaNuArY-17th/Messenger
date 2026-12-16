package main

import (
	"context"
	"net/http"
	"strconv"
	"strings"
)

const accountIDHeader = "X-Account-ID"

type accountIDContextKey struct{}

func accountIDFromContext(ctx context.Context) string {
	accountID, _ := ctx.Value(accountIDContextKey{}).(string)
	return accountID
}

func accountScopeHandler(next http.Handler, state *backendState) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.HasPrefix(r.URL.Path, "/v1/") || r.URL.Path == "/v1/health" || r.URL.Path == "/v1/logout" || r.URL.Path == "/v1/login/native/steps" || r.URL.Path == "/v1/login/native/cancel" || r.URL.Path == "/v1/login/native/back" || r.URL.Path == "/v1/login/cookies" {
			next.ServeHTTP(w, r)
			return
		}

		state.mu.RLock()
		activeUserID := state.userID
		state.mu.RUnlock()
		if activeUserID <= 0 {
			http.Error(w, "Messenger is not signed in", http.StatusUnauthorized)
			return
		}
		requestAccountID := r.Header.Get(accountIDHeader)
		if requestAccountID == "" {
			http.Error(w, "request account ID is required", http.StatusBadRequest)
			return
		}
		if requestAccountID != strconv.FormatInt(activeUserID, 10) {
			http.Error(w, "request account does not match the active Messenger session", http.StatusConflict)
			return
		}
		ctx := context.WithValue(r.Context(), accountIDContextKey{}, requestAccountID)
		next.ServeHTTP(w, r.WithContext(ctx))
	})
}
