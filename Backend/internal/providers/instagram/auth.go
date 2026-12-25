package instagram

import (
	"context"
	"errors"
	"log"
	"net/http"
	"strconv"
	"strings"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"

	"go.mau.fi/mautrix-meta/pkg/instameow"
	"go.mau.fi/mautrix-meta/pkg/instameow/slidetypes"
	"go.mau.fi/mautrix-meta/pkg/messagix/cookies"
	"go.mau.fi/mautrix-meta/pkg/messagix/httpclient"
	"go.mau.fi/mautrix-meta/pkg/messagix/types"
	"go.mau.fi/util/exhttp"
)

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
	s.sessionMu.Lock()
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
	s.sessionMu.Unlock()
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
					now := time.Now()
					// Prune expired entries to bound memory over long sessions.
					for uid, exp := range s.typingUntil[typing.ThreadID] {
						if !exp.After(now) {
							delete(s.typingUntil[typing.ThreadID], uid)
						}
					}
					s.typingUntil[typing.ThreadID][typing.SenderID] = now.Add(6 * time.Second)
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
			s.mu.Lock()
			shouldStart := s.client == client && !s.resnapshotRunning && s.status != "expired" && s.status != "verification_required"
			if shouldStart {
				s.resnapshotRunning = true
			}
			s.mu.Unlock()
			if shouldStart {
				go func() {
					defer func() {
						s.mu.Lock()
						if s.client == client {
							s.resnapshotRunning = false
						}
						s.mu.Unlock()
					}()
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
