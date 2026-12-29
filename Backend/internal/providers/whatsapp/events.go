package whatsapp

import (
	"bytes"
	"context"
	"crypto/sha256"
	"fmt"
	"strings"
	"time"

	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/proto/waHistorySync"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"google.golang.org/protobuf/proto"
)

// handleEvent maps every relevant whatsmeow (or fake-test) event into SQLCipher
// persistence and bumps the atomic revision counter so clients refresh promptly.
func (s *runtimeState) handleEvent(raw any) {
	if raw == nil {
		return
	}
	switch evt := raw.(type) {
	case *events.Connected:
		s.mu.Lock()
		s.connected = true
		if s.accountID != "" {
			s.authStep = "connected"
		}
		s.lastError = ""
		s.mu.Unlock()
		s.revision.Add(1)

	case *events.Disconnected:
		s.mu.Lock()
		s.connected = false
		s.mu.Unlock()
		s.revision.Add(1)

	case *events.StreamReplaced:
		s.mu.Lock()
		s.connected = false
		s.lastError = "stream replaced by another session"
		s.mu.Unlock()
		s.revision.Add(1)

	case *events.LoggedOut:
		if wc, ok := s.activeClient().(*whatsmeowClient); ok {
			wc.resetClient()
		}
		s.clearSession(true)

	case *events.PairSuccess:
		user := AuthUser{
			AccountID:   evt.ID.ToNonAD().String(),
			JID:         evt.ID.ToNonAD().String(),
			LID:         evt.LID.ToNonAD().String(),
			Phone:       phoneFromJID(evt.ID.ToNonAD().String()),
			DisplayName: evt.BusinessName,
		}
		s.applyAuthenticatedUser(user)

	case *events.PairError:
		s.mu.Lock()
		if evt.Error != nil {
			s.lastError = evt.Error.Error()
		}
		s.authStep = "idle"
		s.mu.Unlock()
		s.revision.Add(1)

	case *events.TemporaryBan:
		s.mu.Lock()
		s.connected = false
		s.lastError = fmt.Sprintf("temporary ban: %s", evt.Code.String())
		s.mu.Unlock()
		s.revision.Add(1)

	case *events.ConnectFailure:
		s.mu.Lock()
		s.connected = false
		s.lastError = fmt.Sprintf("connect failure: %s", evt.Message)
		s.mu.Unlock()
		s.revision.Add(1)

	case *events.Message:
		s.handleMessageEvent(evt)

	case *events.UndecryptableMessage:
		s.handleUndecryptableMessage(evt)

	case *events.Receipt:
		s.handleReceiptEvent(evt)

	case *events.Presence:
		acct := s.account()
		if acct == "" || s.db == nil {
			return
		}
		var ls int64
		if !evt.LastSeen.IsZero() {
			ls = evt.LastSeen.Unix()
		}
		_ = upsertPresence(s.db, acct, evt.From.ToNonAD().String(), !evt.Unavailable, ls, "", "")
		s.revision.Add(1)

	case *events.ChatPresence:
		acct := s.account()
		if acct == "" || s.db == nil {
			return
		}
		_ = upsertPresence(s.db, acct, evt.Sender.ToNonAD().String(), true, time.Now().Unix(), string(evt.State), string(evt.Media))
		s.revision.Add(1)

	case *events.HistorySync:
		s.handleHistorySync(evt)

	case *events.GroupInfo:
		s.handleGroupInfoEvent(evt)

	case *events.JoinedGroup:
		s.handleJoinedGroupEvent(evt)

	case *events.NewsletterJoin:
		s.handleNewsletterJoin(evt)

	case *events.NewsletterLeave:
		acct := s.account()
		if acct != "" && s.db != nil {
			_ = deleteNewsletter(s.db, acct, evt.ID.String())
			s.revision.Add(1)
		}

	case *events.NewsletterMuteChange:
		s.handleNewsletterMute(evt)

	case *events.NewsletterLiveUpdate:
		s.handleNewsletterLiveUpdate(evt)

	case *events.NewsletterMilestone:
		s.handleNewsletterMilestone(evt)

	case *events.Picture:
		acct := s.account()
		if acct != "" && s.db != nil && evt != nil {
			jid := evt.JID.ToNonAD().String()
			if evt.Remove {
				_ = upsertAvatarCache(s.db, acct, jid, "", "", true)
				_ = updateThreadAvatarURL(s.db, acct, jid, "")
				s.revision.Add(1)
			} else {
				s.scheduleAvatarHydration(acct, []string{jid}, true)
			}
		}

	case *events.Blocklist:
		acct := s.account()
		if acct != "" && s.db != nil {
			if evt.Action == events.BlocklistActionModify {
				if c := s.activeClient(); c != nil {
					go func() {
						ctx, cancel := context.WithTimeout(s.ctx, 10*time.Second)
						defer cancel()
						if bl, err := c.GetBlocklist(ctx); err == nil {
							_ = replaceBlocklist(s.db, acct, bl.JIDs, bl.DHash)
							s.revision.Add(1)
						}
					}()
				}
				return
			}
			existing, _ := listBlocklist(s.db, acct)
			for _, ch := range evt.Changes {
				existing = updateStringSet(existing, ch.JID.ToNonAD().String(), ch.Action == events.BlocklistChangeActionBlock)
			}
			_ = replaceBlocklist(s.db, acct, existing, evt.DHash)
			s.revision.Add(1)
		}

	case *events.Contact:
		s.handleAppStateContact(evt)

	case *events.PushName:
		s.handleAppStatePushName(evt)

	case *events.BusinessName:
		acct := s.account()
		if acct != "" && s.db != nil {
			_ = upsertContact(s.db, acct, evt.JID.ToNonAD().String(), "", phoneFromJID(evt.JID.ToNonAD().String()), "", "", "", evt.NewBusinessName)
			s.revision.Add(1)
		}

	case *events.PushNameSetting:
		if evt.Action != nil && evt.Action.GetName() != "" {
			s.mu.Lock()
			s.pushName = evt.Action.GetName()
			if s.displayName == "" {
				s.displayName = evt.Action.GetName()
			}
			s.mu.Unlock()
			s.revision.Add(1)
		}

	case *events.Pin:
		s.handleAppStatePin(evt)

	case *events.Mute:
		s.handleAppStateMute(evt)

	case *events.Archive:
		s.handleAppStateArchive(evt)

	case *events.MarkChatAsRead:
		s.handleAppStateMarkRead(evt)

	case *events.Star:
		s.handleAppStateStar(evt)

	case *events.DeleteForMe:
		acct := s.account()
		if acct != "" && s.db != nil && evt.MessageID != "" {
			_ = deleteMessageRow(s.db, acct, evt.ChatJID.ToNonAD().String(), evt.MessageID)
			s.revision.Add(1)
		}

	case *events.ClearChat:
		acct := s.account()
		if acct != "" && s.db != nil {
			_ = clearThreadMessages(s.db, acct, evt.JID.ToNonAD().String())
			s.revision.Add(1)
		}

	case *events.DeleteChat:
		acct := s.account()
		if acct != "" && s.db != nil {
			_ = deleteThreadRow(s.db, acct, evt.JID.ToNonAD().String())
			s.revision.Add(1)
		}

	case *events.LabelEdit:
		acct := s.account()
		if acct != "" && s.db != nil && evt.Action != nil {
			_ = upsertLabel(s.db, acct, Label{
				ID:         evt.LabelID,
				Name:       evt.Action.GetName(),
				Color:      evt.Action.GetColor(),
				Deleted:    evt.Action.GetDeleted(),
				OrderIndex: evt.Action.GetOrderIndex(),
			})
			s.revision.Add(1)
		}

	case *events.LabelAssociationChat:
		acct := s.account()
		if acct != "" && s.db != nil && evt.Action != nil {
			_ = toggleThreadLabel(s.db, acct, evt.JID.ToNonAD().String(), evt.LabelID, evt.Action.GetLabeled())
			s.revision.Add(1)
		}

	case *events.LabelAssociationMessage:
		acct := s.account()
		if acct != "" && s.db != nil && evt.Action != nil {
			_ = toggleMessageLabel(s.db, acct, evt.JID.ToNonAD().String(), evt.MessageID, evt.LabelID, evt.Action.GetLabeled())
			s.revision.Add(1)
		}

	case *events.AppStateSyncComplete:
		s.revision.Add(1)

	case *events.CallOffer:
		// Native VoIP calls are NOT faked — record a non-interactive call log notice.
		acct := s.account()
		if acct != "" && s.db != nil {
			chatID := evt.CallCreator.ToNonAD().String()
			msg := Message{
				ID:          "call-" + evt.CallID,
				ThreadID:    chatID,
				SenderID:    chatID,
				IsOutgoing:  false,
				Timestamp:   evt.Timestamp.Unix(),
				Text:        "Incoming WhatsApp call (not supported on linked desktop client)",
				MessageType: "call",
			}
			isNew := !messageExists(s.db, acct, msg.ThreadID, msg.ID)
			_ = upsertMessageRefresh(s.db, acct, msg, nil, nil, nil)
			s.ensureThreadForMessageWithUnread(acct, msg, "", "", isNew)
			s.revision.Add(1)
		}

	case *events.CallTerminate:
		s.revision.Add(1)

	case *PollVoteDecoded:
		// Custom internal test/helper hook for decrypted poll votes.
		s.applyDecodedPollVote(evt)
	}
}

// PollVoteDecoded allows internal callers and offline tests to supply a decrypted poll vote.
type PollVoteDecoded struct {
	ThreadID        string
	PollMessageID   string
	VoterID         string
	SelectedOptions []string
	SelectedHashes  [][]byte
}

func (s *runtimeState) handleMessageEvent(evt *events.Message) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil {
		return
	}

	// Capture LID <-> PN mappings carried in message source.
	s.recordSourceLIDMappings(acct, evt.Info.MessageSource)

	chatID, senderID, chatLID, senderLID := s.canonicalizeMessageParticipants(acct, evt.Info.MessageSource)
	if chatLID == "" {
		chatLID = senderLID
	}

	msgProto := unwrapMessage(evt.Message)
	if msgProto == nil {
		return
	}

	// Protocol messages: revoke, edit, ephemeral change, history sync notice.
	if pm := msgProto.GetProtocolMessage(); pm != nil {
		switch pm.GetType() {
		case waE2E.ProtocolMessage_REVOKE:
			if key := pm.GetKey(); key != nil && key.GetID() != "" {
				s.applyRevoke(acct, chatID, key.GetID())
				return
			}
		case waE2E.ProtocolMessage_MESSAGE_EDIT:
			if key := pm.GetKey(); key != nil && key.GetID() != "" && pm.GetEditedMessage() != nil {
				newText := extractMessageText(unwrapMessage(pm.GetEditedMessage()))
				s.applyEdit(acct, chatID, key.GetID(), newText)
				return
			}
		case waE2E.ProtocolMessage_EPHEMERAL_SETTING:
			t, _, err := getThread(s.db, acct, chatID)
			if err == nil {
				t.ID = chatID
				if t.Type == "" {
					t.Type = classifyJIDType(chatID)
				}
				if chatLID != "" {
					t.LID = chatLID
				}
				t.EphemeralSeconds = int(pm.GetEphemeralExpiration())
				_ = upsertThread(s.db, acct, t)
				s.revision.Add(1)
			}
			return
		}
		return
	}

	// Reactions
	if rx := msgProto.GetReactionMessage(); rx != nil {
		if key := rx.GetKey(); key != nil && key.GetID() != "" {
			s.applyReaction(acct, chatID, key.GetID(), senderID, rx.GetText(), evt.Info.Timestamp.Unix())
			return
		}
	}

	// Keep-in-chat
	if kic := msgProto.GetKeepInChatMessage(); kic != nil {
		if key := kic.GetKey(); key != nil && key.GetID() != "" {
			keep := kic.GetKeepType() == waE2E.KeepType_KEEP_FOR_ALL
			s.applyKeepInChat(acct, chatID, key.GetID(), keep)
			return
		}
	}

	// Poll vote update (decrypt using real whatsmeow client if available).
	if pu := msgProto.GetPollUpdateMessage(); pu != nil {
		pollKey := pu.GetPollCreationMessageKey()
		if pollKey != nil && pollKey.GetID() != "" {
			var hashes [][]byte
			decrypted := false
			decrypt := s.pollVoteDecryptor
			if decrypt == nil {
				if wc, ok := s.activeClient().(*whatsmeowClient); ok {
					decrypt = wc.decryptPollVote
				}
			}
			if decrypt != nil {
				if vote, err := decrypt(s.ctx, evt); err == nil && vote != nil {
					hashes = vote.GetSelectedOptions()
					decrypted = true
				}
			}
			if decrypted {
				s.applyDecodedPollVote(&PollVoteDecoded{
					ThreadID:       chatID,
					PollMessageID:  pollKey.GetID(),
					VoterID:        senderID,
					SelectedHashes: hashes,
				})
			}
		}
		return
	}

	// Status update
	if chatID == types.StatusBroadcastJID.String() {
		st := StatusUpdate{
			ID:         evt.Info.ID,
			SenderID:   senderID,
			SenderName: evt.Info.PushName,
			Text:       extractMessageText(msgProto),
			Timestamp:  evt.Info.Timestamp.Unix(),
			ExpiresAt:  evt.Info.Timestamp.Unix() + 86400,
		}
		if img := msgProto.GetImageMessage(); img != nil {
			st.MediaType = "image"
			st.MimeType = img.GetMimetype()
		} else if vid := msgProto.GetVideoMessage(); vid != nil {
			st.MediaType = "video"
			st.MimeType = vid.GetMimetype()
		}
		_ = upsertStatusUpdate(s.db, acct, st)
		s.revision.Add(1)
		return
	}

	m, secret, pollOpts := protoToMessage(evt.Info, evt.Message)
	m.ThreadID = chatID
	m.SenderID = senderID
	if senderLID != "" {
		m.SenderLID = senderLID
	}
	if evt.Info.ServerID > 0 {
		m.ServerID = int(evt.Info.ServerID)
	}
	if evt.NewsletterMeta != nil && !evt.NewsletterMeta.EditTS.IsZero() {
		m.IsEdited = true
	}
	rawBytes, _ := proto.Marshal(evt.Message)
	isNew := !messageExists(s.db, acct, m.ThreadID, m.ID)
	_ = upsertMessageRefresh(s.db, acct, m, secret, pollOpts, rawBytes)
	s.ensureThreadForMessageWithUnread(acct, m, evt.Info.PushName, chatLID, isNew)
	s.revision.Add(1)
}

func (s *runtimeState) handleUndecryptableMessage(evt *events.UndecryptableMessage) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil {
		return
	}
	s.recordSourceLIDMappings(acct, evt.Info.MessageSource)
	chatID, senderID, chatLID, senderLID := s.canonicalizeMessageParticipants(acct, evt.Info.MessageSource)
	if evt.UnavailableType == events.UnavailableTypeViewOnce {
		msg := Message{
			ID:                  evt.Info.ID,
			ThreadID:            chatID,
			SenderID:            senderID,
			SenderLID:           senderLID,
			SenderName:          evt.Info.PushName,
			IsOutgoing:          evt.Info.IsFromMe,
			Timestamp:           evt.Info.Timestamp.Unix(),
			Text:                "View-once message unavailable on companion device",
			MessageType:         "view_once_unavailable",
			IsViewOnce:          true,
			ViewOnceUnavailable: true,
		}
		isNew := !messageExists(s.db, acct, msg.ThreadID, msg.ID)
		_ = upsertMessageRefresh(s.db, acct, msg, nil, nil, nil)
		s.ensureThreadForMessageWithUnread(acct, msg, evt.Info.PushName, chatLID, isNew)
		s.revision.Add(1)
	}
}

func (s *runtimeState) handleReceiptEvent(evt *events.Receipt) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil {
		return
	}
	status := "delivered"
	switch evt.Type {
	case types.ReceiptTypeRead, types.ReceiptTypeReadSelf:
		status = "read"
	case types.ReceiptTypePlayed, types.ReceiptTypePlayedSelf:
		status = "played"
	case types.ReceiptTypeDelivered, types.ReceiptTypeSender:
		status = "delivered"
	default:
		// Ignore retry/hist_sync receipts for message status UI.
		return
	}
	chatID := s.canonicalizeJIDString(acct, evt.Chat.ToNonAD().String())
	userID := s.canonicalizeJIDString(acct, evt.Sender.ToNonAD().String())
	ts := evt.Timestamp.Unix()
	if ts == 0 {
		ts = time.Now().Unix()
	}
	for _, msgID := range evt.MessageIDs {
		_ = upsertReceipt(s.db, acct, chatID, string(msgID), ReceiptItem{
			UserID:    userID,
			Status:    status,
			Timestamp: ts,
		})
		if m, secret, opts, raw, ok, err := getMessage(s.db, acct, chatID, string(msgID)); err == nil && ok {
			if receiptRank(status) >= receiptRank(m.Status) {
				m.Status = status
				_ = upsertMessage(s.db, acct, m, secret, opts, raw)
			}
		}
	}
	s.revision.Add(1)
}

func receiptRank(status string) int {
	switch status {
	case "played":
		return 3
	case "read":
		return 2
	case "delivered":
		return 1
	default:
		return 0
	}
}

func (s *runtimeState) handleHistorySync(evt *events.HistorySync) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil || evt.Data == nil {
		return
	}
	data := evt.Data
	phase := "recent"
	switch data.GetSyncType() {
	case waHistorySync.HistorySync_INITIAL_BOOTSTRAP:
		phase = "bootstrap"
	case waHistorySync.HistorySync_INITIAL_STATUS_V3:
		phase = "status"
	case waHistorySync.HistorySync_FULL:
		phase = "full"
	case waHistorySync.HistorySync_ON_DEMAND, waHistorySync.HistorySync_RECENT_CONVERSATIONS_ON_DEMAND:
		phase = "on_demand"
	case waHistorySync.HistorySync_PUSH_NAME:
		phase = "push_names"
	}

	syncedChats := 0
	syncedMessages := 0

	// Push names
	for _, pn := range data.GetPushnames() {
		if pn.GetID() != "" && pn.GetPushname() != "" {
			_ = upsertContact(s.db, acct, pn.GetID(), "", phoneFromJID(pn.GetID()), "", "", pn.GetPushname(), "")
		}
	}

	// Phone number <-> LID mappings
	for _, mapping := range data.GetPhoneNumberToLidMappings() {
		if mapping.GetLidJID() != "" && mapping.GetPnJID() != "" {
			_ = upsertLIDMapping(s.db, acct, mapping.GetLidJID(), mapping.GetPnJID())
		}
	}

	// Conversations & messages
	for _, conv := range data.GetConversations() {
		rawChatID := conv.GetID()
		if rawChatID == "" {
			continue
		}
		lid := conv.GetLidJID()
		pnJID := conv.GetPnJID()
		if strings.HasSuffix(rawChatID, "@lid") && lid == "" {
			lid = rawChatID
		}
		if lid != "" && pnJID != "" {
			_ = upsertLIDMapping(s.db, acct, lid, pnJID)
		}
		chatID := rawChatID
		if strings.HasSuffix(chatID, "@lid") {
			if pnJID != "" {
				chatID = pnJID
			} else {
				chatID = s.canonicalizeJIDString(acct, chatID)
			}
		}
		syncedChats++

		existing, exists, err := getThread(s.db, acct, chatID)
		if err != nil {
			continue
		}
		var t Thread
		if phase == "on_demand" && exists {
			// Merge ON_DEMAND sync without clobbering existing pin/mute/archive/unread/ephemeral/labels.
			t = existing
			if lid != "" {
				t.LID = lid
			}
			if pnJID != "" {
				t.Phone = phoneFromJID(pnJID)
			}
			if t.Title == "" || t.Title == t.ID {
				if conv.GetName() != "" {
					t.Title = conv.GetName()
				}
			}
			if t.Type == "" {
				t.Type = classifyJIDType(chatID)
			}
		} else {
			t = Thread{
				ID:                chatID,
				LID:               lid,
				Phone:             phoneFromJID(pnJID),
				Title:             conv.GetName(),
				Type:              classifyJIDType(chatID),
				IsPinned:          conv.GetPinned() > 0,
				IsArchived:        conv.GetArchived(),
				IsMuted:           isWhatsAppMuteActive(conv.GetMuteEndTime(), time.Now().Unix()),
				MuteUntil:         int64(conv.GetMuteEndTime()),
				UnreadCount:       int(conv.GetUnreadCount()),
				IsUnread:          conv.GetMarkedAsUnread() || conv.GetUnreadCount() > 0,
				EphemeralSeconds:  int(conv.GetEphemeralExpiration()),
				IsParentCommunity: conv.GetIsParentGroup(),
				LinkedParentID:    conv.GetParentGroupID(),
				IsDefaultSubGroup: conv.GetIsDefaultSubgroup(),
			}
			if exists && len(existing.LabelIDs) > 0 {
				t.LabelIDs = existing.LabelIDs
			}
		}
		if t.LID == "" && strings.HasSuffix(rawChatID, "@lid") {
			t.LID = rawChatID
		}
		if t.Phone == "" {
			t.Phone = phoneFromJID(chatID)
		}
		var latestMsg Message
		for _, hm := range conv.GetMessages() {
			wmi := hm.GetMessage()
			if wmi == nil || wmi.GetKey() == nil || wmi.GetKey().GetID() == "" {
				continue
			}
			ts := int64(wmi.GetMessageTimestamp())
			chatJID, _ := types.ParseJID(chatID)
			senderStr := wmi.GetKey().GetParticipant()
			if senderStr == "" {
				if wmi.GetKey().GetFromMe() {
					senderStr = acct
				} else {
					senderStr = chatID
				}
			}
			senderStr = s.canonicalizeJIDString(acct, senderStr)
			senderJID, _ := types.ParseJID(senderStr)
			info := types.MessageInfo{
				MessageSource: types.MessageSource{
					Chat:     chatJID,
					Sender:   senderJID,
					IsFromMe: wmi.GetKey().GetFromMe(),
					IsGroup:  chatJID.Server == types.GroupServer,
				},
				ID:        wmi.GetKey().GetID(),
				Timestamp: time.Unix(ts, 0),
				PushName:  wmi.GetPushName(),
			}
			m, secret, opts := protoToMessage(info, wmi.GetMessage())
			if m.ID == "" {
				continue
			}
			m.ThreadID = chatID
			m.SenderID = senderStr
			rawBytes, _ := proto.Marshal(wmi.GetMessage())
			_ = upsertMessageRefresh(s.db, acct, m, secret, opts, rawBytes)
			syncedMessages++
			if m.Timestamp >= latestMsg.Timestamp {
				latestMsg = m
			}
		}
		if latestMsg.ID != "" && latestMsg.Timestamp >= t.LastMessageTimestamp {
			t.LastMessageID = latestMsg.ID
			t.LastMessagePreview = messagePreview(latestMsg)
			t.LastMessageTimestamp = latestMsg.Timestamp
			t.LastMessageFromMe = latestMsg.IsOutgoing
		} else if conv.GetConversationTimestamp() > 0 && int64(conv.GetConversationTimestamp()) > t.LastMessageTimestamp {
			t.LastMessageTimestamp = int64(conv.GetConversationTimestamp())
		}
		_ = upsertThread(s.db, acct, t)
	}

	progress := float64(data.GetProgress()) / 100.0
	if progress >= 1.0 || phase == "on_demand" {
		phase = "complete"
	}
	s.mu.Lock()
	s.historySync.Phase = phase
	if progress > 0 {
		s.historySync.Progress = progress
	}
	s.historySync.SyncedChats += syncedChats
	s.historySync.SyncedMessages += syncedMessages
	snapshot := s.historySync
	selfJID := s.jid
	s.mu.Unlock()
	_ = saveSyncState(s.db, snapshot)
	s.revision.Add(1)
	if syncedChats > 0 {
		s.scheduleSelfAndInboxAvatars(acct, selfJID)
	}
}

func (s *runtimeState) handleGroupInfoEvent(evt *events.GroupInfo) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil {
		return
	}
	gid := evt.JID.ToNonAD().String()
	t, _, err := getThread(s.db, acct, gid)
	if err != nil {
		return
	}
	t.ID = gid
	t.Type = "group"
	if evt.Name != nil {
		t.Title = evt.Name.Name
	}
	if evt.Topic != nil {
		t.Topic = evt.Topic.Topic
	}
	if evt.Locked != nil {
		t.IsLocked = evt.Locked.IsLocked
	}
	if evt.Announce != nil {
		t.IsAnnounce = evt.Announce.IsAnnounce
	}
	if evt.Ephemeral != nil {
		if evt.Ephemeral.IsEphemeral {
			t.EphemeralSeconds = int(evt.Ephemeral.DisappearingTimer)
		} else {
			t.EphemeralSeconds = 0
		}
	}
	if evt.MembershipApprovalMode != nil {
		t.IsJoinApproval = evt.MembershipApprovalMode.IsJoinApprovalRequired
	}
	if evt.Link != nil {
		t.LinkedParentID = evt.Link.Group.JID.ToNonAD().String()
	}
	if evt.Unlink != nil {
		t.LinkedParentID = ""
	}
	_ = upsertThread(s.db, acct, t)
	s.revision.Add(1)
}

func (s *runtimeState) handleJoinedGroupEvent(evt *events.JoinedGroup) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil {
		return
	}
	_ = upsertThread(s.db, acct, groupInfoToThread(&evt.GroupInfo))
	s.revision.Add(1)
}

func (s *runtimeState) handleNewsletterJoin(evt *events.NewsletterJoin) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil {
		return
	}
	nl := newsletterMetaToDTO(&evt.NewsletterMetadata)
	_ = upsertNewsletter(s.db, acct, nl)
	_ = upsertThread(s.db, acct, Thread{
		ID:          nl.ID,
		Title:       nl.Name,
		Type:        "newsletter",
		AvatarURL:   nl.PictureURL,
		IsMuted:     nl.Muted,
		MemberCount: nl.SubscriberCount,
		Topic:       nl.Description,
	})
	s.revision.Add(1)
}

func (s *runtimeState) handleNewsletterMute(evt *events.NewsletterMuteChange) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil {
		return
	}
	muted := evt.Mute == types.NewsletterMuteOn
	_, _ = s.db.Exec(`UPDATE whatsapp_newsletters SET muted = ? WHERE account_id = ? AND newsletter_id = ?`, boolToInt(muted), acct, evt.ID.String())
	if t, ok, err := getThread(s.db, acct, evt.ID.String()); err == nil && ok {
		t.IsMuted = muted
		_ = upsertThread(s.db, acct, t)
	}
	s.revision.Add(1)
}

func (s *runtimeState) handleNewsletterLiveUpdate(evt *events.NewsletterLiveUpdate) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil {
		return
	}
	chatID := evt.JID.String()
	for _, nm := range evt.Messages {
		if nm == nil {
			continue
		}
		var msg Message
		var found bool
		if nm.MessageID != "" {
			msg, _, _, _, found, _ = getMessage(s.db, acct, chatID, nm.MessageID)
		}
		if !found && nm.MessageServerID > 0 {
			msg, _, _, _, found, _ = getMessageByServerID(s.db, acct, chatID, int(nm.MessageServerID))
		}
		if found {
			msg.ViewsCount = nm.ViewsCount
			msg.ForwardsCount = nm.ForwardsCount
			if len(nm.ReactionCounts) > 0 {
				msg.ReactionCounts = nm.ReactionCounts
			}
			_ = upsertMessage(s.db, acct, msg, nil, nil, nil)
		}
	}
	s.revision.Add(1)
}

func (s *runtimeState) handleNewsletterMilestone(evt *events.NewsletterMilestone) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil {
		return
	}
	s.revision.Add(1)
}

func (s *runtimeState) handleAppStateContact(evt *events.Contact) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil {
		return
	}
	jid := evt.JID.ToNonAD().String()
	if evt.Action == nil {
		// Contact removed: clear saved address-book names while preserving push/business name.
		_, _ = s.db.Exec(`UPDATE whatsapp_contacts SET full_name = '', first_name = '', updated_at = ? WHERE account_id = ? AND jid = ?`, time.Now().Unix(), acct, jid)
		s.revision.Add(1)
		return
	}
	lid := evt.Action.GetLidJID()
	pn := evt.Action.GetPnJID()
	_ = upsertContact(s.db, acct, jid, lid, phoneFromJID(pn), evt.Action.GetFullName(), evt.Action.GetFirstName(), "", "")
	if lid != "" && pn != "" {
		_ = upsertLIDMapping(s.db, acct, lid, pn)
	}
	canonJID := s.canonicalizeJIDString(acct, jid)
	if t, ok, err := getThread(s.db, acct, canonJID); err == nil && ok && evt.Action.GetFullName() != "" {
		t.Title = evt.Action.GetFullName()
		_ = upsertThread(s.db, acct, t)
	}
	s.revision.Add(1)
}

func (s *runtimeState) handleAppStatePushName(evt *events.PushName) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil {
		return
	}
	jid := evt.JID.ToNonAD().String()
	lid := ""
	if evt.JIDAlt.Server == types.HiddenUserServer {
		lid = evt.JIDAlt.ToNonAD().String()
	}
	_ = upsertContact(s.db, acct, jid, lid, phoneFromJID(jid), "", "", evt.NewPushName, "")
	if lid != "" && evt.JID.Server == types.DefaultUserServer {
		_ = upsertLIDMapping(s.db, acct, lid, jid)
	}
	s.revision.Add(1)
}

func (s *runtimeState) handleAppStatePin(evt *events.Pin) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil || evt.Action == nil {
		return
	}
	jid := s.canonicalizeJIDString(acct, evt.JID.ToNonAD().String())
	t, _, err := getThread(s.db, acct, jid)
	if err != nil {
		return
	}
	t.ID = jid
	t.IsPinned = evt.Action.GetPinned()
	_ = upsertThread(s.db, acct, t)
	s.revision.Add(1)
}

func (s *runtimeState) handleAppStateMute(evt *events.Mute) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil || evt.Action == nil {
		return
	}
	jid := s.canonicalizeJIDString(acct, evt.JID.ToNonAD().String())
	t, _, err := getThread(s.db, acct, jid)
	if err != nil {
		return
	}
	t.ID = jid
	t.IsMuted = evt.Action.GetMuted()
	muteEnd := evt.Action.GetMuteEndTimestamp()
	if muteEnd > 0 {
		// whatsmeow appstate MuteAction.MuteEndTimestamp is in ms; normalize to seconds (preserve -1).
		muteEnd /= 1000
	}
	t.MuteUntil = muteEnd
	_ = upsertThread(s.db, acct, t)
	s.revision.Add(1)
}

func (s *runtimeState) handleAppStateArchive(evt *events.Archive) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil || evt.Action == nil {
		return
	}
	jid := s.canonicalizeJIDString(acct, evt.JID.ToNonAD().String())
	t, _, err := getThread(s.db, acct, jid)
	if err != nil {
		return
	}
	t.ID = jid
	t.IsArchived = evt.Action.GetArchived()
	_ = upsertThread(s.db, acct, t)
	s.revision.Add(1)
}

func (s *runtimeState) handleAppStateMarkRead(evt *events.MarkChatAsRead) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil || evt.Action == nil {
		return
	}
	jid := s.canonicalizeJIDString(acct, evt.JID.ToNonAD().String())
	t, _, err := getThread(s.db, acct, jid)
	if err != nil {
		return
	}
	t.ID = jid
	read := evt.Action.GetRead()
	t.IsUnread = !read
	if read {
		t.UnreadCount = 0
	}
	_ = upsertThread(s.db, acct, t)
	s.revision.Add(1)
}

func (s *runtimeState) handleAppStateStar(evt *events.Star) {
	acct := s.account()
	if acct == "" || s.db == nil || evt == nil || evt.Action == nil {
		return
	}
	chatID := evt.ChatJID.ToNonAD().String()
	if m, secret, opts, raw, ok, _ := getMessage(s.db, acct, chatID, evt.MessageID); ok {
		m.IsStarred = evt.Action.GetStarred()
		_ = upsertMessage(s.db, acct, m, secret, opts, raw)
		s.revision.Add(1)
	}
}

func (s *runtimeState) applyRevoke(acct, threadID, msgID string) {
	if m, secret, opts, raw, ok, _ := getMessage(s.db, acct, threadID, msgID); ok {
		m.IsRevoked = true
		m.Text = ""
		m.MessageType = "revoked"
		_ = upsertMessage(s.db, acct, m, secret, opts, raw)
		s.revision.Add(1)
	}
}

func (s *runtimeState) applyEdit(acct, threadID, msgID, newText string) {
	if m, secret, opts, raw, ok, err := getMessage(s.db, acct, threadID, msgID); err == nil && ok {
		m.Text = newText
		if m.MessageType == "image" || m.MessageType == "video" || m.MessageType == "document" || m.Caption != "" {
			m.Caption = newText
		}
		m.IsEdited = true
		_ = upsertMessage(s.db, acct, m, secret, opts, raw)
		s.revision.Add(1)
	}
}

func (s *runtimeState) applyReaction(acct, threadID, msgID, senderID, emoji string, ts int64) {
	if m, secret, opts, raw, ok, _ := getMessage(s.db, acct, threadID, msgID); ok {
		out := make([]Reaction, 0, len(m.Reactions)+1)
		for _, r := range m.Reactions {
			if r.SenderID != senderID {
				out = append(out, r)
			}
		}
		if emoji != "" {
			if ts == 0 {
				ts = time.Now().Unix()
			}
			out = append(out, Reaction{SenderID: senderID, Emoji: emoji, Timestamp: ts})
		}
		m.Reactions = out
		_ = upsertMessage(s.db, acct, m, secret, opts, raw)
		s.revision.Add(1)
	}
}

func (s *runtimeState) applyKeepInChat(acct, threadID, msgID string, keep bool) {
	if m, secret, opts, raw, ok, _ := getMessage(s.db, acct, threadID, msgID); ok {
		m.IsKept = keep
		_ = upsertMessage(s.db, acct, m, secret, opts, raw)
		s.revision.Add(1)
	}
}

func (s *runtimeState) applyDecodedPollVote(v *PollVoteDecoded) {
	acct := s.account()
	if acct == "" || s.db == nil || v == nil || v.PollMessageID == "" {
		return
	}
	m, secret, opts, raw, ok, _ := getMessage(s.db, acct, v.ThreadID, v.PollMessageID)
	if !ok || m.Poll == nil {
		return
	}
	selected := v.SelectedOptions
	if len(selected) == 0 && len(v.SelectedHashes) > 0 {
		candidates := opts
		if len(candidates) == 0 {
			for _, o := range m.Poll.Options {
				candidates = append(candidates, o.Name)
			}
		}
		for _, h := range v.SelectedHashes {
			for _, name := range candidates {
				sum := sha256.Sum256([]byte(name))
				if bytes.Equal(sum[:], h) {
					selected = append(selected, name)
					break
				}
			}
		}
	}
	// Remove previous vote by voterID, then apply new selections.
	selectedSet := make(map[string]bool, len(selected))
	for _, s := range selected {
		selectedSet[s] = true
	}
	for i := range m.Poll.Options {
		voters := updateStringSet(m.Poll.Options[i].Voters, v.VoterID, selectedSet[m.Poll.Options[i].Name])
		m.Poll.Options[i].Voters = voters
		m.Poll.Options[i].Votes = len(voters)
	}
	_ = upsertMessage(s.db, acct, m, secret, opts, raw)
	s.revision.Add(1)
}

func (s *runtimeState) ensureThreadForMessage(acct string, m Message, pushName, senderLID string) {
	s.ensureThreadForMessageWithUnread(acct, m, pushName, senderLID, true)
}

func (s *runtimeState) ensureThreadForMessageWithUnread(acct string, m Message, pushName, senderLID string, countUnread bool) {
	if m.ThreadID == "" || m.ThreadID == types.StatusBroadcastJID.String() {
		return
	}
	t, exists, err := getThread(s.db, acct, m.ThreadID)
	if err != nil {
		return
	}
	if !exists {
		title := ""
		if !m.IsOutgoing {
			title = pushName
		}
		t = Thread{
			ID:    m.ThreadID,
			LID:   senderLID,
			Phone: phoneFromJID(m.ThreadID),
			Title: title,
			Type:  classifyJIDType(m.ThreadID),
		}
		if t.Title == "" {
			t.Title = m.ThreadID
		}
	}
	if senderLID != "" && t.LID == "" {
		t.LID = senderLID
	}
	if m.Timestamp >= t.LastMessageTimestamp {
		t.LastMessageID = m.ID
		t.LastMessagePreview = messagePreview(m)
		t.LastMessageTimestamp = m.Timestamp
		t.LastMessageFromMe = m.IsOutgoing
	}
	if !m.IsOutgoing && countUnread {
		t.UnreadCount++
		t.IsUnread = true
	}
	_ = upsertThread(s.db, acct, t)
}

func (s *runtimeState) canonicalizeJIDString(acct, rawJID string) string {
	if strings.HasSuffix(rawJID, "@lid") {
		if res, ok := resolveLocalIdentity(s.db, acct, rawJID); ok && res.JID != "" && !strings.HasSuffix(res.JID, "@lid") {
			return res.JID
		}
	}
	return rawJID
}

func (s *runtimeState) canonicalizeMessageParticipants(acct string, src types.MessageSource) (chatID, senderID, chatLID, senderLID string) {
	chatID = src.Chat.ToNonAD().String()
	senderID = src.Sender.ToNonAD().String()

	if src.Sender.Server == types.HiddenUserServer {
		senderLID = senderID
		if src.SenderAlt.Server == types.DefaultUserServer {
			senderID = src.SenderAlt.ToNonAD().String()
		} else {
			senderID = s.canonicalizeJIDString(acct, senderID)
		}
	} else if src.SenderAlt.Server == types.HiddenUserServer {
		senderLID = src.SenderAlt.ToNonAD().String()
	}

	if src.Chat.Server == types.HiddenUserServer {
		chatLID = chatID
		if src.RecipientAlt.Server == types.DefaultUserServer {
			chatID = src.RecipientAlt.ToNonAD().String()
		} else if !src.IsGroup && src.SenderAlt.Server == types.DefaultUserServer && !src.IsFromMe {
			chatID = src.SenderAlt.ToNonAD().String()
		} else {
			chatID = s.canonicalizeJIDString(acct, chatID)
		}
	} else if src.RecipientAlt.Server == types.HiddenUserServer {
		chatLID = src.RecipientAlt.ToNonAD().String()
	}
	return chatID, senderID, chatLID, senderLID
}

func (s *runtimeState) recordSourceLIDMappings(acct string, src types.MessageSource) {
	if src.Sender.Server == types.HiddenUserServer && src.SenderAlt.Server == types.DefaultUserServer {
		_ = upsertLIDMapping(s.db, acct, src.Sender.ToNonAD().String(), src.SenderAlt.ToNonAD().String())
	} else if src.Sender.Server == types.DefaultUserServer && src.SenderAlt.Server == types.HiddenUserServer {
		_ = upsertLIDMapping(s.db, acct, src.SenderAlt.ToNonAD().String(), src.Sender.ToNonAD().String())
	}
	if src.RecipientAlt.Server == types.HiddenUserServer && src.Chat.Server == types.DefaultUserServer {
		_ = upsertLIDMapping(s.db, acct, src.RecipientAlt.ToNonAD().String(), src.Chat.ToNonAD().String())
	} else if src.Chat.Server == types.HiddenUserServer && src.RecipientAlt.Server == types.DefaultUserServer {
		_ = upsertLIDMapping(s.db, acct, src.Chat.ToNonAD().String(), src.RecipientAlt.ToNonAD().String())
	}
}

func unwrapMessage(msg *waE2E.Message) *waE2E.Message {
	if msg == nil {
		return nil
	}
	for i := 0; i < 4 && msg != nil; i++ {
		switch {
		case msg.GetEphemeralMessage().GetMessage() != nil:
			msg = msg.GetEphemeralMessage().GetMessage()
		case msg.GetViewOnceMessage().GetMessage() != nil:
			msg = msg.GetViewOnceMessage().GetMessage()
		case msg.GetViewOnceMessageV2().GetMessage() != nil:
			msg = msg.GetViewOnceMessageV2().GetMessage()
		case msg.GetViewOnceMessageV2Extension().GetMessage() != nil:
			msg = msg.GetViewOnceMessageV2Extension().GetMessage()
		case msg.GetDocumentWithCaptionMessage().GetMessage() != nil:
			msg = msg.GetDocumentWithCaptionMessage().GetMessage()
		case msg.GetEditedMessage().GetMessage() != nil:
			msg = msg.GetEditedMessage().GetMessage()
		default:
			return msg
		}
	}
	return msg
}

func isViewOnceWrapped(msg *waE2E.Message) bool {
	if msg == nil {
		return false
	}
	if msg.GetViewOnceMessage() != nil || msg.GetViewOnceMessageV2() != nil || msg.GetViewOnceMessageV2Extension() != nil {
		return true
	}
	inner := unwrapMessage(msg)
	return inner.GetImageMessage().GetViewOnce() || inner.GetVideoMessage().GetViewOnce() || inner.GetAudioMessage().GetViewOnce()
}

func protoToMessage(info types.MessageInfo, raw *waE2E.Message) (Message, []byte, []string) {
	inner := unwrapMessage(raw)
	if inner == nil {
		return Message{}, nil, nil
	}
	m := Message{
		ID:          info.ID,
		ThreadID:    info.Chat.ToNonAD().String(),
		SenderID:    info.Sender.ToNonAD().String(),
		SenderName:  info.PushName,
		IsOutgoing:  info.IsFromMe,
		Timestamp:   info.Timestamp.Unix(),
		MessageType: "text",
		IsViewOnce:  isViewOnceWrapped(raw),
	}
	if info.Sender.Server == types.HiddenUserServer {
		m.SenderLID = m.SenderID
	} else if info.SenderAlt.Server == types.HiddenUserServer {
		m.SenderLID = info.SenderAlt.ToNonAD().String()
	}
	if m.Timestamp == 0 {
		m.Timestamp = time.Now().Unix()
	}
	var secret []byte
	if raw.GetMessageContextInfo() != nil {
		secret = raw.GetMessageContextInfo().GetMessageSecret()
	}
	if len(secret) == 0 && inner.GetMessageContextInfo() != nil {
		secret = inner.GetMessageContextInfo().GetMessageSecret()
	}

	var pollOpts []string
	switch {
	case inner.Conversation != nil:
		m.Text = inner.GetConversation()
	case inner.ExtendedTextMessage != nil:
		etm := inner.GetExtendedTextMessage()
		m.Text = etm.GetText()
		if ci := etm.GetContextInfo(); ci != nil {
			m.ReplyToID = ci.GetStanzaID()
			m.Mentions = ci.GetMentionedJID()
			m.EphemeralSeconds = int(ci.GetExpiration())
		}
	case inner.ImageMessage != nil:
		img := inner.GetImageMessage()
		m.MessageType = "image"
		m.MediaType = "image"
		m.MimeType = img.GetMimetype()
		m.Caption = img.GetCaption()
		m.Text = img.GetCaption()
		m.MediaSize = int64(img.GetFileLength())
		if ci := img.GetContextInfo(); ci != nil {
			m.ReplyToID = ci.GetStanzaID()
			m.Mentions = ci.GetMentionedJID()
		}
	case inner.PtvMessage != nil:
		vid := inner.GetPtvMessage()
		m.MessageType = "ptv"
		m.MediaType = "video"
		m.IsVideoNote = true
		m.MimeType = vid.GetMimetype()
		m.MediaDuration = int(vid.GetSeconds())
		m.MediaSize = int64(vid.GetFileLength())
	case inner.VideoMessage != nil:
		vid := inner.GetVideoMessage()
		m.MessageType = "video"
		m.MediaType = "video"
		m.MimeType = vid.GetMimetype()
		m.Caption = vid.GetCaption()
		m.Text = vid.GetCaption()
		m.MediaDuration = int(vid.GetSeconds())
		m.MediaSize = int64(vid.GetFileLength())
		if ci := vid.GetContextInfo(); ci != nil {
			m.ReplyToID = ci.GetStanzaID()
		}
	case inner.AudioMessage != nil:
		aud := inner.GetAudioMessage()
		m.MediaType = "audio"
		m.IsVoiceNote = aud.GetPTT()
		if m.IsVoiceNote {
			m.MessageType = "voice"
		} else {
			m.MessageType = "audio"
		}
		m.MimeType = aud.GetMimetype()
		m.MediaDuration = int(aud.GetSeconds())
		m.MediaSize = int64(aud.GetFileLength())
	case inner.DocumentMessage != nil:
		doc := inner.GetDocumentMessage()
		m.MessageType = "document"
		m.MediaType = "document"
		m.MimeType = doc.GetMimetype()
		m.FileName = doc.GetFileName()
		m.Caption = doc.GetCaption()
		m.Text = doc.GetCaption()
		if m.Text == "" {
			m.Text = doc.GetFileName()
		}
		m.MediaSize = int64(doc.GetFileLength())
	case inner.StickerMessage != nil:
		st := inner.GetStickerMessage()
		m.MessageType = "sticker"
		m.MediaType = "sticker"
		m.MimeType = st.GetMimetype()
		m.MediaSize = int64(st.GetFileLength())
	case inner.LocationMessage != nil:
		loc := inner.GetLocationMessage()
		m.MessageType = "location"
		m.Location = &LocationPayload{
			Latitude:  loc.GetDegreesLatitude(),
			Longitude: loc.GetDegreesLongitude(),
			Name:      loc.GetName(),
			Address:   loc.GetAddress(),
			URL:       loc.GetURL(),
			IsLive:    loc.GetIsLive(),
			Comment:   loc.GetComment(),
		}
		m.Text = loc.GetName()
		if m.Text == "" {
			m.Text = fmt.Sprintf("%.5f, %.5f", loc.GetDegreesLatitude(), loc.GetDegreesLongitude())
		}
	case inner.LiveLocationMessage != nil:
		loc := inner.GetLiveLocationMessage()
		m.MessageType = "location"
		m.Location = &LocationPayload{
			Latitude:  loc.GetDegreesLatitude(),
			Longitude: loc.GetDegreesLongitude(),
			IsLive:    true,
			Comment:   loc.GetCaption(),
		}
		m.Text = loc.GetCaption()
	case inner.ContactMessage != nil:
		c := inner.GetContactMessage()
		m.MessageType = "contact"
		m.Contacts = []ContactCardPayload{{DisplayName: c.GetDisplayName(), VCard: c.GetVcard()}}
		m.Text = c.GetDisplayName()
	case inner.ContactsArrayMessage != nil:
		ca := inner.GetContactsArrayMessage()
		m.MessageType = "contact"
		m.Text = ca.GetDisplayName()
		for _, c := range ca.GetContacts() {
			m.Contacts = append(m.Contacts, ContactCardPayload{DisplayName: c.GetDisplayName(), VCard: c.GetVcard()})
		}
	case inner.EventMessage != nil:
		ev := inner.GetEventMessage()
		m.MessageType = "event"
		m.Event = &EventPayload{
			Name:        ev.GetName(),
			Description: ev.GetDescription(),
			StartTime:   ev.GetStartTime(),
			EndTime:     ev.GetEndTime(),
			JoinLink:    ev.GetJoinLink(),
			IsCanceled:  ev.GetIsCanceled(),
		}
		m.Text = ev.GetName()
	case inner.PollCreationMessage != nil || inner.PollCreationMessageV2 != nil || inner.PollCreationMessageV3 != nil:
		pm := inner.GetPollCreationMessage()
		if pm == nil {
			pm = inner.GetPollCreationMessageV2()
		}
		if pm == nil {
			pm = inner.GetPollCreationMessageV3()
		}
		m.MessageType = "poll"
		m.Text = pm.GetName()
		p := &Poll{
			Question:        pm.GetName(),
			SelectableCount: int(pm.GetSelectableOptionsCount()),
		}
		for _, opt := range pm.GetOptions() {
			name := opt.GetOptionName()
			pollOpts = append(pollOpts, name)
			p.Options = append(p.Options, PollOption{Name: name})
		}
		m.Poll = p
	default:
		m.Text = extractMessageText(inner)
	}
	return m, secret, pollOpts
}

func extractMessageText(inner *waE2E.Message) string {
	if inner == nil {
		return ""
	}
	switch {
	case inner.Conversation != nil:
		return inner.GetConversation()
	case inner.ExtendedTextMessage != nil:
		return inner.GetExtendedTextMessage().GetText()
	case inner.ImageMessage != nil:
		return inner.GetImageMessage().GetCaption()
	case inner.VideoMessage != nil:
		return inner.GetVideoMessage().GetCaption()
	case inner.DocumentMessage != nil:
		if c := inner.GetDocumentMessage().GetCaption(); c != "" {
			return c
		}
		return inner.GetDocumentMessage().GetFileName()
	case inner.PollCreationMessage != nil:
		return inner.GetPollCreationMessage().GetName()
	case inner.PollCreationMessageV2 != nil:
		return inner.GetPollCreationMessageV2().GetName()
	case inner.PollCreationMessageV3 != nil:
		return inner.GetPollCreationMessageV3().GetName()
	case inner.EventMessage != nil:
		return inner.GetEventMessage().GetName()
	default:
		return ""
	}
}
