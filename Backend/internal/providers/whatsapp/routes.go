package whatsapp

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strconv"

	"go.mau.fi/whatsmeow"
)

func isPublicRoute(r *http.Request) bool {
	switch r.URL.Path {
	case "/v1/health",
		"/v1/whatsapp/status",
		"/v1/whatsapp/auth/qr/start",
		"/v1/whatsapp/auth/qr/poll",
		"/v1/whatsapp/auth/pair-phone",
		"/v1/whatsapp/auth/cancel":
		return true
	default:
		return false
	}
}

func (s *runtimeState) routes(mux *http.ServeMux) {
	// Public routes
	mux.HandleFunc("GET /v1/health", s.handleHealth)
	mux.HandleFunc("GET /v1/whatsapp/status", s.handleStatus)
	mux.HandleFunc("POST /v1/whatsapp/auth/qr/start", s.handleAuthQRStart)
	mux.HandleFunc("POST /v1/whatsapp/auth/qr/poll", s.handleAuthQRPoll)
	mux.HandleFunc("POST /v1/whatsapp/auth/pair-phone", s.handleAuthPairPhone)
	mux.HandleFunc("POST /v1/whatsapp/auth/cancel", s.handleAuthCancel)

	// Authenticated routes (X-Account-ID required)
	mux.HandleFunc("POST /v1/logout", s.handleLogout)
	mux.HandleFunc("GET /v1/whatsapp/revision", s.handleRevision)
	mux.HandleFunc("GET /v1/whatsapp/inbox", s.handleInbox)
	mux.HandleFunc("GET /v1/whatsapp/search", s.handleSearch)
	mux.HandleFunc("GET /v1/whatsapp/sync-status", s.handleSyncStatus)
	mux.HandleFunc("POST /v1/whatsapp/history/request", s.handleHistoryRequest)

	// Messages
	mux.HandleFunc("GET /v1/whatsapp/threads/{id}/messages", s.handleGetMessages)
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/send", s.handleSendMessage)
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/messages/{msgId}/edit", s.handleEditMessage)
	mux.HandleFunc("DELETE /v1/whatsapp/threads/{id}/messages/{msgId}", s.handleDeleteMessage)
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/messages/{msgId}/react", s.handleReactMessage)
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/messages/{msgId}/star", s.handleStarMessage)
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/messages/{msgId}/keep", s.handleKeepMessage)
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/messages/{msgId}/view-once/reveal", s.handleViewOnceReveal)
	mux.HandleFunc("GET /v1/whatsapp/threads/{id}/messages/{msgId}/receipts", s.handleGetReceipts)
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/forward", s.handleForwardMessages)
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/read", s.handleMarkRead)
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/typing", s.handleTyping)
	mux.HandleFunc("GET /v1/whatsapp/threads/{id}/media/{msgId}", s.handleDownloadMedia)

	// Thread settings & metadata
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/mute", s.handleMuteThread)
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/pin", s.handlePinThread)
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/archive", s.handleArchiveThread)
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/unread", s.handleUnreadThread)
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/delete", s.handleDeleteThread)
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/label", s.handleLabelThread)
	mux.HandleFunc("GET /v1/whatsapp/threads/{id}/members", s.handleGetMembers)
	mux.HandleFunc("GET /v1/whatsapp/threads/{id}/profile", s.handleGetProfile)
	mux.HandleFunc("POST /v1/whatsapp/avatars/refresh", s.handleRefreshAvatars)

	// Disappearing messages & starred
	mux.HandleFunc("PUT /v1/whatsapp/threads/{id}/disappearing", s.handleSetThreadDisappearing)
	mux.HandleFunc("GET /v1/whatsapp/settings/disappearing", s.handleGetDefaultDisappearing)
	mux.HandleFunc("PUT /v1/whatsapp/settings/disappearing", s.handleSetDefaultDisappearing)
	mux.HandleFunc("GET /v1/whatsapp/starred", s.handleGetStarred)

	// Polls
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/polls", s.handleCreatePoll)
	mux.HandleFunc("POST /v1/whatsapp/threads/{id}/messages/{msgId}/poll-vote", s.handleVotePoll)

	// Groups & safety controls
	mux.HandleFunc("POST /v1/whatsapp/groups", s.handleCreateGroup)
	mux.HandleFunc("PUT /v1/whatsapp/groups/{id}/topic", s.handleUpdateGroupTopic)
	mux.HandleFunc("PUT /v1/whatsapp/groups/{id}/settings", s.handleUpdateGroupSettings)
	mux.HandleFunc("GET /v1/whatsapp/groups/{id}/invite-link", s.handleGetGroupInviteLink)
	mux.HandleFunc("POST /v1/whatsapp/groups/{id}/invite-link/revoke", s.handleRevokeGroupInviteLink)
	mux.HandleFunc("POST /v1/whatsapp/groups/join", s.handleJoinGroup)
	mux.HandleFunc("GET /v1/whatsapp/groups/{id}/requests", s.handleGetGroupJoinRequests)
	mux.HandleFunc("POST /v1/whatsapp/groups/{id}/requests/decision", s.handleGroupJoinRequestsDecision)
	mux.HandleFunc("POST /v1/whatsapp/groups/{id}/participants", s.handleGroupParticipants)
	mux.HandleFunc("POST /v1/whatsapp/groups/{id}/leave", s.handleLeaveGroup)

	// Communities
	mux.HandleFunc("GET /v1/whatsapp/communities", s.handleGetCommunities)
	mux.HandleFunc("GET /v1/whatsapp/communities/{id}/subgroups", s.handleGetCommunitySubgroups)

	// Newsletters / Channels
	mux.HandleFunc("GET /v1/whatsapp/newsletters", s.handleGetNewsletters)
	mux.HandleFunc("POST /v1/whatsapp/newsletters/{id}/follow", s.handleFollowNewsletter)
	mux.HandleFunc("POST /v1/whatsapp/newsletters/{id}/unfollow", s.handleUnfollowNewsletter)
	mux.HandleFunc("POST /v1/whatsapp/newsletters/{id}/mute", s.handleMuteNewsletter)
	mux.HandleFunc("GET /v1/whatsapp/newsletters/{id}/messages", s.handleGetNewsletterMessages)
	mux.HandleFunc("POST /v1/whatsapp/newsletters/{id}/messages/{msgId}/react", s.handleReactNewsletterMessage)

	// Status / Stories & Broadcasts
	mux.HandleFunc("GET /v1/whatsapp/status-updates", s.handleGetStatusUpdates)
	mux.HandleFunc("POST /v1/whatsapp/status-updates", s.handlePostStatusUpdate)
	mux.HandleFunc("GET /v1/whatsapp/broadcasts", s.handleGetBroadcasts)

	// Privacy, Blocklist, Presence, Number lookup
	mux.HandleFunc("GET /v1/whatsapp/privacy", s.handleGetPrivacy)
	mux.HandleFunc("PUT /v1/whatsapp/privacy", s.handleSetPrivacy)
	mux.HandleFunc("GET /v1/whatsapp/blocklist", s.handleGetBlocklist)
	mux.HandleFunc("POST /v1/whatsapp/blocklist", s.handleUpdateBlocklist)
	mux.HandleFunc("POST /v1/whatsapp/presence", s.handleSetPresence)
	mux.HandleFunc("POST /v1/whatsapp/presence/subscribe", s.handleSubscribePresence)
	mux.HandleFunc("POST /v1/whatsapp/check-numbers", s.handleCheckNumbers)

	// Identity, LID, Linked devices, Labels
	mux.HandleFunc("GET /v1/whatsapp/identity/resolve", s.handleIdentityResolve)
	mux.HandleFunc("GET /v1/whatsapp/identity/devices", s.handleIdentityDevices)
	mux.HandleFunc("GET /v1/whatsapp/labels", s.handleGetLabels)
}

func decodeJSON(w http.ResponseWriter, r *http.Request, dst any) bool {
	if r.Body == nil {
		http.Error(w, "request body is required", http.StatusBadRequest)
		return false
	}
	defer r.Body.Close()
	if err := json.NewDecoder(io.LimitReader(r.Body, 25<<20)).Decode(dst); err != nil {
		http.Error(w, "invalid JSON payload", http.StatusBadRequest)
		return false
	}
	return true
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
	c := s.activeClient()
	if c == nil {
		http.Error(w, "whatsapp client unavailable", http.StatusServiceUnavailable)
		return nil
	}
	return c
}

func writeClientError(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, ErrNotAuthenticated):
		http.Error(w, err.Error(), http.StatusUnauthorized)
	case errors.Is(err, ErrInvalidInput):
		http.Error(w, err.Error(), http.StatusBadRequest)
	case errors.Is(err, ErrNotFound),
		errors.Is(err, whatsmeow.ErrNothingDownloadableFound),
		errors.Is(err, whatsmeow.ErrNoURLPresent):
		http.Error(w, err.Error(), http.StatusNotFound)
	case errors.Is(err, ErrUnsupported):
		http.Error(w, err.Error(), http.StatusNotImplemented)
	case errors.Is(err, ErrDisconnected):
		http.Error(w, err.Error(), http.StatusServiceUnavailable)
	case errors.Is(err, ErrViewOnceUnavailable):
		http.Error(w, err.Error(), http.StatusGone)
	default:
		http.Error(w, "WhatsApp request failed", http.StatusBadGateway)
	}
}
