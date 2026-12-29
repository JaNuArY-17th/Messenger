package telegram

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strconv"
	"strings"

	"go.mau.fi/mautrix-telegram/pkg/gotd/tgerr"
)

func isPublicRoute(r *http.Request) bool {
	switch r.URL.Path {
	case "/v1/health",
		"/v1/telegram/status",
		"/v1/telegram/auth/config",
		"/v1/telegram/auth/phone",
		"/v1/telegram/auth/code",
		"/v1/telegram/auth/password",
		"/v1/telegram/auth/qr/start",
		"/v1/telegram/auth/qr/poll",
		"/v1/telegram/auth/cancel":
		return true
	default:
		return false
	}
}

func (s *runtimeState) routes(mux *http.ServeMux) {
	// Public routes
	mux.HandleFunc("GET /v1/health", s.handleHealth)
	mux.HandleFunc("GET /v1/telegram/status", s.handleStatus)
	mux.HandleFunc("POST /v1/telegram/auth/config", s.handleAuthConfig)
	mux.HandleFunc("POST /v1/telegram/auth/phone", s.handleAuthPhone)
	mux.HandleFunc("POST /v1/telegram/auth/code", s.handleAuthCode)
	mux.HandleFunc("POST /v1/telegram/auth/password", s.handleAuthPassword)
	mux.HandleFunc("POST /v1/telegram/auth/qr/start", s.handleAuthQRStart)
	mux.HandleFunc("POST /v1/telegram/auth/qr/poll", s.handleAuthQRPoll)
	mux.HandleFunc("POST /v1/telegram/auth/cancel", s.handleAuthCancel)

	// Authenticated routes
	mux.HandleFunc("POST /v1/logout", s.handleLogout)
	mux.HandleFunc("GET /v1/telegram/revision", s.handleRevision)
	mux.HandleFunc("GET /v1/telegram/inbox", s.handleInbox)
	mux.HandleFunc("GET /v1/telegram/search", s.handleSearch)
	mux.HandleFunc("GET /v1/telegram/resolve", s.handleResolve)
	mux.HandleFunc("GET /v1/telegram/threads/{id}/messages", s.handleGetMessages)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/send", s.handleSendMessage)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/send-media", s.handleSendMedia)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/messages/{msgId}/edit", s.handleEditMessage)
	mux.HandleFunc("DELETE /v1/telegram/threads/{id}/messages/{msgId}", s.handleDeleteMessage)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/messages/{msgId}/react", s.handleReactMessage)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/messages/{msgId}/pin", s.handlePinMessage)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/forward", s.handleForwardMessages)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/read", s.handleMarkRead)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/typing", s.handleTyping)
	mux.HandleFunc("GET /v1/telegram/threads/{id}/media/{msgId}", s.handleDownloadMedia)
	mux.HandleFunc("GET /v1/telegram/avatars/{peerId}", s.handleDownloadAvatar)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/mute", s.handleMuteThread)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/pin", s.handlePinThread)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/archive", s.handleArchiveThread)
	mux.HandleFunc("GET /v1/telegram/threads/{id}/members", s.handleGetMembers)
	mux.HandleFunc("GET /v1/telegram/stickers", s.handleGetStickers)

	// Telegram-exclusive routes
	mux.HandleFunc("GET /v1/telegram/saved", s.handleSavedMessages)
	mux.HandleFunc("GET /v1/telegram/folders", s.handleFolders)
	mux.HandleFunc("GET /v1/telegram/threads/{id}/topics", s.handleGetTopics)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/topics", s.handleCreateTopic)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/topics/{topicId}/close", s.handleCloseTopic)
	mux.HandleFunc("GET /v1/telegram/threads/{id}/scheduled", s.handleGetScheduled)
	mux.HandleFunc("DELETE /v1/telegram/threads/{id}/scheduled/{msgId}", s.handleDeleteScheduled)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/scheduled/{msgId}/send-now", s.handleSendScheduledNow)
	mux.HandleFunc("PUT /v1/telegram/threads/{id}/ttl", s.handleSetTTL)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/polls", s.handleCreatePoll)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/messages/{msgId}/poll-vote", s.handlePollVote)
	mux.HandleFunc("GET /v1/telegram/threads/{id}/messages/{msgId}/comments", s.handleGetComments)
	mux.HandleFunc("GET /v1/telegram/threads/{id}/bot-commands", s.handleGetBotCommands)
	mux.HandleFunc("POST /v1/telegram/threads/{id}/messages/{msgId}/callback", s.handleInvokeCallback)
}

func decodeJSON(w http.ResponseWriter, r *http.Request, dst any) bool {
	if r.Body == nil {
		http.Error(w, "request body is required", http.StatusBadRequest)
		return false
	}
	defer r.Body.Close()
	if err := json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(dst); err != nil {
		http.Error(w, "invalid JSON payload", http.StatusBadRequest)
		return false
	}
	return true
}

func parseInt64Path(w http.ResponseWriter, r *http.Request, name string) (int64, bool) {
	raw := r.PathValue(name)
	val, err := strconv.ParseInt(raw, 10, 64)
	if err != nil {
		http.Error(w, "invalid "+name, http.StatusBadRequest)
		return 0, false
	}
	return val, true
}

func parseIntQuery(r *http.Request, key string, def int) int {
	raw := r.URL.Query().Get(key)
	if raw == "" {
		return def
	}
	val, err := strconv.Atoi(raw)
	if err != nil {
		return def
	}
	return val
}

func parseInt64Query(r *http.Request, key string) int64 {
	raw := r.URL.Query().Get(key)
	if raw == "" {
		return 0
	}
	val, err := strconv.ParseInt(raw, 10, 64)
	if err != nil {
		return 0
	}
	return val
}

func (s *runtimeState) requireClient(w http.ResponseWriter) Client {
	client := s.activeClient()
	if client == nil {
		http.Error(w, "telegram client unavailable", http.StatusServiceUnavailable)
		return nil
	}
	return client
}

func sanitizeClientError(err error) string {
	if err == nil {
		return ""
	}
	if rpcErr, ok := tgerr.As(err); ok {
		if rpcErr.Type != "" {
			return rpcErr.Type
		}
		return "telegram_rpc_error"
	}
	switch {
	case errors.Is(err, ErrNotAuthenticated):
		return err.Error()
	case errors.Is(err, ErrNoAPICredentials):
		return err.Error()
	case errors.Is(err, ErrNotFound):
		return err.Error()
	case errors.Is(err, ErrPasswordRequired):
		return err.Error()
	default:
		return "telegram request failed"
	}
}

func writeClientError(w http.ResponseWriter, err error) {
	if rpcErr, ok := tgerr.As(err); ok {
		if rpcErr.Code == 420 ||
			strings.HasPrefix(rpcErr.Type, "FLOOD_WAIT") ||
			strings.HasPrefix(rpcErr.Type, "FLOOD_PREMIUM_WAIT") ||
			strings.HasPrefix(rpcErr.Type, "SLOWMODE_WAIT") {
			if wait := rpcErr.Argument; wait > 0 {
				w.Header().Set("Retry-After", strconv.Itoa(wait))
			}
			http.Error(w, sanitizeClientError(err), http.StatusTooManyRequests)
			return
		}
		switch rpcErr.Type {
		case "PHONE_CODE_INVALID", "PHONE_CODE_EXPIRED", "PHONE_NUMBER_INVALID", "PHONE_NUMBER_BANNED", "API_ID_INVALID", "PASSWORD_HASH_INVALID":
			http.Error(w, sanitizeClientError(err), http.StatusBadRequest)
			return
		case "SESSION_REVOKED", "AUTH_KEY_UNREGISTERED", "USER_DEACTIVATED", "USER_DEACTIVATED_BAN":
			http.Error(w, sanitizeClientError(err), http.StatusUnauthorized)
			return
		case "CHANNEL_PRIVATE", "CHAT_ADMIN_REQUIRED", "CHAT_WRITE_FORBIDDEN", "MESSAGE_DELETE_FORBIDDEN", "MESSAGE_EDIT_TIME_EXPIRED":
			http.Error(w, sanitizeClientError(err), http.StatusForbidden)
			return
		}
	}
	switch {
	case errors.Is(err, ErrNotAuthenticated):
		http.Error(w, err.Error(), http.StatusUnauthorized)
	case errors.Is(err, ErrNoAPICredentials):
		http.Error(w, err.Error(), http.StatusBadRequest)
	case errors.Is(err, ErrNotFound):
		http.Error(w, err.Error(), http.StatusNotFound)
	default:
		http.Error(w, sanitizeClientError(err), http.StatusBadGateway)
	}
}
