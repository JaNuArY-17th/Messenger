package instagram

import (
	"context"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode/utf16"

	"messenger-native/backend/internal/infrastructure/httpapi"

	"go.mau.fi/mautrix-meta/pkg/instameow"
	"go.mau.fi/mautrix-meta/pkg/instameow/slidetypes"
	"go.mau.fi/mautrix-meta/pkg/messagix/cookies"
	"go.mau.fi/mautrix-meta/pkg/messagix/httpclient"
	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/types"
	"go.mau.fi/util/exhttp"
	"go.mau.fi/util/jsontime"
)

func decode(w http.ResponseWriter, r *http.Request, value any) bool {
	r.Body = http.MaxBytesReader(w, r.Body, 64*1024)
	if err := json.NewDecoder(r.Body).Decode(value); err != nil {
		http.Error(w, "Invalid request", 400)
		return false
	}
	return true
}
func fail(w http.ResponseWriter) {
	http.Error(w, "Instagram could not complete the request. Check your session and connection.", 502)
}
func (s *runtimeState) routes(m *http.ServeMux) {
	m.HandleFunc("GET /v1/health", func(w http.ResponseWriter, r *http.Request) {
		httpapi.WriteJSON(w, map[string]any{"status": "ready", "connectionStatus": "ready", "protocolVersion": 1})
	})
	m.HandleFunc("POST /v1/login/cookies", s.login)
	m.HandleFunc("POST /v1/logout", func(w http.ResponseWriter, r *http.Request) {
		s.loginMu.Lock()
		defer s.loginMu.Unlock()
		s.disconnect()
		httpapi.WriteJSON(w, map[string]string{"state": "logged_out"})
	})
	m.HandleFunc("GET /v1/instagram/inbox", s.inbox)
	m.HandleFunc("GET /v1/instagram/unread", s.unreadCount)
	m.HandleFunc("GET /v1/instagram/search", s.search)
	m.HandleFunc("POST /v1/instagram/groups", s.createGroup)
	m.HandleFunc("POST /v1/instagram/resolve/{id}", s.resolve)
	m.HandleFunc("GET /v1/instagram/threads/{id}/messages", s.messages)
	m.HandleFunc("POST /v1/instagram/threads/{id}/send", s.send)
	m.HandleFunc("GET /v1/instagram/session", func(w http.ResponseWriter, r *http.Request) {
		client, _, _, _, _ := s.snapshot()
		if client == nil {
			http.Error(w, "Not signed in", 401)
			return
		}
		httpapi.WriteJSON(w, map[string]any{"cookies": client.GetCookies().GetAll()})
	})
	m.HandleFunc("GET /v1/instagram/revision", func(w http.ResponseWriter, r *http.Request) {
		httpapi.WriteJSON(w, map[string]int64{"revision": s.revision.Load()})
	})
	m.HandleFunc("GET /v1/instagram/status", func(w http.ResponseWriter, r *http.Request) {
		s.mu.RLock()
		status := s.status
		s.mu.RUnlock()
		httpapi.WriteJSON(w, map[string]string{"status": status})
	})
	m.HandleFunc("GET /v1/instagram/outbox", s.outbox)
	m.HandleFunc("POST /v1/instagram/outbox/{id}/resolve", s.resolveSend)
	m.HandleFunc("POST /v1/instagram/threads/{id}/read", s.read)
	m.HandleFunc("POST /v1/instagram/threads/{id}/action", s.action)
	m.HandleFunc("POST /v1/instagram/threads/{id}/media", s.sendMedia)
	m.HandleFunc("POST /v1/instagram/threads/{id}/forward-media", s.forwardMedia)
	m.HandleFunc("POST /v1/instagram/threads/{id}/mute", s.mute)
	m.HandleFunc("POST /v1/instagram/threads/{id}/pin", s.pin)
	m.HandleFunc("GET /v1/instagram/threads/{id}/members", s.members)
	m.HandleFunc("POST /v1/instagram/threads/{id}/members", s.manageGroup)
	m.HandleFunc("GET /v1/instagram/threads/{id}/typing", s.getTyping)
	m.HandleFunc("POST /v1/instagram/threads/{id}/typing", s.setTyping)
	m.HandleFunc("POST /v1/instagram/threads/{id}/accept", s.accept)
	m.HandleFunc("GET /v1/instagram/stickers", s.stickerTray)
	m.HandleFunc("POST /v1/instagram/threads/{id}/sticker", s.sendSticker)
	m.HandleFunc("POST /v1/instagram/threads/{id}/delete", s.deleteThread)
	m.HandleFunc("POST /v1/instagram/threads/{id}/block", s.block)
	m.HandleFunc("GET /v1/instagram/threads/{id}/profile", s.profile)
}

func (s *runtimeState) login(w http.ResponseWriter, r *http.Request) {
	var input struct {
		Cookies map[string]string `json:"cookies"`
	}
	if !decode(w, r, &input) {
		return
	}
	c := &cookies.Cookies{Platform: types.Instagram}
	values := make(map[cookies.MetaCookieName]string)
	for k, v := range input.Cookies {
		if strings.TrimSpace(v) != "" {
			values[cookies.MetaCookieName(k)] = v
		}
	}
	c.UpdateValues(values)
	if len(c.GetMissingCookieNames()) != 0 || c.GetUserID() <= 0 {
		http.Error(w, "Instagram session cookies are incomplete", 400)
		return
	}
	s.loginMu.Lock()
	defer s.loginMu.Unlock()
	client := instameow.NewClient(instameow.ClientParams{Cookies: c, Log: quietLog(), Settings: exhttp.SensibleClientSettings})
	ctx, cancel := context.WithTimeout(r.Context(), 60*time.Second)
	defer cancel()
	viewer, _, err := client.LoadIndex(ctx)
	if err != nil {
		writeInstagramLoginError(w, r.Header.Get("X-Request-ID"), err, c.GetNames())
		return
	}
	if viewer == nil || client.GetOwnFBID() <= 0 {
		httpapi.LogSessionVerificationFailure(r.Header.Get("X-Request-ID"), "upstream_unavailable", instameow.ErrMailboxMissing, c.GetNames())
		http.Error(w, "Session verification unavailable", http.StatusServiceUnavailable)
		return
	}
	if viewer.ID != c.Get(cookies.IGCookieDSUserID) {
		httpapi.LogSessionVerificationFailure(r.Header.Get("X-Request-ID"), "account_mismatch", httpclient.ErrTokenInvalidated, c.GetNames())
		http.Error(w, "Instagram session does not match the provided account", http.StatusUnauthorized)
		return
	}
	account := strconv.FormatInt(client.GetOwnFBID(), 10)
	s.disconnect()
	sessionContext, sessionCancel := context.WithCancel(s.ctx)
	s.mu.Lock()
	s.client = client
	s.sessionCancel = sessionCancel
	s.accountID = account
	s.name = viewer.GetName()
	s.username = viewer.GetUsername()
	s.avatar = viewer.GetAvatarURL()
	s.status = "connecting"
	s.mu.Unlock()
	client.SetEventHandler(func(ctx context.Context, event slidetypes.ClientEvent) error {
		if typing, ok := event.(*slidetypes.TypingNotification); ok {
			s.mu.Lock()
			if s.client == client && typing.SenderID != c.GetUserID() {
				if s.typingUntil == nil {
					s.typingUntil = make(map[string]map[int64]time.Time)
				}
				if s.typingUntil[typing.ThreadID] == nil {
					s.typingUntil[typing.ThreadID] = make(map[int64]time.Time)
				}
				if typing.ActivityStatus == 0 {
					delete(s.typingUntil[typing.ThreadID], typing.SenderID)
				} else {
					s.typingUntil[typing.ThreadID][typing.SenderID] = time.Now().Add(6 * time.Second)
				}
			}
			s.mu.Unlock()
			return nil
		}
		s.mu.Lock()
		if s.client == client && s.status != "expired" && s.status != "verification_required" {
			s.unreadEventLocked(event, client.GetOwnFBID(), c.GetUserID())
			switch typed := event.(type) {
			case *slidetypes.Connected:
				s.status = "online"
			case *slidetypes.Disconnected:
				s.status = "reconnecting"
			case *slidetypes.AuthError:
				_, category, _ := classifyInstagramLoginError(typed.Error)
				if errors.Is(typed.Error, httpclient.ErrChallengeRequired) ||
					errors.Is(typed.Error, httpclient.ErrCheckpointRequired) ||
					errors.Is(typed.Error, httpclient.ErrConsentRequired) ||
					errors.Is(typed.Error, httpclient.ErrAccountSuspended) {
					s.status = "verification_required"
				} else {
					s.status = "expired"
				}
				log.Printf("instagram auth event account_id=%s status=%s category=%s error_type=%T", account, s.status, category, typed.Error)
			case *slidetypes.ResnapshotRequired:
				s.status = "reconnecting"
			}
		}
		s.mu.Unlock()
		if _, resnapshot := event.(*slidetypes.ResnapshotRequired); resnapshot {
			go func() {
				select {
				case <-sessionContext.Done():
					return
				case <-time.After(time.Second):
				}
				for sessionContext.Err() == nil {
					s.mu.RLock()
					stopped := s.client != client || s.status == "expired" || s.status == "verification_required"
					s.mu.RUnlock()
					if stopped {
						return
					}
					if _, _, err := client.LoadIndex(sessionContext); err == nil {
						if sessionContext.Err() == nil {
							client.Connect(sessionContext)
						}
						return
					} else {
						_, category, _ := classifyInstagramLoginError(err)
						log.Printf("instagram resnapshot retry failed account_id=%s category=%s error_type=%T", account, category, err)
					}
					select {
					case <-sessionContext.Done():
						return
					case <-time.After(30 * time.Second):
					}
				}
			}()
		}
		s.mu.RLock()
		current := s.client == client
		s.mu.RUnlock()
		if current {
			s.revision.Add(1)
		}
		return nil
	})
	go client.Connect(sessionContext)
	httpapi.WriteJSON(w, map[string]any{"status": "connected", "userID": client.GetOwnFBID(), "name": viewer.GetName(), "username": viewer.GetUsername(), "avatarURL": viewer.GetAvatarURL()})
}

func classifyInstagramLoginError(err error) (status int, category, message string) {
	switch {
	case errors.Is(err, httpclient.ErrTokenInvalidated):
		return http.StatusUnauthorized, "session_expired", "Instagram session has expired"
	case errors.Is(err, httpclient.ErrChallengeRequired):
		return http.StatusForbidden, "challenge_required", "Instagram requires account verification"
	case errors.Is(err, httpclient.ErrCheckpointRequired):
		return http.StatusForbidden, "checkpoint_required", "Instagram requires account checkpoint verification"
	case errors.Is(err, httpclient.ErrConsentRequired):
		return http.StatusForbidden, "consent_required", "Instagram requires account consent confirmation"
	case errors.Is(err, httpclient.ErrAccountSuspended):
		return http.StatusForbidden, "account_suspended", "Instagram account is suspended"
	case errors.Is(err, httpclient.ErrRateLimited):
		return http.StatusTooManyRequests, "rate_limited", "Session verification temporarily rate limited"
	case httpapi.IsTransientSessionVerificationError(err):
		return http.StatusServiceUnavailable, "transient_network", "Session verification unavailable"
	case errors.Is(err, instameow.ErrMailboxMissing),
		errors.Is(err, httpclient.ErrPageInternalServerError),
		errors.Is(err, httpclient.ErrResponseReadFailed),
		errors.Is(err, httpclient.ErrRequestFailed),
		errors.Is(err, httpclient.ErrUnexpectedError),
		errors.Is(err, httpclient.ErrVersionIDNotFound),
		errors.Is(err, httpclient.ErrTooManyRedirects):
		return http.StatusServiceUnavailable, "upstream_unavailable", "Session verification unavailable"
	default:
		return http.StatusServiceUnavailable, "unknown_upstream", "Session verification unavailable"
	}
}

func writeInstagramLoginError(w http.ResponseWriter, requestID string, err error, cookieNames []string) {
	status, category, message := classifyInstagramLoginError(err)
	httpapi.LogSessionVerificationFailure(requestID, category, err, cookieNames)
	http.Error(w, message, status)
}

func (s *runtimeState) inbox(w http.ResponseWriter, r *http.Request) {
	client, _, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	folder := r.URL.Query().Get("folder")
	if folder == "" {
		folder = "INBOX"
	}
	if folder != "INBOX" && folder != "PENDING" && folder != "SPAM" {
		http.Error(w, "Invalid folder", 400)
		return
	}
	cursor := r.URL.Query().Get("cursor")
	var list slidetypes.Edged[slidetypes.Node[slidetypes.WrappedThreadInfo]]
	var pinned []slidetypes.WrappedThreadInfo
	if cursor != "" || folder != "INBOX" {
		page, err := client.PaginateMailbox(r.Context(), slidetypes.MakePaginateMailboxRequest(client.GetOwnFBID(), cursor, folder, nil))
		if err != nil || page == nil || page.Mailbox == nil {
			fail(w)
			return
		}
		list = page.Mailbox.ThreadsByFolder
	} else {
		resp, err := client.GetMailbox(r.Context())
		if err != nil || resp == nil || resp.Mailbox == nil {
			fail(w)
			return
		}
		list = resp.Mailbox.ThreadsByFolder
		pinned = resp.Mailbox.PinnedThreadsV2
	}
	result := make([]thread, 0, len(list.Edges))
	viewer := strconv.FormatInt(client.GetOwnFBID(), 10)
	seen := map[string]bool{}
	if cursor == "" && folder == "INBOX" {
		for _, node := range pinned {
			if t := node.AsIGDirectThread; t != nil && t.ID != "" {
				item := mapThread(t, viewer)
				s.mu.RLock()
				s.applyUnreadLocked(t, &item)
				s.mu.RUnlock()
				item.Pinned = true
				result = append(result, item)
				seen[t.ID] = true
				s.mu.Lock()
				if s.threadIDs == nil {
					s.threadIDs = make(map[string]string)
				}
				s.threadIDs[t.ID] = t.ThreadID
				s.mu.Unlock()
			}
		}
	}
	for _, edge := range list.Edges {
		if t := edge.Node.AsIGDirectThread; t != nil && t.ID != "" {
			if !seen[t.ID] {
				item := mapThread(t, viewer)
				s.mu.RLock()
				s.applyUnreadLocked(t, &item)
				s.mu.RUnlock()
				if folder != "INBOX" {
					item.Folder = "pending"
				}
				result = append(result, item)
				seen[t.ID] = true
			}
			s.mu.Lock()
			if s.client == client {
				if s.threadIDs == nil {
					s.threadIDs = make(map[string]string)
				}
				s.threadIDs[t.ID] = t.ThreadID
			}
			s.mu.Unlock()
		}
	}
	httpapi.WriteJSON(w, map[string]any{"threads": result, "nextCursor": list.PageInfo.EndCursor, "hasMore": list.PageInfo.HasNextPage})
}

func (s *runtimeState) accept(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !validID(id) {
		http.Error(w, "Invalid thread", 400)
		return
	}
	client, _, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	_, err := client.AcceptMessageRequest(r.Context(), &slidetypes.AcceptMessageRequestRequest{
		ThreadID: id, OfflineThreadingID: strconv.FormatInt(methods.GenerateEpochID(), 10),
	})
	if err != nil {
		fail(w)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "accepted"})
}

func (s *runtimeState) pin(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var input struct {
		Pinned bool `json:"pinned"`
	}
	if !decode(w, r, &input) {
		return
	}
	if !validID(id) {
		http.Error(w, "Invalid thread", 400)
		return
	}
	client, _, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	if _, err := client.PinThread(r.Context(), &slidetypes.PinThreadRequest{ThreadID: id, Pin: input.Pinned}); err != nil {
		fail(w)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]bool{"pinned": input.Pinned})
}

func validID(id string) bool {
	if id == "" || len(id) > 128 {
		return false
	}
	for _, r := range id {
		if !(r >= '0' && r <= '9' || r >= 'A' && r <= 'Z' || r >= 'a' && r <= 'z' || r == '-' || r == '_' || r == '=') {
			return false
		}
	}
	return true
}
func validSendID(id string) bool {
	if strings.HasPrefix(id, "new-") {
		user, err := strconv.ParseInt(strings.TrimPrefix(id, "new-"), 10, 64)
		return err == nil && user > 0
	}
	return validID(id)
}

const messageHistoryPageSize = 50

func (s *runtimeState) messages(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !validID(id) {
		http.Error(w, "Invalid thread", 400)
		return
	}
	client, accountID, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	mapSlidePage := func(list *slidetypes.SlideMessages) instagramPageResult {
		out := instagramPageResult{messages: []message{}}
		if list == nil {
			return out
		}
		out.nextCursor = list.PageInfo.EndCursor
		out.hasMore = list.PageInfo.HasNextPage
		for _, edge := range list.Edges {
			if edge.Node != nil && edge.Node.MessageID != "" {
				out.messages = append(out.messages, mapMessage(edge.Node, id, client.GetOwnFBID()))
			}
		}
		// Some responses contain only the reply ID. Resolve it from this page
		// when the original is available.
		byID := make(map[string]message, len(out.messages))
		for _, m := range out.messages {
			byID[m.ID] = m
		}
		for i := range out.messages {
			q := out.messages[i].ReplyTo
			if q == nil || q.Attachment != nil {
				continue
			}
			original, ok := byID[q.TargetID]
			if !ok || original.ID == out.messages[i].ID {
				continue
			}
			if q.SenderName == "" {
				q.SenderName = original.SenderName
			}
			if q.Snippet == "" {
				q.Snippet = original.Body
			}
			for _, a := range original.Attachments {
				if a.Kind == "link" {
					q.Snippet = a.URL
					break
				}
				if (a.Kind == "image" || a.Kind == "sticker") && a.URL != "" {
					copy := a
					q.Attachment = &copy
					break
				}
			}
		}
		return out
	}
	fetchCursorPage := func(fetchCursor string) func(context.Context) (instagramPageResult, error) {
		return func(ctx context.Context) (instagramPageResult, error) {
			c := fetchCursor
			resp, err := client.PaginateMessages(ctx, &slidetypes.PaginateMessagesRequest{
				AfterCursor:             &c,
				ThreadID:                id,
				FirstN:                  messageHistoryPageSize,
				InitialMessagePageCount: messageHistoryPageSize,
			})
			if err != nil || resp == nil || resp.ThreadInfo.AsIGDirectThread == nil {
				if err == nil {
					err = context.Canceled
				}
				return instagramPageResult{}, err
			}
			return mapSlidePage(resp.ThreadInfo.AsIGDirectThread.Messages), nil
		}
	}

	var page instagramPageResult
	reqCursor := r.URL.Query().Get("cursor")
	if reqCursor != "" {
		res, err := s.historyCache.GetOrFetch(r.Context(), accountID, id, reqCursor, fetchCursorPage(reqCursor))
		if err != nil {
			fail(w)
			return
		}
		page = res
		go saveInstagramPage(context.Background(), s.db, accountID, id, page, false)
	} else {
		forceRefresh := r.URL.Query().Get("refresh") == "1"
		if !forceRefresh {
			if cached, ok := loadInstagramCachedInitialPage(r.Context(), s.db, accountID, id, messageHistoryPageSize); ok {
				page = cached
				// Refresh latest messages in the background so opening a cached thread is instant (<2ms).
				go func() {
					bgCtx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
					defer cancel()
					resp, err := client.GetThread(bgCtx, slidetypes.MakeGetThreadInfoRequest(id))
					if err != nil || resp == nil || resp.ThreadInfo.AsIGDirectThread == nil {
						return
					}
					s.rememberThreadID(id, resp.ThreadInfo.AsIGDirectThread.ThreadID)
					fresh := mapSlidePage(resp.ThreadInfo.AsIGDirectThread.SlideMessages)
					saveInstagramPage(bgCtx, s.db, accountID, id, fresh, true)
					if fresh.hasMore && fresh.nextCursor != "" {
						s.historyCache.PrefetchNext(s.ctx, accountID, id, fresh.nextCursor, fetchCursorPage(fresh.nextCursor))
					}
					s.revision.Add(1)
				}()
			}
		}
		if len(page.messages) == 0 {
			resp, err := client.GetThread(r.Context(), slidetypes.MakeGetThreadInfoRequest(id))
			if err != nil || resp == nil || resp.ThreadInfo.AsIGDirectThread == nil {
				fail(w)
				return
			}
			s.rememberThreadID(id, resp.ThreadInfo.AsIGDirectThread.ThreadID)
			page = mapSlidePage(resp.ThreadInfo.AsIGDirectThread.SlideMessages)
			go saveInstagramPage(context.Background(), s.db, accountID, id, page, true)
		}
	}
	if page.hasMore && page.nextCursor != "" {
		s.historyCache.PrefetchNext(s.ctx, accountID, id, page.nextCursor, fetchCursorPage(page.nextCursor))
	}
	httpapi.WriteJSON(w, map[string]any{"messages": page.messages, "nextCursor": page.nextCursor, "hasMore": page.hasMore})
}

func (s *runtimeState) send(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var input struct {
		RequestID   string        `json:"requestID"`
		Body        string        `json:"body"`
		ReplyTo     string        `json:"replyTo"`
		ForwardFrom string        `json:"forwardFrom"`
		ForwardOwn  bool          `json:"forwardOwn"`
		Mentions    []textMention `json:"mentions,omitempty"`
	}
	if !decode(w, r, &input) {
		return
	}
	if !validSendID(id) || input.RequestID == "" || len(input.RequestID) > 128 || strings.TrimSpace(input.Body) == "" || len(input.ReplyTo) > 256 || (input.ForwardFrom != "" && !validID(input.ForwardFrom)) {
		http.Error(w, "Invalid message", 400)
		return
	}
	client, account, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	var forwardLongID string
	if input.ForwardFrom != "" {
		forwardLongID = s.longThreadID(input.ForwardFrom)
		if forwardLongID == "" {
			info, err := client.GetThread(r.Context(), slidetypes.MakeGetThreadInfoRequest(input.ForwardFrom))
			if err != nil || info == nil || info.ThreadInfo.AsIGDirectThread == nil {
				fail(w)
				return
			}
			forwardLongID = info.ThreadInfo.AsIGDirectThread.ThreadID
			s.rememberThreadID(input.ForwardFrom, forwardLongID)
		}
		if forwardLongID == "" {
			http.Error(w, "Source thread unavailable", 409)
			return
		}
	}
	fingerprint := input.Body + "\x00" + input.ReplyTo
	if len(input.Mentions) > 0 {
		if encoded, err := json.Marshal(input.Mentions); err == nil {
			fingerprint += "\x00" + string(encoded)
		}
	}
	if input.ForwardFrom != "" {
		fingerprint += "\x00" + forwardLongID + "\x00" + strconv.FormatBool(input.ForwardOwn)
	}
	// Reserve the request before sending. An interrupted request is never sent again automatically.
	res, err := s.db.ExecContext(r.Context(), "INSERT OR IGNORE INTO instagram_sends(account,request_id,thread_id,body,state,created_at) VALUES(?,?,?,?, 'pending',?)", account, input.RequestID, id, fingerprint, time.Now().UnixMilli())
	if err != nil {
		fail(w)
		return
	}
	count, _ := res.RowsAffected()
	if count == 0 {
		var threadID, body, state, messageID string
		err = s.db.QueryRowContext(r.Context(), "SELECT thread_id,body,state,message_id FROM instagram_sends WHERE account=? AND request_id=?", account, input.RequestID).Scan(&threadID, &body, &state, &messageID)
		if err != nil || threadID != id || body != fingerprint {
			http.Error(w, "Request ID conflict", 409)
			return
		}
		httpapi.WriteJSON(w, map[string]string{"state": state, "messageID": messageID})
		return
	}
	otid := strconv.FormatInt(methods.GenerateEpochID(), 10)
	sendBody, socketMentions := prepareInstagramMentions(input.Body, id, input.Mentions)
	req := &slidetypes.SendTextRequest{OfflineThreadingID: otid, Text: slidetypes.SensitiveString{Value: sendBody}}
	if len(socketMentions) > 0 {
		req.Mentions, req.MentionedUserIDs, req.Commands = slidetypes.SocketMentionsToInput(socketMentions)
	}
	if strings.HasPrefix(id, "new-") {
		userID, _ := strconv.ParseInt(strings.TrimPrefix(id, "new-"), 10, 64)
		user, err := client.GetUserForNewDM(r.Context(), userID)
		if err != nil || user == nil || user.Data == nil || user.Data.ID == "" {
			_, _ = s.db.ExecContext(context.Background(), "DELETE FROM instagram_sends WHERE account=? AND request_id=?", account, input.RequestID)
			fail(w)
			return
		}
		req.RecipientIGIDs = []string{user.Data.ID}
	} else {
		req.IGThreadIGID = &id
	}
	if input.ReplyTo != "" {
		req.ReplyToMessageID = &input.ReplyTo
	}
	if forwardLongID != "" {
		req.ForwardedFromThreadID = &forwardLongID
		req.IsForwardedFromOwnMessage = &input.ForwardOwn
	}
	response, err := client.SendMessage(r.Context(), req)
	state, messageID := "uncertain", ""
	if err == nil && response != nil && response.Message.MessageID != "" {
		state = "sent"
		messageID = response.Message.MessageID
	}
	_, saveErr := s.db.ExecContext(context.Background(), "UPDATE instagram_sends SET state=?,message_id=? WHERE account=? AND request_id=?", state, messageID, account, input.RequestID)
	if saveErr != nil && !errors.Is(saveErr, context.Canceled) {
		http.Error(w, "Send confirmation could not be saved", 502)
		return
	}
	s.revision.Add(1)
	result := map[string]string{"state": state, "messageID": messageID}
	if state == "sent" && strings.HasPrefix(id, "new-") {
		userID, _ := strconv.ParseInt(strings.TrimPrefix(id, "new-"), 10, 64)
		if ids, err := client.FetchThreadID(r.Context(), userID); err == nil && ids != nil && ids.ShortID != "" {
			result["threadID"] = ids.ShortID
		}
	}
	httpapi.WriteJSON(w, result)
}

func prepareInstagramMentions(body, threadID string, mentions []textMention) (string, socket.Mentions) {
	if len(mentions) == 0 {
		return body, nil
	}
	u16 := utf16.Encode([]rune(body))
	parsedThreadID, _ := strconv.ParseInt(threadID, 10, 64)
	shift := 0
	var out socket.Mentions
	for _, m := range mentions {
		if m.Length <= 0 || m.Offset < 0 {
			continue
		}
		off := m.Offset + shift
		if m.Type == "everyone" {
			if parsedThreadID <= 0 {
				continue
			}
			if off >= 0 && off < len(u16) && u16[off] == '@' {
				u16 = slices.Concat(u16[:off+1], []uint16{0x200d}, u16[off+1:])
				shift++
				out = append(out, socket.Mention{
					ID:     parsedThreadID,
					Offset: off,
					Length: m.Length + 1,
					Type:   socket.MentionTypeThread,
				})
			} else {
				out = append(out, socket.Mention{
					ID:     parsedThreadID,
					Offset: off,
					Length: m.Length,
					Type:   socket.MentionTypeThread,
				})
			}
			continue
		}
		uid, err := strconv.ParseInt(m.UserID, 10, 64)
		if err != nil || uid <= 0 {
			continue
		}
		out = append(out, socket.Mention{
			ID:     uid,
			Offset: off,
			Length: m.Length,
			Type:   socket.MentionTypePerson,
		})
	}
	if shift > 0 {
		body = string(utf16.Decode(u16))
	}
	return body, out
}

func (s *runtimeState) read(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var input struct {
		MessageID string `json:"messageID"`
		Timestamp int64  `json:"timestamp"`
	}
	if !decode(w, r, &input) {
		return
	}
	if !validID(id) || input.MessageID == "" {
		http.Error(w, "Invalid read request", 400)
		return
	}
	client, _, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	s.mu.RLock()
	longID := s.threadIDs[id]
	s.mu.RUnlock()
	if longID == "" {
		http.Error(w, "Thread mapping unavailable; refresh inbox", 409)
		return
	}
	empty := ""
	_, err := client.MarkRead(r.Context(), &slidetypes.MarkReadRequest{Metadata: slidetypes.MarkReadMetadata{IGThreadIGID: longID}, Data: slidetypes.MarkReadData{MessageID: input.MessageID, ItemID: &empty}})
	if err != nil {
		fail(w)
		return
	}
	if input.Timestamp > 0 {
		validated, err := client.MarkReadValidation(r.Context(), &slidetypes.MarkReadRequest{
			Metadata: slidetypes.MarkReadMetadata{IGThreadIGID: longID},
			Data:     slidetypes.MarkReadData{MessageID: input.MessageID, MessageTimestampMS: jsontime.UnixMilliString{Time: time.UnixMilli(input.Timestamp)}},
		})
		if err != nil || validated == nil || !validated.Validated {
			fail(w)
			return
		}
	}
	s.mu.Lock()
	if s.client == client && input.Timestamp > 0 {
		if s.unread == nil {
			s.unread = make(map[string]unreadState)
		}
		u := s.unread[longID]
		u.manualUnread = false
		if input.Timestamp > u.readThrough {
			u.readThrough = input.Timestamp
		}
		s.unread[longID] = u
	}
	s.mu.Unlock()
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "read"})
}
func (s *runtimeState) mute(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var input struct {
		Muted bool `json:"muted"`
	}
	if !decode(w, r, &input) {
		return
	}
	if !validID(id) {
		http.Error(w, "Invalid thread", 400)
		return
	}
	client, _, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	seconds := 0
	if input.Muted {
		seconds = -1
	}
	_, err := client.MuteThread(r.Context(), &slidetypes.MuteThreadRequest{ThreadID: id, MuteSeconds: seconds, OfflineThreadingID: strconv.FormatInt(methods.GenerateEpochID(), 10)})
	if err != nil {
		fail(w)
		return
	}
	httpapi.WriteJSON(w, map[string]bool{"muted": input.Muted})
}
