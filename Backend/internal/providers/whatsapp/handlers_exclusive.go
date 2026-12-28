package whatsapp

import (
	"errors"
	"net/http"
	"strings"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func (s *runtimeState) handleCreateGroup(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	var req CreateGroupRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if strings.TrimSpace(req.Name) == "" {
		http.Error(w, "name is required", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	thread, err := client.CreateGroup(r.Context(), req)
	if err != nil {
		writeClientError(w, err)
		return
	}
	_ = upsertThread(s.db, acct, thread)
	s.revision.Add(1)
	httpapi.WriteJSON(w, thread)
}

func (s *runtimeState) handleUpdateGroupTopic(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	groupID := r.PathValue("id")
	var req GroupTopicRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.UpdateGroupTopic(r.Context(), groupID, req.Topic); err != nil {
		writeClientError(w, err)
		return
	}
	t, ok, err := getThread(s.db, acct, groupID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	if ok {
		t.Topic = req.Topic
		_ = upsertThread(s.db, acct, t)
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleUpdateGroupSettings(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	groupID := r.PathValue("id")
	var req GroupSettingsRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.UpdateGroupSettings(r.Context(), groupID, req); err != nil {
		writeClientError(w, err)
		return
	}
	t, _, err := getThread(s.db, acct, groupID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	t.ID = groupID
	t.Type = "group"
	if req.Announce != nil {
		t.IsAnnounce = *req.Announce
	}
	if req.Locked != nil {
		t.IsLocked = *req.Locked
	}
	if req.JoinApproval != nil {
		t.IsJoinApproval = *req.JoinApproval
	}
	if req.MemberAddMode != nil {
		t.MemberAddMode = *req.MemberAddMode
	}
	_ = upsertThread(s.db, acct, t)
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleGetGroupInviteLink(w http.ResponseWriter, r *http.Request) {
	groupID := r.PathValue("id")
	client := s.requireClient(w)
	if client == nil {
		return
	}
	link, err := client.GetGroupInviteLink(r.Context(), groupID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, InviteLinkResponse{InviteLink: link})
}

func (s *runtimeState) handleRevokeGroupInviteLink(w http.ResponseWriter, r *http.Request) {
	groupID := r.PathValue("id")
	client := s.requireClient(w)
	if client == nil {
		return
	}
	link, err := client.RevokeGroupInviteLink(r.Context(), groupID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, InviteLinkResponse{InviteLink: link})
}

func (s *runtimeState) handleJoinGroup(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	var req JoinGroupRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if strings.TrimSpace(req.InviteLinkOrCode) == "" {
		http.Error(w, "inviteLinkOrCode is required", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	thread, err := client.JoinGroupWithLink(r.Context(), req.InviteLinkOrCode)
	if err != nil {
		writeClientError(w, err)
		return
	}
	_ = upsertThread(s.db, acct, thread)
	s.revision.Add(1)
	httpapi.WriteJSON(w, thread)
}

func (s *runtimeState) handleGetGroupJoinRequests(w http.ResponseWriter, r *http.Request) {
	groupID := r.PathValue("id")
	client := s.requireClient(w)
	if client == nil {
		return
	}
	reqs, err := client.GetGroupJoinRequests(r.Context(), groupID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, GroupJoinRequestsResponse{Requests: reqs})
}

func (s *runtimeState) handleGroupJoinRequestsDecision(w http.ResponseWriter, r *http.Request) {
	groupID := r.PathValue("id")
	var req GroupJoinRequestsDecisionRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if len(req.Participants) == 0 || (req.Action != "approve" && req.Action != "reject") {
		http.Error(w, "participants and valid action (approve|reject) are required", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.UpdateGroupJoinRequests(r.Context(), groupID, req); err != nil {
		writeClientError(w, err)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleGroupParticipants(w http.ResponseWriter, r *http.Request) {
	groupID := r.PathValue("id")
	var req GroupParticipantsRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	switch req.Action {
	case "add", "remove", "promote", "demote":
	default:
		http.Error(w, "action must be add, remove, promote, or demote", http.StatusBadRequest)
		return
	}
	if len(req.Participants) == 0 {
		http.Error(w, "participants is required", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.UpdateGroupParticipants(r.Context(), groupID, req); err != nil {
		writeClientError(w, err)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleLeaveGroup(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	groupID := r.PathValue("id")
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.LeaveGroup(r.Context(), groupID); err != nil {
		writeClientError(w, err)
		return
	}
	_ = deleteThreadRow(s.db, acct, groupID)
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleGetCommunities(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	if client := s.activeClient(); client != nil {
		if comms, err := client.GetCommunities(r.Context()); err == nil {
			httpapi.WriteJSON(w, CommunitiesResponse{Communities: comms})
			return
		}
	}
	comms, err := listCommunities(s.db, acct)
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, CommunitiesResponse{Communities: comms})
}

func (s *runtimeState) handleGetCommunitySubgroups(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	commID := r.PathValue("id")
	if client := s.activeClient(); client != nil {
		if sgs, err := client.GetCommunitySubgroups(r.Context(), commID); err == nil {
			httpapi.WriteJSON(w, CommunitySubgroupsResponse{Subgroups: sgs})
			return
		}
	}
	sgs, err := listCommunitySubgroups(s.db, acct, commID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, CommunitySubgroupsResponse{Subgroups: sgs})
}

func (s *runtimeState) handleGetNewsletters(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	if client := s.activeClient(); client != nil {
		if nls, err := client.GetNewsletters(r.Context()); err == nil {
			for _, nl := range nls {
				_ = upsertNewsletter(s.db, acct, nl)
			}
			httpapi.WriteJSON(w, NewslettersResponse{Newsletters: nls})
			return
		}
	}
	nls, err := listNewsletters(s.db, acct)
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, NewslettersResponse{Newsletters: nls})
}

func (s *runtimeState) handleFollowNewsletter(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.FollowNewsletter(r.Context(), id); err != nil {
		writeClientError(w, err)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleUnfollowNewsletter(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	id := r.PathValue("id")
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.UnfollowNewsletter(r.Context(), id); err != nil {
		writeClientError(w, err)
		return
	}
	_ = deleteNewsletter(s.db, acct, id)
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleMuteNewsletter(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	id := r.PathValue("id")
	var req NewsletterMuteRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.MuteNewsletter(r.Context(), id, req.Muted); err != nil {
		writeClientError(w, err)
		return
	}
	if s.db != nil {
		_, _ = s.db.Exec(`UPDATE whatsapp_newsletters SET muted = ? WHERE account_id = ? AND newsletter_id = ?`, boolToInt(req.Muted), acct, id)
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleGetNewsletterMessages(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	limit := parseIntQuery(r, "limit", 25)
	if limit <= 0 {
		limit = 25
	} else if limit > 200 {
		limit = 200
	}
	beforeServerID := parseIntQuery(r, "beforeServerId", 0)
	client := s.requireClient(w)
	if client == nil {
		return
	}
	msgs, err := client.GetNewsletterMessages(r.Context(), id, limit, beforeServerID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, NewsletterMessagesResponse{Messages: msgs})
}

func (s *runtimeState) handleReactNewsletterMessage(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	msgID := r.PathValue("msgId")
	var req NewsletterReactRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.ReactNewsletterMessage(r.Context(), id, msgID, req.ServerID, req.Emoji); err != nil {
		writeClientError(w, err)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleGetStatusUpdates(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	updates, err := listStatusUpdates(s.db, acct)
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, StatusUpdatesResponse{Updates: updates})
}

func (s *runtimeState) handlePostStatusUpdate(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	var req PostStatusRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	st, err := client.PostStatusUpdate(r.Context(), req)
	if err != nil {
		writeClientError(w, err)
		return
	}
	_ = upsertStatusUpdate(s.db, acct, st)
	s.revision.Add(1)
	httpapi.WriteJSON(w, st)
}

func (s *runtimeState) handleGetBroadcasts(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	threads, _, err := listThreads(s.db, acct, "broadcasts", "", 100, 0)
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, BroadcastsResponse{Broadcasts: threads})
}

func (s *runtimeState) handleGetPrivacy(w http.ResponseWriter, r *http.Request) {
	client := s.requireClient(w)
	if client == nil {
		return
	}
	ps, err := client.GetPrivacySettings(r.Context())
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, ps)
}

func (s *runtimeState) handleSetPrivacy(w http.ResponseWriter, r *http.Request) {
	var body map[string]string
	if !decodeJSON(w, r, &body) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	var last PrivacySettings
	for k, v := range body {
		if v == "" {
			continue
		}
		ps, err := client.SetPrivacySetting(r.Context(), k, v)
		if err != nil {
			writeClientError(w, err)
			return
		}
		last = ps
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, last)
}

func (s *runtimeState) handleGetBlocklist(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	if client := s.activeClient(); client != nil {
		if bl, err := client.GetBlocklist(r.Context()); err == nil {
			_ = replaceBlocklist(s.db, acct, bl.JIDs, bl.DHash)
			httpapi.WriteJSON(w, bl)
			return
		}
	}
	jids, err := listBlocklist(s.db, acct)
	if err != nil {
		writeClientError(w, err)
		return
	}
	dhash, _ := loadConfig(s.db, configKeyBlocklistDHash)
	httpapi.WriteJSON(w, BlocklistResponse{JIDs: jids, DHash: dhash})
}

func (s *runtimeState) handleUpdateBlocklist(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	var req BlocklistUpdateRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if req.JID == "" || (req.Action != "block" && req.Action != "unblock") {
		http.Error(w, "jid and action (block|unblock) are required", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	bl, err := client.UpdateBlocklist(r.Context(), req.JID, req.Action)
	if err != nil {
		if errors.Is(err, ErrNotModified) {
			jids, listErr := listBlocklist(s.db, acct)
			if listErr != nil {
				writeClientError(w, listErr)
				return
			}
			dhash, _ := loadConfig(s.db, configKeyBlocklistDHash)
			s.revision.Add(1)
			httpapi.WriteJSON(w, BlocklistResponse{JIDs: jids, DHash: dhash})
			return
		}
		writeClientError(w, err)
		return
	}
	_ = replaceBlocklist(s.db, acct, bl.JIDs, bl.DHash)
	s.revision.Add(1)
	httpapi.WriteJSON(w, bl)
}

func (s *runtimeState) handleSetPresence(w http.ResponseWriter, r *http.Request) {
	var req PresenceRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.SetPresence(r.Context(), req.Available); err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleSubscribePresence(w http.ResponseWriter, r *http.Request) {
	var req PresenceSubscribeRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if strings.TrimSpace(req.JID) == "" {
		http.Error(w, "jid is required", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.SubscribePresence(r.Context(), req.JID); err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, OKResponse{OK: true, Revision: s.revision.Load()})
}

func (s *runtimeState) handleCheckNumbers(w http.ResponseWriter, r *http.Request) {
	var req CheckNumbersRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if len(req.Phones) == 0 {
		http.Error(w, "phones is required", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	results, err := client.CheckOnWhatsApp(r.Context(), req.Phones)
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, CheckNumbersResponse{Results: results})
}

func (s *runtimeState) handleIdentityResolve(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	rawJID := strings.TrimSpace(r.URL.Query().Get("jid"))
	if rawJID == "" {
		http.Error(w, "jid query parameter is required", http.StatusBadRequest)
		return
	}
	if res, ok := resolveLocalIdentity(s.db, acct, rawJID); ok {
		httpapi.WriteJSON(w, res)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	res, err := client.ResolveIdentity(r.Context(), rawJID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	if res.LID != "" && res.JID != "" && !strings.HasSuffix(res.JID, "@lid") {
		_ = upsertLIDMapping(s.db, acct, res.LID, res.JID)
	}
	httpapi.WriteJSON(w, res)
}

func (s *runtimeState) handleIdentityDevices(w http.ResponseWriter, r *http.Request) {
	client := s.requireClient(w)
	if client == nil {
		return
	}
	devices, err := client.GetLinkedDevices(r.Context())
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, IdentityDevicesResponse{Devices: devices})
}

func (s *runtimeState) handleGetLabels(w http.ResponseWriter, r *http.Request) {
	acct := httpapi.AccountID(r.Context())
	labels, err := listLabels(s.db, acct)
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, LabelsResponse{Labels: labels})
}
