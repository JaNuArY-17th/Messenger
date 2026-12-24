package zalo

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/amrakk/zcago/api"
	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

func decode(w http.ResponseWriter, r *http.Request, v any) bool {
	r.Body = http.MaxBytesReader(w, r.Body, 64*1024)
	if json.NewDecoder(r.Body).Decode(v) != nil {
		http.Error(w, "Invalid request", 400)
		return false
	}
	return true
}
func (s *state) routes(m *http.ServeMux) {
	m.HandleFunc("GET /v1/health", func(w http.ResponseWriter, r *http.Request) {
		httpapi.WriteJSON(w, map[string]any{"status": "ready", "connectionStatus": "ready", "protocolVersion": 1})
	})
	m.HandleFunc("POST /v1/login/qr", s.startQR)
	m.HandleFunc("POST /v1/login/password", s.startPasswordLogin)
	m.HandleFunc("POST /v1/login/cancel", func(w http.ResponseWriter, r *http.Request) {
		s.authMu.Lock()
		defer s.authMu.Unlock()
		s.mu.RLock()
		pending := s.client == nil
		s.mu.RUnlock()
		if pending {
			s.disconnect()
		}
		httpapi.WriteJSON(w, map[string]string{"state": "canceled"})
	})
	m.HandleFunc("GET /v1/login/status", func(w http.ResponseWriter, r *http.Request) { s.loginResult(w) })
	m.HandleFunc("POST /v1/login/restore", s.restore)
	m.HandleFunc("POST /v1/logout", func(w http.ResponseWriter, r *http.Request) {
		var in struct {
			WipeLocalData bool `json:"wipeLocalData"`
		}
		if r.Body != nil && r.ContentLength != 0 {
			_ = json.NewDecoder(http.MaxBytesReader(w, r.Body, 4*1024)).Decode(&in)
		}
		wipe := in.WipeLocalData || r.URL.Query().Get("wipe") == "1"
		s.authMu.Lock()
		defer s.authMu.Unlock()
		s.mu.RLock()
		account := s.account
		if account == "" && s.client != nil {
			account = s.client.GetOwnID()
		}
		s.mu.RUnlock()
		if account == "" && wipe {
			_ = s.db.QueryRowContext(r.Context(), "SELECT account FROM zalo_session WHERE id=1").Scan(&account)
			account = strings.TrimSpace(account)
		}
		if account != "" {
			if _, err := s.db.ExecContext(r.Context(), "UPDATE zalo_assistant_settings SET enabled=0 WHERE account=?", account); err != nil {
				http.Error(w, "Could not disable assistant sharing", 500)
				return
			}
		}
		s.disconnect()
		if account != "" || wipe {
			if _, err := s.db.ExecContext(r.Context(), "DELETE FROM zalo_session"); err != nil {
				http.Error(w, "Could not remove session", 500)
				return
			}
		}
		if wipe {
			if account != "" {
				if err := s.wipeLocalAccountData(r.Context(), account); err != nil {
					http.Error(w, "Could not wipe local Zalo data", 500)
					return
				}
			}
			if root := strings.TrimSpace(s.importMediaRoot); root != "" && filepath.IsAbs(root) && filepath.Base(root) == "ImportedMedia" {
				_ = os.RemoveAll(root)
			}
			s.mu.Lock()
			s.expectedAccount = ""
			s.mu.Unlock()
		}
		httpapi.WriteJSON(w, map[string]string{"state": "logged_out"})
	})
	m.HandleFunc("GET /v1/zalo/status", func(w http.ResponseWriter, r *http.Request) {
		s.mu.RLock()
		defer s.mu.RUnlock()
		httpapi.WriteJSON(w, map[string]any{"state": s.connection, "syncState": s.syncStatus, "phoneSync": s.phoneResult, "listenerErrors": s.listenerErrors.Load(), "diagnostics": s.diagnostics})
	})
	m.HandleFunc("GET /v1/zalo/phone-sync", s.phoneStatus)
	m.HandleFunc("POST /v1/zalo/phone-sync", s.startPhoneSync)
	m.HandleFunc("POST /v1/zalo/phone-sync/cancel", s.cancelPhoneSync)
	m.HandleFunc("GET /v1/zalo/phone-sync/v2/plan", s.syncV2PlanHandler)
	m.HandleFunc("POST /v1/zalo/phone-sync/v2/start", s.syncV2StartHandler)
	m.HandleFunc("GET /v1/zalo/phone-sync/v2/status", s.syncV2StatusHandler)
	m.HandleFunc("POST /v1/zalo/phone-sync/v2/cancel", s.syncV2CancelHandler)
	m.HandleFunc("POST /v1/zalo/sync", func(w http.ResponseWriter, r *http.Request) {
		s.triggerSync()
		httpapi.WriteJSON(w, map[string]string{"state": "requested"})
	})
	m.HandleFunc("POST /v1/zalo/flags/{id}", s.flags)
	m.HandleFunc("GET /v1/zalo/revision", func(w http.ResponseWriter, r *http.Request) {
		httpapi.WriteJSON(w, map[string]int64{"revision": s.revision.Load()})
	})
	m.HandleFunc("GET /v1/zalo/assistant/settings", s.assistantSettings)
	m.HandleFunc("PUT /v1/zalo/assistant/settings", s.assistantSettings)
	m.HandleFunc("GET /v1/zalo/assistant/read", s.assistantRead)
	m.HandleFunc("GET /v1/zalo/inbox", s.inbox)
	m.HandleFunc("GET /v1/zalo/categories", s.categories)
	m.HandleFunc("POST /v1/zalo/categories", s.saveCategory)
	m.HandleFunc("PUT /v1/zalo/categories/{id}", s.saveCategory)
	m.HandleFunc("DELETE /v1/zalo/categories/{id}", s.deleteCategory)
	m.HandleFunc("GET /v1/zalo/threads/{id}/categories", s.threadCategories)
	m.HandleFunc("PUT /v1/zalo/threads/{id}/categories", s.threadCategories)
	m.HandleFunc("GET /v1/zalo/messages/{id}", s.messages)
	m.HandleFunc("GET /v1/zalo/threads/{id}/members", s.members)
	m.HandleFunc("PUT /v1/zalo/threads/{id}/aliases/{contact}", s.members)
	m.HandleFunc("POST /v1/zalo/history/{id}", s.historyPage)
	m.HandleFunc("POST /v1/zalo/send/{id}", s.send)
	m.HandleFunc("POST /v1/zalo/read/{id}", s.read)
	m.HandleFunc("POST /v1/zalo/react/{id}", s.reactMessage)
	m.HandleFunc("POST /v1/zalo/unsend/{id}", s.unsendMessage)
	m.HandleFunc("POST /v1/zalo/delete/{id}", s.deleteMessageForMe)
	m.HandleFunc("POST /v1/zalo/typing/{id}", s.sendTyping)
	m.HandleFunc("POST /v1/zalo/calls/signal", s.callSignal)
	m.HandleFunc("POST /v1/zalo/calls/group-session", s.groupDesktopSession)
	m.HandleFunc("POST /v1/zalo/calls/controls", s.callControlPoll)
	// Phase 3: Media, Stickers, Forward, Contact Cards
	m.HandleFunc("GET /v1/zalo/stickers", s.searchStickers)
	m.HandleFunc("GET /v1/zalo/stickers/packs", s.listStickerPacks)
	m.HandleFunc("GET /v1/zalo/stickers/packs/{id}", s.getStickerPack)
	m.HandleFunc("GET /v1/zalo/stickers/recent", s.recentStickers)
	m.HandleFunc("POST /v1/zalo/stickers/send/{id}", s.sendSticker)
	m.HandleFunc("POST /v1/zalo/card/send/{id}", s.sendCard)
	m.HandleFunc("POST /v1/zalo/forward", s.forwardMessage)
	m.HandleFunc("POST /v1/zalo/upload/{id}", s.uploadAttachment)
	m.HandleFunc("POST /v1/zalo/threads/{id}/photos", s.sendPhoto)
	m.HandleFunc("POST /v1/zalo/threads/{id}/quick-media", s.sendQuickMedia)
	m.HandleFunc("POST /v1/zalo/threads/{id}/contact", s.sendContactCard)
	m.HandleFunc("GET /v1/zalo/threads/{id}/moderation", s.moderation)
	m.HandleFunc("POST /v1/zalo/threads/{id}/moderation", s.moderation)
	m.HandleFunc("POST /v1/zalo/threads/{id}/files", s.sendAttachmentFile)
	m.HandleFunc("GET /v1/zalo/zinstant", s.fetchZinstantSummary)
	m.HandleFunc("GET /v1/zalo/profile/{id}", s.getProfile)
	// Phase 4: Library, FTS5 History Search, Thread Prefs & Message Flags
	m.HandleFunc("GET /v1/zalo/threads/{id}/library", s.threadLibrary)
	m.HandleFunc("GET /v1/zalo/messages/search", s.searchMessages)
	m.HandleFunc("GET /v1/zalo/threads/{id}/prefs", s.getThreadPrefs)
	m.HandleFunc("PUT /v1/zalo/threads/{id}/prefs", s.updateThreadPrefs)
	m.HandleFunc("POST /v1/zalo/threads/{id}/flags/message", s.toggleMessageFlag)
	m.HandleFunc("GET /v1/zalo/threads/{id}/saved", s.savedMessages)
	// Phase 5: Contacts, Friend Requests, Blocklist, Aliases & Groups
	m.HandleFunc("GET /v1/zalo/friends", s.listFriends)
	m.HandleFunc("GET /v1/zalo/lookup-phone", s.lookupPhone)
	m.HandleFunc("GET /v1/zalo/friend-requests", s.friendRequests)
	m.HandleFunc("POST /v1/zalo/friends/{id}/{action}", s.friendAction)
	m.HandleFunc("GET /v1/zalo/blocklist", s.blockedDirectory)
	m.HandleFunc("GET /v1/zalo/group-invitations", s.groupInvitations)
	m.HandleFunc("POST /v1/zalo/group-invitations/{id}/join", s.joinGroupInvitation)
	m.HandleFunc("DELETE /v1/zalo/group-invitations/{id}", s.rejectGroupInvitation)
	m.HandleFunc("GET /v1/zalo/aliases", s.listAliases)
	m.HandleFunc("GET /v1/zalo/groups", s.listGroups)
	m.HandleFunc("POST /v1/zalo/groups", s.createGroup)
	m.HandleFunc("POST /v1/zalo/groups/{id}/members", s.manageGroupMembers)
	m.HandleFunc("PUT /v1/zalo/groups/{id}/name", s.renameGroup)
	m.HandleFunc("POST /v1/zalo/groups/{id}/leave", s.leaveOrDisbandGroup)
	m.HandleFunc("DELETE /v1/zalo/groups/{id}", s.leaveOrDisbandGroup)
	m.HandleFunc("GET /v1/zalo/groups/invites", s.groupInvites)
	m.HandleFunc("POST /v1/zalo/groups/invites/{id}/join", s.joinGroupInvite)
	m.HandleFunc("GET /v1/zalo/groups/{id}/board", s.groupBoard)
	// Phase 6: Polls, Reminders, Quick Messages, Automation & Settings/2FA
	m.HandleFunc("POST /v1/zalo/groups/{id}/polls", s.createPoll)
	m.HandleFunc("GET /v1/zalo/polls/{pollID}", s.getPollDetail)
	m.HandleFunc("POST /v1/zalo/polls/{pollID}/vote", s.votePoll)
	m.HandleFunc("POST /v1/zalo/polls/{pollID}/lock", s.lockPoll)
	m.HandleFunc("GET /v1/zalo/threads/{id}/reminders", s.listReminders)
	m.HandleFunc("POST /v1/zalo/threads/{id}/reminders", s.createReminder)
	m.HandleFunc("DELETE /v1/zalo/threads/{id}/reminders/{reminderID}", s.removeReminder)
	m.HandleFunc("GET /v1/zalo/quick-messages", s.listQuickMessages)
	m.HandleFunc("GET /v1/zalo/quick-replies", s.listLocalQuickReplies)
	m.HandleFunc("PUT /v1/zalo/quick-replies", s.saveLocalQuickReply)
	m.HandleFunc("DELETE /v1/zalo/quick-replies/{id}", s.deleteLocalQuickReply)
	m.HandleFunc("GET /v1/zalo/keyword-replies", s.getKeywordReplies)
	m.HandleFunc("PUT /v1/zalo/keyword-replies", s.saveKeywordReplies)
	m.HandleFunc("GET /v1/zalo/keyword-replies/status", s.keywordReplyStatus)
	m.HandleFunc("GET /v1/zalo/custom-sticker-packs", s.getCustomPacks)
	m.HandleFunc("PUT /v1/zalo/custom-sticker-packs", s.saveCustomPacks)
	m.HandleFunc("GET /v1/zalo/business-auto-replies", s.businessAutoReply)
	m.HandleFunc("PUT /v1/zalo/business-auto-replies", s.businessAutoReply)
	m.HandleFunc("DELETE /v1/zalo/business-auto-replies/{id}", s.businessAutoReply)
	m.HandleFunc("GET /v1/zalo/threads/{id}/local-reminders", s.listLocalReminders)
	m.HandleFunc("GET /v1/zalo/local-reminders", s.listLocalReminders)
	m.HandleFunc("PUT /v1/zalo/local-reminders", s.saveLocalReminder)
	m.HandleFunc("DELETE /v1/zalo/threads/{id}/local-reminders/{reminderID}", s.deleteLocalReminder)
	m.HandleFunc("GET /v1/zalo/keyword-rules", s.listKeywordRules)
	m.HandleFunc("POST /v1/zalo/keyword-rules", s.saveKeywordRule)
	m.HandleFunc("DELETE /v1/zalo/keyword-rules/{ruleID}", s.deleteKeywordRule)
	m.HandleFunc("GET /v1/zalo/scheduled", s.listScheduledMessages)
	m.HandleFunc("POST /v1/zalo/scheduled", s.createScheduledMessage)
	m.HandleFunc("DELETE /v1/zalo/scheduled/{schedID}", s.deleteScheduledMessage)
	m.HandleFunc("GET /v1/zalo/settings", s.getAccountSettings)
	m.HandleFunc("PUT /v1/zalo/settings", s.updateAccountSettings)
	m.HandleFunc("POST /v1/zalo/settings/2fa", s.updateTwoFactor)
	// Phase 7: Backup .zl.zip & Data Storage
	m.HandleFunc("POST /v1/zalo/backup/import", s.startBackupImport)
	m.HandleFunc("POST /v1/zalo/backup/import-legacy", s.startLegacyImport)
	m.HandleFunc("GET /v1/zalo/backup/import", s.currentBackupImport)
	m.HandleFunc("GET /v1/zalo/backup/import/{id}", s.backupImportStatus)
	m.HandleFunc("POST /v1/zalo/backup/import/{id}/cancel", s.cancelBackupImport)
	m.HandleFunc("POST /v1/zalo/data/sqlite-backup", s.sqliteBackup)
	m.HandleFunc("PUT /v1/zalo/data/sqlite-backup", s.sqliteBackup)
	m.HandleFunc("GET /v1/zalo/data/storage", s.dataStorageStats)
	m.HandleFunc("POST /v1/zalo/data/export", s.exportData)
	m.HandleFunc("POST /v1/zalo/threads/{id}/unread", s.setThreadUnread)
	m.HandleFunc("DELETE /v1/zalo/threads/{id}", s.deleteThread)
	m.HandleFunc("GET /v1/zalo/friends/online", s.friendOnlineStatus)
	m.HandleFunc("GET /v1/zalo/groups/{id}/link", s.groupLink)
	m.HandleFunc("POST /v1/zalo/groups/{id}/link", s.groupLink)
	m.HandleFunc("DELETE /v1/zalo/groups/{id}/link", s.groupLink)
	m.HandleFunc("GET /v1/zalo/groups/{id}/pending", s.groupPendingMembers)
	m.HandleFunc("POST /v1/zalo/groups/{id}/notes", s.createGroupNote)
	m.HandleFunc("GET /v1/zalo/search", s.search)
	m.HandleFunc("GET /v1/zalo/outbox", s.outbox)
	m.HandleFunc("POST /v1/zalo/outbox/{id}", s.resolveSend)
}
func (s *state) historyPage(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	_, typ, ok := parseThread(key)
	var in struct {
		Before   int64  `json:"before"`
		BeforeID string `json:"beforeID"`
	}
	if !decode(w, r, &in) {
		return
	}
	if !ok || in.Before < 0 || len(in.BeforeID) > 128 {
		http.Error(w, "Invalid history cursor", 400)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 60*time.Second)
	defer cancel()
	state, err := s.fetchHistory(ctx, httpapi.AccountID(ctx), key, typ, in.Before, in.BeforeID)
	if err != nil {
		state = "unavailable"
	}
	httpapi.WriteJSON(w, map[string]string{"state": state})
}
func (s *state) inbox(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	rows, err := s.db.QueryContext(r.Context(), `SELECT t.id,t.title,t.avatar,t.snippet,COALESCE((SELECT m.outgoing FROM zalo_messages m WHERE m.account=t.account AND m.thread=t.id AND m.recalled=0 ORDER BY m.ts DESC LIMIT 1),0),CASE WHEN t.is_group=1 AND COALESCE((SELECT m.outgoing FROM zalo_messages m WHERE m.account=t.account AND m.thread=t.id AND m.recalled=0 ORDER BY m.ts DESC LIMIT 1),0)=0 THEN COALESCE((SELECT COALESCE(NULLIF(c.title,''),NULLIF(m.name,''),'') FROM zalo_messages m LEFT JOIN zalo_contacts c ON c.account=m.account AND c.id=m.sender WHERE m.account=t.account AND m.thread=t.id AND m.recalled=0 ORDER BY m.ts DESC LIMIT 1),'') ELSE '' END,t.updated,t.unread,t.is_group,coalesce(f.muted,0),coalesce(f.pinned,0),coalesce(a.members,'[]'),coalesce(a.member_count,0),coalesce((SELECT hidden_local FROM zalo_thread_prefs p WHERE p.account=t.account AND p.id=t.id) ,0),coalesce((SELECT category FROM zalo_thread_prefs p WHERE p.account=t.account AND p.id=t.id),''),coalesce((SELECT priority FROM zalo_thread_prefs p WHERE p.account=t.account AND p.id=t.id),0) FROM zalo_threads t LEFT JOIN zalo_flags f ON t.account=f.account AND t.id=f.id LEFT JOIN zalo_group_avatars a ON a.account=t.account AND a.id=t.id WHERE t.account=? AND t.updated>0 ORDER BY coalesce(f.pinned,0) DESC,t.updated DESC,t.id`, account)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	result := []thread{}
	for rows.Next() {
		var t thread
		var members string
		if rows.Scan(&t.ID, &t.Title, &t.AvatarURL, &t.Snippet, &t.LastMessageOutgoing, &t.LastSenderName, &t.UpdatedAt, &t.Unread, &t.IsGroup, &t.Muted, &t.Pinned, &members, &t.MemberCount, &t.HiddenLocal, &t.Category, &t.Priority) != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
		_ = json.Unmarshal([]byte(members), &t.Members)
		result = append(result, t)
	}
	if rows.Err() != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	// Release the single SQLite connection before running fallback queries for unhydrated groups.
	_ = rows.Close()
	if err := hydrateThreadCategories(s.db, account, result); err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	if err := hydrateStrangerFlags(s.db, account, result); err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	for i := range result {
		t := &result[i]
		if !t.IsGroup || t.AvatarURL != "" || len(t.Members) > 0 {
			continue
		}
		var senderCount int
		_ = s.db.QueryRowContext(r.Context(), "SELECT count(DISTINCT sender) FROM zalo_messages WHERE account=? AND thread=? AND sender<>'' AND sender<>'0'", account, t.ID).Scan(&senderCount)
		if senderCount > t.MemberCount {
			t.MemberCount = senderCount
		}
		mRows, mErr := s.db.QueryContext(r.Context(), `SELECT m.sender, COALESCE(NULLIF(c.title,''), NULLIF(m.name,''), m.sender), COALESCE(c.avatar,'')
			FROM (SELECT sender, MAX(name) AS name, MAX(ts) AS last_ts FROM zalo_messages WHERE account=? AND thread=? AND sender<>'' AND sender<>'0' GROUP BY sender ORDER BY last_ts DESC LIMIT 4) m
			LEFT JOIN zalo_contacts c ON c.account=? AND c.id=m.sender`, account, t.ID, account)
		if mErr == nil {
			for mRows.Next() {
				var am avatarMember
				if mRows.Scan(&am.ID, &am.Name, &am.AvatarURL) == nil && am.ID != "" {
					t.Members = append(t.Members, am)
				}
			}
			_ = mRows.Close()
		}
		s.mu.RLock()
		c := s.client
		s.mu.RUnlock()
		if c != nil && c.GetOwnID() == account && s.ctx != nil {
			go s.hydrateThread(s.ctx, c, account, t.ID)
		}
	}
	httpapi.WriteJSON(w, result)
}
func (s *state) messages(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	_, typ, ok := parseThread(key)
	if !ok {
		http.Error(w, "Invalid thread", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	before := int64(9223372036854775807)
	hasBefore := false
	if raw := r.URL.Query().Get("before"); raw != "" {
		n, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || n <= 0 {
			http.Error(w, "Invalid cursor", 400)
			return
		}
		before = n
		hasBefore = true
	}
	// A composite cursor preserves messages sharing a timestamp.
	beforeID := r.URL.Query().Get("beforeID")
	fetchRemote := r.URL.Query().Get("fetchRemote") == "1"

	const zaloPageSize = 60
	queryPage := func() ([]message, bool, error) {
		rows, err := s.db.QueryContext(r.Context(), `SELECT m.id,m.sender,COALESCE(NULLIF(c.title,''),NULLIF(m.name,''),m.sender),COALESCE(c.avatar,''),m.body,m.ts,m.outgoing,m.recalled,coalesce(v.attachments,'[]'),coalesce(z.data,'null'),coalesce(meta.data,'null') FROM zalo_messages m LEFT JOIN zalo_contacts c ON c.account=m.account AND c.id=m.sender LEFT JOIN zalo_message_media v ON v.account=m.account AND v.thread=m.thread AND v.message=m.id LEFT JOIN zalo_message_replies z ON z.account=m.account AND z.thread=m.thread AND z.message=m.id LEFT JOIN zalo_message_meta meta ON meta.account=m.account AND meta.thread=m.thread AND meta.message=m.id WHERE m.account=? AND m.thread=? AND (m.ts<? OR (m.ts=? AND m.id<?)) ORDER BY m.ts DESC,m.id DESC LIMIT ?`, account, key, before, before, beforeID, zaloPageSize+1)
		if err != nil {
			return nil, false, err
		}
		defer rows.Close()
		out := []message{}
		msgIDs := make([]string, 0, zaloPageSize)
		for rows.Next() {
			var v message
			var media, replyRaw, metaRaw string
			if scanErr := rows.Scan(&v.ID, &v.SenderID, &v.SenderName, &v.SenderAvatarURL, &v.Body, &v.Timestamp, &v.Outgoing, &v.Recalled, &media, &replyRaw, &metaRaw); scanErr != nil {
				return nil, false, scanErr
			}
			if !v.Recalled {
				v.Body = displayEmoticons(v.Body)
			}
			_ = json.Unmarshal([]byte(media), &v.Attachments)
			_ = json.Unmarshal([]byte(replyRaw), &v.ReplyTo)
			var tmsg model.TGroupMessage
			if metaRaw != "" && metaRaw != "null" && json.Unmarshal([]byte(metaRaw), &tmsg) == nil {
				v.MsgType = tmsg.MsgType
				if v.MsgType == "group.poll" || strings.Contains(v.MsgType, "poll") {
					rawP := ""
					if tmsg.Content.String != nil {
						rawP = *tmsg.Content.String
					} else if tmsg.Content.Raw != nil {
						rawP = string(tmsg.Content.Raw)
					}
					v.Poll = parseZaloPoll(rawP, tmsg.Content.Other)
				}
				if len(tmsg.Mentions) > 0 {
					for _, tm := range tmsg.Mentions {
						if tm == nil || tm.Len <= 0 || tm.Pos < 0 {
							continue
						}
						kind := "person"
						if tm.Type == model.MentionAll || tm.UID == model.MentionAllUID {
							kind = "everyone"
						}
						v.Mentions = append(v.Mentions, textMention{UserID: tm.UID, Offset: tm.Pos, Length: tm.Len, Type: kind})
					}
				}
			}
			if !v.Recalled && len(v.Attachments) == 0 {
				var rawContent string
				if tmsg.Content.String != nil {
					rawContent = *tmsg.Content.String
				} else if tmsg.Content.Raw != nil {
					rawContent = string(tmsg.Content.Raw)
				}
				if strings.HasPrefix(v.MsgType, "chat.sticker") || mobileStickerCodeRe.MatchString(strings.TrimSpace(v.Body)) {
					attParams := ""
					if tmsg.Content.Attachment != nil {
						attParams = tmsg.Content.Attachment.Params
					}
					if info, ok := parseZaloSticker(rawContent, tmsg.Content.Other, attParams); ok {
						info = s.enrichStickerInfo(r.Context(), info)
						v.Attachments = append(v.Attachments, stickerAttachment(v.ID, info))
						if v.Body == "[Sticker]" || v.Body == "[Nhãn dán]" || mobileStickerCodeRe.MatchString(strings.TrimSpace(v.Body)) || strings.HasPrefix(v.Body, "{") {
							v.Body = ""
						}
					} else if info, ok := parseZaloSticker(v.Body, nil, ""); ok {
						info = s.enrichStickerInfo(r.Context(), info)
						v.Attachments = append(v.Attachments, stickerAttachment(v.ID, info))
						v.Body = ""
					}
				}
			}
			if !v.Recalled && len(v.Attachments) == 0 && typ == model.ThreadTypeGroup && (v.MsgType == "" || v.MsgType == "webchat" || v.MsgType == "chat.system") {
				if isGroupNotice(v.Body, v.SenderID, v.SenderName) {
					v.MsgType = "chat.system"
				}
			}
			msgIDs = append(msgIDs, v.ID)
			out = append(out, v)
		}
		if err := rows.Err(); err != nil {
			return nil, false, err
		}
		rows.Close()
		if err := s.hydrateReplyAttachments(r.Context(), account, key, out); err != nil {
			return nil, false, err
		}
		if rxMap := s.loadMessageReactions(r.Context(), account, key, msgIDs); len(rxMap) > 0 {
			for i := range out {
				if agg, ok := rxMap[out[i].ID]; ok {
					out[i].Reactions = agg
				}
			}
		}
		more := len(out) > zaloPageSize
		if more {
			out = out[:zaloPageSize]
		}
		if receiptsMap := s.loadZaloReadReceiptsForPage(r.Context(), account, key, out); len(receiptsMap) > 0 {
			for i := range out {
				if receipts, ok := receiptsMap[out[i].ID]; ok {
					out[i].ReadReceipts = receipts
				}
			}
		}
		return out, more, nil
	}

	result, more, err := queryPage()
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}

	s.mu.RLock()
	h := s.history
	s.mu.RUnlock()

	historyState := "unavailable"
	if h != nil {
		if h.isExhausted(typ) {
			historyState = "exhausted"
		} else {
			historyState = "more"
		}
	}

	if fetchRemote && len(result) == 0 && historyState == "more" {
		fetchBefore := int64(0)
		if hasBefore {
			fetchBefore = before
		}
		ctx, cancel := context.WithTimeout(r.Context(), 60*time.Second)
		st, fetchErr := s.fetchHistory(ctx, account, key, typ, fetchBefore, beforeID)
		cancel()
		if fetchErr != nil {
			historyState = "unavailable"
		} else {
			historyState = st
			if st == "loaded" {
				result, more, err = queryPage()
				if err != nil {
					http.Error(w, "Database unavailable", 500)
					return
				}
				if h.isExhausted(typ) {
					historyState = "exhausted"
				} else {
					historyState = "more"
				}
			}
		}
	}

	// Proactively warm the next account history batch when local cache runs dry.
	if !more && h != nil && !h.isExhausted(typ) && historyState != "unavailable" {
		_, _ = h.request(h.ctx, typ)
	}

	hasMoreRemote := historyState == "more" || historyState == "loaded"
	httpapi.WriteJSON(w, map[string]any{
		"messages":      result,
		"hasMore":       more,
		"hasMoreRemote": hasMoreRemote,
		"historyState":  historyState,
		"typing":        s.activeTyping(key),
	})
}
func (s *state) search(w http.ResponseWriter, r *http.Request) {
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	if len(q) < 2 || len(q) > 200 {
		httpapi.WriteJSON(w, []any{})
		return
	}
	rows, err := s.db.QueryContext(r.Context(), "SELECT id,title,avatar FROM zalo_contacts WHERE account=? AND (instr(lower(title),lower(?))>0 OR id=?) ORDER BY title LIMIT 50", httpapi.AccountID(r.Context()), q, q)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	result := []map[string]string{}
	for rows.Next() {
		var id, title, avatar string
		if rows.Scan(&id, &title, &avatar) != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
		result = append(result, map[string]string{"userID": id, "title": title, "avatarURL": avatar})
	}
	httpapi.WriteJSON(w, result)
}
func (s *state) read(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	if _, _, ok := parseThread(key); !ok {
		http.Error(w, "Invalid thread", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	if _, err := s.db.ExecContext(r.Context(), "UPDATE zalo_threads SET unread=0 WHERE account=? AND id=?", account, key); err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	go s.sendSeenForThread(context.Background(), account, key)
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "read"})
}
func (s *state) send(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	id, typ, ok := parseThread(key)
	var in struct {
		RequestID string        `json:"requestID"`
		Body      string        `json:"body"`
		ReplyTo   string        `json:"replyTo"`
		Mentions  []textMention `json:"mentions,omitempty"`
	}
	if !decode(w, r, &in) {
		return
	}
	if !ok || in.RequestID == "" || len(in.RequestID) > 128 || strings.TrimSpace(in.Body) == "" || len(in.Body) > 16000 {
		http.Error(w, "Invalid message", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	var quote *api.SendMessageQuote
	var quoteName string
	if in.ReplyTo != "" {
		if len(in.ReplyTo) > 128 {
			http.Error(w, "Reply target unavailable", 409)
			return
		}
		var raw string
		var d model.TMessage
		metaOK := s.db.QueryRowContext(r.Context(), "SELECT data FROM zalo_message_meta WHERE account=? AND thread=? AND message=?", account, key, in.ReplyTo).Scan(&raw) == nil &&
			json.Unmarshal([]byte(raw), &d) == nil && d.MsgID != ""
		if metaOK {
			msgType := d.MsgType
			if msgType == "" {
				msgType = "webchat"
			}
			content := d.Content
			if content.String == nil && content.Attachment == nil {
				fallback := "[Attachment]"
				content.String = &fallback
			}
			quote = &api.SendMessageQuote{MsgID: d.MsgID, CliMsgID: d.CliMsgID, MsgType: msgType, UIDFrom: d.UIDFrom, Content: content, PropertyExt: d.PropertyExt, TS: d.TS, TTL: d.TTL}
			quoteName = d.DName
			if quoteName == "" {
				quoteName = d.UIDFrom
			}
		} else {
			// Synced/imported messages (e.g. phone sync v2, ZLZip, legacy import) may exist only in zalo_messages.
			var sender, name, body string
			var ts int64
			var outgoing int
			if s.db.QueryRowContext(r.Context(), "SELECT sender, name, body, ts, outgoing FROM zalo_messages WHERE account=? AND thread=? AND id=?", account, key, in.ReplyTo).Scan(&sender, &name, &body, &ts, &outgoing) != nil {
				http.Error(w, "Reply target unavailable", 409)
				return
			}
			if sender == "" {
				if outgoing != 0 {
					sender = account
				} else {
					sender = id
				}
			}
			quoteBody := strings.TrimSpace(body)
			if quoteBody == "" {
				quoteBody = "[Attachment]"
			}
			quote = &api.SendMessageQuote{
				MsgID:   in.ReplyTo,
				MsgType: "webchat",
				UIDFrom: sender,
				Content: model.Content{String: &quoteBody},
				TS:      strconv.FormatInt(ts, 10),
			}
			quoteName = name
			if quoteName == "" {
				quoteName = sender
			}
		}
	}
	// Include the quote target in the idempotency comparison without changing the displayed body.
	res, err := s.db.ExecContext(r.Context(), "INSERT OR IGNORE INTO zalo_sends(account,request_id,thread,body,state,reply_to,created_at) VALUES(?,?,?,?,'pending',?,?)", account, in.RequestID, key, in.Body, in.ReplyTo, time.Now().UnixMilli())
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	n, _ := res.RowsAffected()
	if n == 0 {
		var oldKey, body, state, msgID, replyTo string
		if s.db.QueryRowContext(r.Context(), "SELECT thread,body,state,message_id,reply_to FROM zalo_sends WHERE account=? AND request_id=?", account, in.RequestID).Scan(&oldKey, &body, &state, &msgID, &replyTo) != nil || oldKey != key || body != in.Body || replyTo != in.ReplyTo {
			http.Error(w, "Request ID conflict", 409)
			return
		}
		httpapi.WriteJSON(w, map[string]string{"state": state, "messageID": msgID})
		return
	}
	var zaloMentions []model.TMention
	if typ == model.ThreadTypeGroup && len(in.Mentions) > 0 {
		for _, m := range in.Mentions {
			if m.Length <= 0 || m.Offset < 0 {
				continue
			}
			if m.Type == "everyone" {
				zaloMentions = append(zaloMentions, model.TMention{UID: model.MentionAllUID, Pos: m.Offset, Len: m.Length, Type: model.MentionAll})
			} else if m.UserID != "" {
				zaloMentions = append(zaloMentions, model.TMention{UID: m.UserID, Pos: m.Offset, Len: m.Length, Type: model.MentionEach})
			}
		}
	}
	response, sendErr := c.SendMessage(r.Context(), id, typ, api.MessageContent{Msg: in.Body, Quote: quote, Mentions: zaloMentions})
	state, msgID := "uncertain", ""
	if sendErr == nil && response != nil && response.Message != nil && response.Message.MsgID != "" {
		state = "sent"
		msgID = response.Message.MsgID
	}
	_, err = s.db.Exec("UPDATE zalo_sends SET state=?,message_id=? WHERE account=? AND request_id=?", state, msgID, account, in.RequestID)
	if err != nil {
		http.Error(w, "Send confirmation could not be saved", 502)
		return
	}
	if state == "sent" {
		s.mu.RLock()
		name := s.name
		s.mu.RUnlock()
		d := model.TMessage{MsgID: msgID, UIDFrom: account, IDTo: id, DName: name, TS: strconv.FormatInt(time.Now().UnixMilli(), 10), Content: model.Content{String: &in.Body}}
		if quote != nil {
			n, _ := strconv.ParseInt(quote.MsgID, 10, 64)
			quoteSnippet := ""
			if quote.Content.String != nil {
				quoteSnippet = *quote.Content.String
			} else if quote.Content.Attachment != nil {
				quoteSnippet = quote.Content.Attachment.Title
				if quoteSnippet == "" {
					quoteSnippet = "[Attachment]"
				}
			}
			d.Quote = &model.TQuote{OwnerID: quote.UIDFrom, GlobalMsgID: n, FromD: quoteName, Msg: quoteSnippet}
		}
		if typ == model.ThreadTypeGroup {
			gm := model.TGroupMessage{TMessage: d}
			for i := range zaloMentions {
				tm := zaloMentions[i]
				gm.Mentions = append(gm.Mentions, &tm)
			}
			s.saveMessage(account, model.NewGroupMessage(account, gm), true, false)
		} else {
			s.saveMessage(account, model.NewUserMessage(account, d), false, false)
		}
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": state, "messageID": msgID})
}
func (s *state) members(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	id, typ, ok := parseThread(key)
	if !ok || typ != model.ThreadTypeGroup {
		httpapi.WriteJSON(w, []any{})
		return
	}
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	info, err := c.GetGroupInfo(r.Context(), id)
	if err != nil || info == nil {
		s.writeCachedMembersFallback(w, r, account, key)
		return
	}
	group, exists := info.GridInfoMap[id]
	if !exists {
		s.writeCachedMembersFallback(w, r, account, key)
		return
	}
	type memberOut struct {
		CanEdit   bool   `json:"canEditNickname"`
		Partial   bool   `json:"partial"`
		ContactID string `json:"contactID"`
		Name      string `json:"name"`
		Nickname  string `json:"nickname"`
		AvatarURL string `json:"avatarURL"`
		IsAdmin   *bool  `json:"isAdmin,omitempty"`
		IsSelf    bool   `json:"isSelf"`
	}
	adminSet := make(map[string]bool, len(group.AdminIDs)+1)
	if group.CreatorID != "" {
		adminSet[group.CreatorID] = true
	}
	for _, aid := range group.AdminIDs {
		adminSet[aid] = true
	}
	byID := make(map[string]memberOut)
	for _, m := range group.CurrentMembers {
		if m.ID == "" {
			continue
		}
		name := m.ZaloName
		if name == "" {
			name = m.DName
		}
		avatar := m.Avatar
		if avatar == "" {
			avatar = m.Avatar25
		}
		isAdmin := adminSet[m.ID]
		byID[m.ID] = memberOut{
			ContactID: m.ID,
			Name:      name,
			Nickname:  "",
			AvatarURL: avatar,
			IsAdmin:   &isAdmin,
			IsSelf:    m.ID == account,
		}
	}
	missing := make([]string, 0)
	for _, mid := range extractGroupMemberIDs(group) {
		if mid == "" {
			continue
		}
		if existing, seen := byID[mid]; !seen {
			missing = append(missing, mid)
			isAdmin := adminSet[mid]
			byID[mid] = memberOut{ContactID: mid, Name: mid, IsAdmin: &isAdmin, IsSelf: mid == account}
		} else if existing.Name == "" || existing.Name == mid {
			missing = append(missing, mid)
		}
	}
	if s.db != nil && len(missing) > 0 {
		for _, mid := range missing {
			var title, avatar string
			if s.db.QueryRowContext(r.Context(), "SELECT title,avatar FROM zalo_contacts WHERE account=? AND id=?", account, mid).Scan(&title, &avatar) == nil {
				entry := byID[mid]
				if title != "" {
					entry.Name = title
				}
				if avatar != "" {
					entry.AvatarURL = avatar
				}
				byID[mid] = entry
			}
		}
	}
	if r.Method == http.MethodPut {
		uid := r.PathValue("contact")
		if _, ok := byID[uid]; !ok || uid == account || uid == "" {
			http.Error(w, "Invalid member", 400)
			return
		}
		var input struct {
			Alias *string `json:"alias"`
		}
		if !decode(w, r, &input) {
			return
		}
		if input.Alias == nil || strings.ContainsAny(*input.Alias, "\r\n\x00") {
			http.Error(w, "Invalid alias", 400)
			return
		}
		if alias := strings.TrimSpace(*input.Alias); alias == "" {
			_, err = c.RemoveAlias(r.Context(), uid)
		} else {
			_, err = c.UpdateAlias(r.Context(), uid, alias)
		}
		if err != nil {
			http.Error(w, "Alias update failed", 502)
			return
		}
		httpapi.WriteJSON(w, map[string]string{"state": "ok"})
		return
	}
	for len(missing) > 0 {
		n := min(50, len(missing))
		profiles, e := c.GetUserInfo(r.Context(), missing[:n]...)
		missing = missing[n:]
		if e != nil || profiles == nil {
			break
		}
		for id, p := range profiles.ChangedProfiles {
			m, ok := byID[id]
			if !ok {
				continue
			}
			if p.ZaloName != "" {
				m.Name = p.ZaloName
			} else if p.DisplayName != "" {
				m.Name = p.DisplayName
			}
			if p.Avatar != "" {
				m.AvatarURL = p.Avatar
			}
			byID[id] = m
			if s.db != nil && m.Name != "" {
				_, _ = s.db.ExecContext(r.Context(), `INSERT INTO zalo_contacts(account,id,title,avatar) VALUES(?,?,?,?)
					ON CONFLICT(account,id) DO UPDATE SET title=CASE WHEN excluded.title<>'' THEN excluded.title ELSE zalo_contacts.title END, avatar=CASE WHEN excluded.avatar<>'' THEN excluded.avatar ELSE zalo_contacts.avatar END`,
					account, id, m.Name, m.AvatarURL)
			}
		}
	}
	aliases := map[string]string{}
	complete := false
	for page := 1; page <= 100; page++ {
		a, e := c.GetAliasList(r.Context(), model.OffsetPaginationOptions{Page: page, Count: 100})
		if e != nil || a == nil {
			break
		}
		prev := len(aliases)
		for _, v := range a.Items {
			aliases[v.UserID] = v.Alias
		}
		if len(a.Items) < 100 {
			complete = true
			break
		}
		if len(aliases) == prev {
			break
		}
	}
	out := make([]memberOut, 0, len(byID))
	for _, m := range byID {
		if m.Name == "" {
			m.Name = m.ContactID
		}
		m.Nickname = aliases[m.ContactID]
		m.CanEdit = complete && !m.IsSelf
		m.Partial = group.TotalMember > len(byID)
		out = append(out, m)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ContactID < out[j].ContactID })
	httpapi.WriteJSON(w, out)
}
func (s *state) outbox(w http.ResponseWriter, r *http.Request) {
	rows, err := s.db.QueryContext(r.Context(), "SELECT request_id,thread,body,created_at FROM zalo_sends WHERE account=? AND state='uncertain' ORDER BY created_at DESC", httpapi.AccountID(r.Context()))
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	items := []map[string]any{}
	for rows.Next() {
		var id, thread, body string
		var created int64
		if rows.Scan(&id, &thread, &body, &created) != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
		items = append(items, map[string]any{"clientRequestID": id, "threadID": thread, "body": body, "createdAt": created})
	}
	httpapi.WriteJSON(w, items)
}
func (s *state) resolveSend(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Delivered bool `json:"delivered"`
	}
	if !decode(w, r, &in) {
		return
	}
	account := httpapi.AccountID(r.Context())
	id := r.PathValue("id")
	var err error
	if in.Delivered {
		_, err = s.db.ExecContext(r.Context(), "UPDATE zalo_sends SET state='sent' WHERE account=? AND request_id=? AND state='uncertain'", account, id)
	} else {
		_, err = s.db.ExecContext(r.Context(), "DELETE FROM zalo_sends WHERE account=? AND request_id=? AND state='uncertain'", account, id)
	}
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "resolved"})
}

func (s *state) flags(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	id, typ, ok := parseThread(key)
	var in struct {
		Muted  *bool `json:"muted"`
		Pinned *bool `json:"pinned"`
	}
	if !decode(w, r, &in) {
		return
	}
	if !ok || (in.Muted == nil) == (in.Pinned == nil) {
		http.Error(w, "Invalid request", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	var err error
	if in.Muted != nil {
		opt := api.SetMuteOptions{Action: api.MuteActionUnmute}
		if *in.Muted {
			opt = api.SetMuteOptions{Action: api.MuteActionMute, Duration: api.MuteDurationForever}
		}
		_, err = c.SetMute(r.Context(), id, typ, opt)
	} else {
		_, err = c.SetPinChat(r.Context(), []string{id}, typ, *in.Pinned)
	}
	if err != nil {
		http.Error(w, "Zalo could not complete the request", 502)
		return
	}
	accountID := account
	if in.Muted != nil {
		_, err = s.db.ExecContext(r.Context(), "INSERT INTO zalo_flags(account,id,muted) VALUES(?,?,?) ON CONFLICT(account,id) DO UPDATE SET muted=excluded.muted", accountID, key, *in.Muted)
	} else {
		_, err = s.db.ExecContext(r.Context(), "INSERT INTO zalo_flags(account,id,pinned) VALUES(?,?,?) ON CONFLICT(account,id) DO UPDATE SET pinned=excluded.pinned", accountID, key, *in.Pinned)
	}
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "updated"})
}
