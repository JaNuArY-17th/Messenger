package whatsapp

import (
	"errors"
	"fmt"
	"mime"
	"net/http"
	"net/url"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func (s *runtimeState) handleInbox(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	filter := strings.ToLower(strings.TrimSpace(r.URL.Query().Get("filter")))
	if filter == "" {
		filter = "all"
	}
	labelID := strings.TrimSpace(r.URL.Query().Get("labelId"))
	limit := parseIntQuery(r, "limit", 50)
	offset := 0
	if cur := r.URL.Query().Get("cursor"); cur != "" {
		if n, err := strconv.Atoi(cur); err == nil && n > 0 {
			offset = n
		}
	}
	threads, hasMore, err := listThreads(s.db, acct, filter, labelID, limit, offset)
	if err != nil {
		writeClientError(w, err)
		return
	}
	missingAvatars := make([]string, 0, len(threads))
	for _, t := range threads {
		if t.AvatarURL == "" {
			missingAvatars = append(missingAvatars, t.ID)
		}
	}
	if len(missingAvatars) > 0 {
		s.scheduleAvatarHydration(acct, missingAvatars, false)
	}
	labels, _ := listLabels(s.db, acct)
	nextCursor := ""
	if hasMore {
		nextCursor = strconv.Itoa(offset + len(threads))
	}
	httpapi.WriteJSON(w, InboxResponse{
		Threads:    threads,
		Labels:     labels,
		HasMore:    hasMore,
		NextCursor: nextCursor,
		Revision:   s.revision.Load(),
	})
}

func (s *runtimeState) handleSearch(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	query := r.URL.Query().Get("q")
	limit := parseIntQuery(r, "limit", 30)
	res, err := searchLocal(s.db, acct, query, limit)
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, res)
}

func (s *runtimeState) handleSyncStatus(w http.ResponseWriter, _ *http.Request) {
	s.mu.RLock()
	st := s.historySync
	s.mu.RUnlock()
	if st.Phase == "" {
		st.Phase = "idle"
	}
	httpapi.WriteJSON(w, st)
}

func (s *runtimeState) handleHistoryRequest(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	var req HistoryRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if strings.TrimSpace(req.ThreadID) == "" {
		http.Error(w, "threadId is required", http.StatusBadRequest)
		return
	}
	if req.OldestMessageID == "" {
		if msgID, ts, fromMe, ok := getOldestMessageAnchor(s.db, acct, req.ThreadID); ok {
			req.OldestMessageID = msgID
			req.OldestMessageTimestamp = ts
			req.FromMe = fromMe
		} else {
			writeClientError(w, ErrNotFound)
			return
		}
	}
	if req.Count <= 0 {
		req.Count = 50
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.RequestHistorySync(r.Context(), req); err != nil {
		writeClientError(w, err)
		return
	}
	s.mu.Lock()
	s.historySync.Phase = "on_demand"
	st := s.historySync
	s.mu.Unlock()
	_ = saveSyncState(s.db, st)
	s.revision.Add(1)
	httpapi.WriteJSON(w, st)
}

func (s *runtimeState) handleGetMessages(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	limit := parseIntQuery(r, "limit", 50)
	beforeID := r.URL.Query().Get("beforeId")
	beforeTs := parseInt64Query(r, "beforeTs")
	afterID := r.URL.Query().Get("afterId")
	msgs, hasMore, err := listMessages(s.db, acct, threadID, limit, beforeID, beforeTs, afterID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	if t, exists, terr := getThread(s.db, acct, threadID); terr == nil && exists && t.AvatarURL == "" {
		s.scheduleAvatarHydration(acct, []string{threadID}, false)
	}
	httpapi.WriteJSON(w, MessagesResponse{
		Messages: msgs,
		HasMore:  hasMore,
		Revision: s.revision.Load(),
	})
}

func (s *runtimeState) handleSendMessage(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	var req SendMessageRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	// Regular @broadcast lists are receive-only.
	if strings.HasSuffix(threadID, "@broadcast") && threadID != "status@broadcast" {
		http.Error(w, "sending to regular @broadcast lists is not supported by WhatsApp", http.StatusNotImplemented)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	msg, err := client.SendMessage(r.Context(), threadID, req)
	if err != nil {
		writeClientError(w, err)
		return
	}
	if msg.ThreadID == "" {
		msg.ThreadID = threadID
	}
	if msg.Timestamp == 0 {
		msg.Timestamp = time.Now().Unix()
	}
	_ = upsertMessageRefresh(s.db, acct, msg, nil, nil, nil)
	s.ensureThreadForMessage(acct, msg, "", "")
	s.revision.Add(1)
	httpapi.WriteJSON(w, msg)
}

func (s *runtimeState) handleEditMessage(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	msgID := r.PathValue("msgId")
	var req EditMessageRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if strings.TrimSpace(req.Text) == "" {
		http.Error(w, "text is required", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	msg, err := client.EditMessage(r.Context(), threadID, msgID, req.Text)
	if err != nil {
		writeClientError(w, err)
		return
	}
	s.applyEdit(acct, threadID, msgID, req.Text)
	httpapi.WriteJSON(w, msg)
}

func (s *runtimeState) handleDeleteMessage(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	msgID := r.PathValue("msgId")
	forEveryone := r.URL.Query().Get("forEveryone") != "false"
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.DeleteMessage(r.Context(), threadID, msgID, forEveryone); err != nil {
		writeClientError(w, err)
		return
	}
	if forEveryone {
		s.applyRevoke(acct, threadID, msgID)
	} else {
		_ = deleteMessageRow(s.db, acct, threadID, msgID)
		s.revision.Add(1)
	}
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleReactMessage(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	msgID := r.PathValue("msgId")
	var req ReactRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.ReactMessage(r.Context(), threadID, msgID, req.Emoji); err != nil {
		writeClientError(w, err)
		return
	}
	s.applyReaction(acct, threadID, msgID, acct, req.Emoji, time.Now().Unix())
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleStarMessage(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	msgID := r.PathValue("msgId")
	var req StarRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.StarMessage(r.Context(), threadID, msgID, req.Starred); err != nil {
		writeClientError(w, err)
		return
	}
	if m, secret, opts, raw, ok, _ := getMessage(s.db, acct, threadID, msgID); ok {
		m.IsStarred = req.Starred
		_ = upsertMessage(s.db, acct, m, secret, opts, raw)
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleKeepMessage(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	msgID := r.PathValue("msgId")
	var req KeepRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.KeepMessage(r.Context(), threadID, msgID, req.Keep); err != nil {
		writeClientError(w, err)
		return
	}
	s.applyKeepInChat(acct, threadID, msgID, req.Keep)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleViewOnceReveal(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	msgID := r.PathValue("msgId")
	m, _, _, _, ok, err := getMessage(s.db, acct, threadID, msgID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	if !ok {
		http.Error(w, "message not found", http.StatusNotFound)
		return
	}
	if m.ViewOnceUnavailable {
		httpapi.WriteJSON(w, ViewOnceRevealResponse{Revealed: false, Unavailable: true})
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if _, err := client.DownloadMedia(r.Context(), threadID, msgID); err != nil {
		if errors.Is(err, ErrViewOnceUnavailable) || errors.Is(err, ErrNotFound) {
			httpapi.WriteJSON(w, ViewOnceRevealResponse{Revealed: false, Unavailable: true})
			return
		}
		writeClientError(w, err)
		return
	}
	_ = client.MarkRead(r.Context(), threadID, ReadRequest{MessageIDs: []string{msgID}, Played: true})
	mediaURL := fmt.Sprintf("/v1/whatsapp/threads/%s/media/%s", url.PathEscape(threadID), url.PathEscape(msgID))
	httpapi.WriteJSON(w, ViewOnceRevealResponse{Revealed: true, MediaURL: mediaURL, Unavailable: false})
}

func (s *runtimeState) handleGetReceipts(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	msgID := r.PathValue("msgId")
	items, err := listReceipts(s.db, acct, threadID, msgID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, ReceiptsResponse{Receipts: items})
}

func (s *runtimeState) handleForwardMessages(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	var req ForwardRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if len(req.MessageIDs) == 0 {
		http.Error(w, "messageIds is required", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	msgs, err := client.ForwardMessages(r.Context(), threadID, req)
	if err != nil {
		writeClientError(w, err)
		return
	}
	for _, m := range msgs {
		_ = upsertMessage(s.db, acct, m, nil, nil, nil)
		s.ensureThreadForMessage(acct, m, "", "")
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, MessagesResponse{Messages: msgs, Revision: s.revision.Load()})
}

func (s *runtimeState) handleMarkRead(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	var req ReadRequest
	if r.Body != nil && r.ContentLength != 0 {
		if !decodeJSON(w, r, &req) {
			return
		}
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.MarkRead(r.Context(), threadID, req); err != nil {
		writeClientError(w, err)
		return
	}
	if !req.Played {
		t, ok, err := getThread(s.db, acct, threadID)
		if err != nil {
			writeClientError(w, err)
			return
		}
		if ok {
			t.IsUnread = false
			t.UnreadCount = 0
			_ = upsertThread(s.db, acct, t)
		}
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleTyping(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	var req TypingRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.SendTyping(r.Context(), threadID, req); err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleDownloadMedia(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	msgID := r.PathValue("msgId")
	client := s.requireClient(w)
	if client == nil {
		return
	}
	dl, err := client.DownloadMedia(r.Context(), threadID, msgID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	w.Header().Set("X-Content-Type-Options", "nosniff")
	if dl.MimeType != "" {
		w.Header().Set("Content-Type", dl.MimeType)
	} else {
		w.Header().Set("Content-Type", "application/octet-stream")
	}
	if dl.FileName != "" {
		cleanName := sanitizeAttachmentFilename(dl.FileName)
		if cleanName != "" {
			if cd := mime.FormatMediaType("attachment", map[string]string{"filename": cleanName}); cd != "" {
				w.Header().Set("Content-Disposition", cd)
			}
		}
	}
	w.Header().Set("Content-Length", strconv.Itoa(len(dl.Data)))
	_, _ = w.Write(dl.Data)
}

func sanitizeAttachmentFilename(name string) string {
	name = strings.NewReplacer("\r", "", "\n", "").Replace(name)
	base := filepath.Base(name)
	if base == "" || base == "." || base == ".." || base == string(filepath.Separator) {
		return ""
	}
	return base
}

func (s *runtimeState) handleMuteThread(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	var req MuteRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.SetMuted(r.Context(), threadID, req.Muted, req.DurationSeconds); err != nil {
		writeClientError(w, err)
		return
	}
	t, ok, err := getThread(s.db, acct, threadID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	if ok {
		t.ID = threadID
		t.IsMuted = req.Muted
		if req.Muted && req.DurationSeconds > 0 {
			t.MuteUntil = time.Now().Unix() + req.DurationSeconds
		} else {
			t.MuteUntil = 0
		}
		_ = upsertThread(s.db, acct, t)
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handlePinThread(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	var req PinRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.SetPinned(r.Context(), threadID, req.Pinned); err != nil {
		writeClientError(w, err)
		return
	}
	t, _, err := getThread(s.db, acct, threadID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	t.ID = threadID
	t.IsPinned = req.Pinned
	_ = upsertThread(s.db, acct, t)
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleArchiveThread(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	var req ArchiveRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.SetArchived(r.Context(), threadID, req.Archived); err != nil {
		writeClientError(w, err)
		return
	}
	t, _, err := getThread(s.db, acct, threadID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	t.ID = threadID
	t.IsArchived = req.Archived
	_ = upsertThread(s.db, acct, t)
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleUnreadThread(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	var req UnreadRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.MarkUnread(r.Context(), threadID, req.Unread); err != nil {
		writeClientError(w, err)
		return
	}
	t, _, err := getThread(s.db, acct, threadID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	t.ID = threadID
	t.IsUnread = req.Unread
	if !req.Unread {
		t.UnreadCount = 0
	}
	_ = upsertThread(s.db, acct, t)
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleDeleteThread(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.DeleteChat(r.Context(), threadID); err != nil {
		writeClientError(w, err)
		return
	}
	_ = deleteThreadRow(s.db, acct, threadID)
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleLabelThread(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	var req LabelThreadRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if strings.TrimSpace(req.LabelID) == "" {
		http.Error(w, "labelId is required", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.SetChatLabel(r.Context(), threadID, req.LabelID, req.Labeled); err != nil {
		writeClientError(w, err)
		return
	}
	_ = toggleThreadLabel(s.db, acct, threadID, req.LabelID, req.Labeled)
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleGetMembers(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	client := s.requireClient(w)
	if client == nil {
		return
	}
	members, err := client.GetMembers(r.Context(), threadID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	s.mu.RLock()
	selfJID := s.jid
	selfLID := s.lid
	selfDisplay := s.displayName
	selfPush := s.pushName
	s.mu.RUnlock()

	missingAvatars := make([]string, 0, len(members))
	for i := range members {
		m := &members[i]
		if m.Phone == "" {
			m.Phone = phoneFromJID(m.ID)
		}
		if (selfJID != "" && m.ID == selfJID) || (acct != "" && m.ID == acct) || (selfLID != "" && m.LID == selfLID) {
			m.IsSelf = true
		}
		if s.db != nil {
			for _, candidate := range []string{m.ID, m.LID} {
				if candidate == "" {
					continue
				}
				if c, ok := getContact(s.db, acct, candidate); ok {
					if m.PushName == "" && c.PushName != "" {
						m.PushName = c.PushName
					}
					if m.BusinessName == "" && c.BusinessName != "" {
						m.BusinessName = c.BusinessName
					}
					if isFallbackMemberName(m.DisplayName, m.ID, m.LID, m.Phone) {
						if c.FullName != "" {
							m.DisplayName = c.FullName
						} else if c.FirstName != "" {
							m.DisplayName = c.FirstName
						} else if c.BusinessName != "" {
							m.DisplayName = c.BusinessName
						} else if c.PushName != "" {
							m.DisplayName = c.PushName
						}
					}
				}
			}
			if m.IsSelf {
				if m.PushName == "" && selfPush != "" {
					m.PushName = selfPush
				}
				if isFallbackMemberName(m.DisplayName, m.ID, m.LID, m.Phone) {
					if selfDisplay != "" {
						m.DisplayName = selfDisplay
					} else if selfPush != "" {
						m.DisplayName = selfPush
					}
				}
			}
			if isFallbackMemberName(m.DisplayName, m.ID, m.LID, m.Phone) {
				if name := getLatestSenderName(s.db, acct, threadID, m.ID, m.LID); name != "" {
					m.DisplayName = name
				}
			}
			if m.DisplayName == "" {
				if m.BusinessName != "" {
					m.DisplayName = m.BusinessName
				} else if m.PushName != "" {
					m.DisplayName = m.PushName
				} else if m.Phone != "" {
					m.DisplayName = m.Phone
				} else {
					m.DisplayName = m.ID
				}
			}
			if m.AvatarURL == "" {
				if cached, ok := getAvatarCache(s.db, acct, m.ID); ok && !cached.IsMissing && cached.URL != "" {
					m.AvatarURL = cached.URL
				} else if m.LID != "" {
					if cached, ok := getAvatarCache(s.db, acct, m.LID); ok && !cached.IsMissing && cached.URL != "" {
						m.AvatarURL = cached.URL
					}
				}
			}
		}
		if m.AvatarURL == "" {
			missingAvatars = append(missingAvatars, m.ID)
		}
	}
	sort.SliceStable(members, func(i, j int) bool {
		a, b := members[i], members[j]
		if a.IsSelf != b.IsSelf {
			return a.IsSelf
		}
		aAdmin := a.IsSuperAdmin || a.IsAdmin
		bAdmin := b.IsSuperAdmin || b.IsAdmin
		if aAdmin != bAdmin {
			return aAdmin
		}
		return strings.ToLower(a.DisplayName) < strings.ToLower(b.DisplayName)
	})
	if len(missingAvatars) > 0 {
		s.scheduleAvatarHydration(acct, missingAvatars, false)
	}
	httpapi.WriteJSON(w, MembersResponse{Members: members})
}

func isFallbackMemberName(name, id, lid, phone string) bool {
	n := strings.TrimSpace(name)
	return n == "" || n == id || (lid != "" && n == lid) || (phone != "" && n == phone)
}

func (s *runtimeState) handleGetProfile(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	client := s.requireClient(w)
	if client == nil {
		return
	}
	profile, err := client.GetProfile(r.Context(), threadID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	if profile.AvatarURL != "" {
		_ = upsertAvatarCache(s.db, acct, threadID, profile.AvatarURL, "", false)
		_ = updateThreadAvatarURL(s.db, acct, threadID, profile.AvatarURL)
		s.revision.Add(1)
	}
	httpapi.WriteJSON(w, profile)
}

func (s *runtimeState) handleRefreshAvatars(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	var req RefreshAvatarsRequest
	if r.Body != nil {
		_ = decodeJSON(w, r, &req)
	}
	jids := req.JIDs
	if len(jids) == 0 {
		if selfJID := s.ourJID(); selfJID != "" {
			jids = append(jids, selfJID)
		}
		if missing, err := listThreadsMissingAvatars(s.db, acct, 50); err == nil {
			jids = append(jids, missing...)
		}
	}
	scheduled := s.scheduleAvatarHydration(acct, jids, true)
	httpapi.WriteJSON(w, RefreshAvatarsResponse{
		Scheduled: scheduled,
		Revision:  s.revision.Load(),
	})
}

func (s *runtimeState) handleSetThreadDisappearing(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	var req DisappearingRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if req.Seconds < 0 {
		writeClientError(w, ErrInvalidInput)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.SetDisappearingTimer(r.Context(), threadID, req.Seconds); err != nil {
		writeClientError(w, err)
		return
	}
	t, _, err := getThread(s.db, acct, threadID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	t.ID = threadID
	t.EphemeralSeconds = req.Seconds
	_ = upsertThread(s.db, acct, t)
	s.revision.Add(1)
	httpapi.WriteJSON(w, DisappearingResponse{Seconds: req.Seconds})
}

func (s *runtimeState) handleGetDefaultDisappearing(w http.ResponseWriter, _ *http.Request) {
	raw, _ := loadConfig(s.db, configKeyDefaultDisappearing)
	secs, _ := strconv.Atoi(raw)
	httpapi.WriteJSON(w, DisappearingResponse{Seconds: secs})
}

func (s *runtimeState) handleSetDefaultDisappearing(w http.ResponseWriter, r *http.Request) {
	var req DisappearingRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if req.Seconds < 0 {
		writeClientError(w, ErrInvalidInput)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.SetDefaultDisappearingTimer(r.Context(), req.Seconds); err != nil {
		writeClientError(w, err)
		return
	}
	_ = saveConfig(s.db, configKeyDefaultDisappearing, strconv.Itoa(req.Seconds))
	s.revision.Add(1)
	httpapi.WriteJSON(w, DisappearingResponse{Seconds: req.Seconds})
}

func (s *runtimeState) handleGetStarred(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	limit := parseIntQuery(r, "limit", 50)
	msgs, err := listStarredMessages(s.db, acct, limit)
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, StarredResponse{Messages: msgs})
}

func (s *runtimeState) handleCreatePoll(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	var req CreatePollRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if strings.TrimSpace(req.Question) == "" || len(req.Options) < 2 {
		http.Error(w, "question and at least 2 options are required", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	msg, err := client.CreatePoll(r.Context(), threadID, req)
	if err != nil {
		writeClientError(w, err)
		return
	}
	if msg.ThreadID == "" {
		msg.ThreadID = threadID
	}
	_ = upsertMessage(s.db, acct, msg, nil, req.Options, nil)
	s.ensureThreadForMessage(acct, msg, "", "")
	s.revision.Add(1)
	httpapi.WriteJSON(w, msg)
}

func (s *runtimeState) handleVotePoll(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threadID := r.PathValue("id")
	msgID := r.PathValue("msgId")
	var req PollVoteRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.VotePoll(r.Context(), threadID, msgID, req.SelectedOptions); err != nil {
		writeClientError(w, err)
		return
	}
	s.applyDecodedPollVote(&PollVoteDecoded{
		ThreadID:        threadID,
		PollMessageID:   msgID,
		VoterID:         acct,
		SelectedOptions: req.SelectedOptions,
	})
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}
