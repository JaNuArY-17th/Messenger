package zalo

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/amrakk/zcago/api"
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
	m.HandleFunc("POST /v1/zalo/stickers/custom/send/{id}", s.sendCustomSticker)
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
