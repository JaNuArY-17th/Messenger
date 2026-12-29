package zalo

import (
	"context"
	"errors"
	"strings"
	"time"

	"github.com/amrakk/zcago"
	"github.com/amrakk/zcago/listener"
	"github.com/amrakk/zcago/model"
	"github.com/amrakk/zcago/session"
)

func (s *state) syncContacts(ctx context.Context, c zcago.API, account string) {
	_, _ = s.db.ExecContext(ctx, `INSERT INTO zalo_friend_sync(account,completed) VALUES(?,0) ON CONFLICT(account) DO UPDATE SET completed=0`, account)
	_, _ = s.db.ExecContext(ctx, `DELETE FROM zalo_friend_ids WHERE account=?`, account)
	complete := false
	for page := 1; page <= 200 && ctx.Err() == nil; page++ {
		users, err := c.GetAllFriends(ctx, model.OffsetPaginationOptions{Count: 200, Page: page})
		if err != nil || users == nil {
			break
		}
		tx, err := s.db.BeginTx(ctx, nil)
		if err != nil {
			break
		}
		for _, u := range *users {
			if u.UserId != "" {
				_, _ = tx.ExecContext(ctx, `INSERT OR IGNORE INTO zalo_friend_ids(account,user_id) VALUES(?,?)`, account, u.UserId)
				_, _ = tx.ExecContext(ctx, "INSERT OR REPLACE INTO zalo_contacts VALUES(?,?,?,?)", account, u.UserId, display(u), u.Avatar)
				_, _ = tx.ExecContext(ctx, "UPDATE zalo_threads SET title=?,avatar=? WHERE account=? AND id=?", display(u), u.Avatar, account, threadKey(u.UserId, false))
			}
		}
		_ = tx.Commit()
		s.revision.Add(1)
		if len(*users) < 200 {
			complete = true
			break
		}
	}
	if complete && ctx.Err() == nil {
		_, _ = s.db.ExecContext(ctx, `INSERT INTO zalo_friend_sync(account,completed) VALUES(?,1) ON CONFLICT(account) DO UPDATE SET completed=1`, account)
		s.revision.Add(1)
	}
	if groups, err := c.GetAllGroups(ctx); err == nil && groups != nil {
		ids := make([]string, 0, len(groups.GridVerMap))
		for id := range groups.GridVerMap {
			ids = append(ids, id)
		}
		for len(ids) > 0 && ctx.Err() == nil {
			n := min(len(ids), 50)
			info, err := c.GetGroupInfo(ctx, ids[:n]...)
			ids = ids[n:]
			if err != nil || info == nil {
				continue
			}
			for id, g := range info.GridInfoMap {
				avatar := g.FullAvatar
				if avatar == "" {
					avatar = g.Avatar
				}
				s.reconcileGroupThread(ctx, account, id)
				_, _ = s.db.ExecContext(ctx, `INSERT INTO zalo_threads(account,id,title,avatar,is_group) VALUES(?,?,?,?,1)
    ON CONFLICT(account,id) DO UPDATE SET title=excluded.title,avatar=excluded.avatar,is_group=1`, account, threadKey(id, true), g.Name, avatar)
			}
			s.syncGroupAvatars(ctx, c, account, info.GridInfoMap)
			s.revision.Add(1)
		}
	}
	s.syncMuteFlags(ctx, c, account)
}

func (s *state) syncMuteFlags(ctx context.Context, c zcago.API, account string) {
	if s.db == nil || c == nil || account == "" || ctx.Err() != nil {
		return
	}
	res, err := c.GetMute(ctx)
	if err != nil || res == nil {
		return
	}
	nowUnix := time.Now().Unix()
	activeKeys := make(map[string]bool)
	addEntries := func(entries []struct {
		id    string
		group bool
		dur   int
		start int64
		mode  int
	}) {
		for _, e := range entries {
			if e.id == "" || e.mode == 0 {
				continue
			}
			if e.dur > 0 && e.start > 0 && e.start+int64(e.dur) <= nowUnix {
				continue
			}
			activeKeys[threadKey(e.id, e.group)] = true
		}
	}
	_ = addEntries
	for _, e := range res.ChatEntries {
		if e.ID == "" || e.MuteMode == 0 {
			continue
		}
		if e.Duration > 0 && e.StartTime > 0 && e.StartTime+int64(e.Duration) <= nowUnix {
			continue
		}
		activeKeys[threadKey(e.ID, false)] = true
	}
	for _, e := range res.GroupChatEntries {
		if e.ID == "" || e.MuteMode == 0 {
			continue
		}
		if e.Duration > 0 && e.StartTime > 0 && e.StartTime+int64(e.Duration) <= nowUnix {
			continue
		}
		activeKeys[threadKey(e.ID, true)] = true
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return
	}
	defer tx.Rollback()
	if _, err := tx.ExecContext(ctx, `UPDATE zalo_flags SET muted=0 WHERE account=? AND muted=1`, account); err != nil {
		return
	}
	for key := range activeKeys {
		if _, err := tx.ExecContext(ctx, `INSERT INTO zalo_flags(account,id,muted) VALUES(?,?,1) ON CONFLICT(account,id) DO UPDATE SET muted=1`, account, key); err != nil {
			return
		}
	}
	if err := tx.Commit(); err == nil {
		s.revision.Add(1)
	}
}

// reconcileGroupThread promotes a misclassified u-<groupID> thread (e.g. from
// backup imports missing the "g" prefix) to g-<groupID> with is_group=1 when
// Zalo confirms groupID is a group.
func (s *state) reconcileGroupThread(ctx context.Context, account, groupID string) {
	clean := strings.TrimPrefix(strings.TrimPrefix(groupID, "g-"), "g")
	oldKey := threadKey(clean, false)
	newKey := threadKey(clean, true)
	if oldKey == newKey {
		return
	}
	var oldUpdated int64
	var oldSnippet string
	if err := s.db.QueryRowContext(ctx, "SELECT updated, snippet FROM zalo_threads WHERE account=? AND id=?", account, oldKey).Scan(&oldUpdated, &oldSnippet); err != nil {
		return
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return
	}
	defer tx.Rollback()
	_, _ = tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) SELECT account,?,id,sender,name,body,ts,outgoing,recalled FROM zalo_messages WHERE account=? AND thread=?", newKey, account, oldKey)
	_, _ = tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_message_media(account,thread,message,attachments) SELECT account,?,message,attachments FROM zalo_message_media WHERE account=? AND thread=?", newKey, account, oldKey)
	_, _ = tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_message_meta(account,thread,message,data) SELECT account,?,message,data FROM zalo_message_meta WHERE account=? AND thread=?", newKey, account, oldKey)
	_, _ = tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_message_replies(account,thread,message,data) SELECT account,?,message,data FROM zalo_message_replies WHERE account=? AND thread=?", newKey, account, oldKey)
	_, _ = tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_message_reactions(account,thread,message,reactor_id,icon,updated_at) SELECT account,?,message,reactor_id,icon,updated_at FROM zalo_message_reactions WHERE account=? AND thread=?", newKey, account, oldKey)
	_, _ = tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_message_flags(account,thread,message,starred,local_pinned) SELECT account,?,message,starred,local_pinned FROM zalo_message_flags WHERE account=? AND thread=?", newKey, account, oldKey)
	_, _ = tx.ExecContext(ctx, "INSERT INTO zalo_read_receipts(account,thread,contact_id,read_at) SELECT account,?,contact_id,read_at FROM zalo_read_receipts WHERE account=? AND thread=? ON CONFLICT(account,thread,contact_id) DO UPDATE SET read_at=MAX(zalo_read_receipts.read_at,excluded.read_at)", newKey, account, oldKey)
	_, _ = tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_thread_categories(account,thread,category_id) SELECT account,?,category_id FROM zalo_thread_categories WHERE account=? AND thread=?", newKey, account, oldKey)
	_, _ = tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_thread_prefs(account,id,category,priority,wallpaper_json,hidden_local,draft) SELECT account,?,category,priority,wallpaper_json,hidden_local,draft FROM zalo_thread_prefs WHERE account=? AND id=?", newKey, account, oldKey)
	_, _ = tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_flags(account,id,muted,pinned) SELECT account,?,muted,pinned FROM zalo_flags WHERE account=? AND id=?", newKey, account, oldKey)
	var hasFTS int
	if tx.QueryRowContext(ctx, "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='zalo_messages_fts'").Scan(&hasFTS) == nil && hasFTS > 0 {
		_, _ = tx.ExecContext(ctx, "UPDATE zalo_messages_fts SET thread=? WHERE account=? AND thread=?", newKey, account, oldKey)
	}
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_messages WHERE account=? AND thread=?", account, oldKey)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_message_media WHERE account=? AND thread=?", account, oldKey)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_message_meta WHERE account=? AND thread=?", account, oldKey)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_message_replies WHERE account=? AND thread=?", account, oldKey)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_message_reactions WHERE account=? AND thread=?", account, oldKey)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_message_flags WHERE account=? AND thread=?", account, oldKey)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_read_receipts WHERE account=? AND thread=?", account, oldKey)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_thread_categories WHERE account=? AND thread=?", account, oldKey)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_thread_prefs WHERE account=? AND id=?", account, oldKey)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_flags WHERE account=? AND id=?", account, oldKey)
	_, _ = tx.ExecContext(ctx, `INSERT INTO zalo_threads(account,id,title,avatar,snippet,updated,unread,is_group) VALUES(?,?,?,?,?,?,0,1)
 ON CONFLICT(account,id) DO UPDATE SET
  snippet=CASE WHEN excluded.updated>=updated THEN excluded.snippet ELSE snippet END,
  updated=max(updated,excluded.updated),
  is_group=1`, account, newKey, clean, "", oldSnippet, oldUpdated)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_threads WHERE account=? AND id=?", account, oldKey)
	_ = tx.Commit()
}

// Own reconnection here so each attempt has a fresh SDK listener and history
// requests cannot survive a socket generation.
func (s *state) listen(ctx context.Context, c zcago.API, account string) {
	sc, err := c.GetContext()
	if err != nil {
		s.setConnection(ctx, "disconnected")
		return
	}
	mutable, ok := sc.(session.MutableContext)
	if !ok {
		s.setConnection(ctx, "disconnected")
		return
	}
	delay := 5 * time.Second
	endpoint := 0
	for ctx.Err() == nil {
		s.setConnection(ctx, "reconnecting")
		urls := sc.ZPWWebsocket()
		if len(urls) > 0 {
			start := endpoint % len(urls)
			urls = append(append([]string{}, urls[start:]...), urls[:start]...)
			endpoint = (start + 1) % len(urls)
		}
		ln, err := listener.New(mutable, urls)
		if err == nil {
			err = ln.Start(ctx, false)
		}
		if err != nil {
			s.recordListenerError(err)
			select {
			case <-ctx.Done():
				return
			case <-time.After(delay):
			}
			delay = min(delay*2, time.Minute)
			continue
		}
		h := newHistorySync(ctx, ln)
		s.mu.Lock()
		s.listener = ln
		s.history = h
		s.mu.Unlock()
		go h.warm(model.ThreadTypeUser, s.recordHistoryError)
		go h.warm(model.ThreadTypeGroup, s.recordHistoryError)
		errorWindow := time.Now()
		errorCount := 0
		keyTimer := time.NewTimer(25 * time.Second)
		keyDeadline := keyTimer.C
		closed, kicked := false, false
		for !closed {
			select {
			case <-ctx.Done():
				closed = true
			case <-ln.Connected():
				// The cipher key event confirms the socket is ready for history.
			case <-keyDeadline:
				s.recordListenerError(errors.New("cipher key timeout"))
				closed = true
			case <-ln.CipherKey():
				keyTimer.Stop()
				keyDeadline = nil
				h.ready()
				s.setConnection(ctx, "online")
				delay = 5 * time.Second
				s.wakePreload()
			case m := <-ln.Message():
				if m != nil {
					s.recordMessage(account, m, m.Type() == model.ThreadTypeGroup, false, "realtime")
					if key, v, ok := mapMessage(m, m.Type() == model.ThreadTypeGroup, account); ok {
						s.clearTyping(key, v.SenderID)
						go s.hydrateThread(ctx, c, account, key)
					}
				}
			case event := <-ln.SyncEvents():
				s.handlePhoneEvent(account, event)
			case event := <-ln.VoIPEvents():
				s.enqueueVoIPControl(account, event)
			case batch := <-ln.OldMessages():
				group := batch.ThreadType == model.ThreadTypeGroup
				var oldest, oldestID string
				var oldestTime int64
				saveFailed := batch.Invalid
				s.updateCounts("history", func(c *messageCounts) {
					if batch.Invalid {
						c.Rejected++
					}
				})
				for _, m := range batch.Messages {
					if s.recordMessage(account, m, group, true, "history") != nil {
						saveFailed = true
					}
					_, v, ok := mapMessage(m, group, account)
					if ok && (oldest == "" || v.Timestamp < oldestTime || (v.Timestamp == oldestTime && v.ID < oldestID)) {
						cursor := v.ID
						if data, valid := messageData(m); valid && data.ActionID != "" {
							cursor = data.ActionID
						}
						oldest, oldestID, oldestTime = cursor, v.ID, v.Timestamp
					}
				}
				if batch.Cursor != "" {
					oldest = batch.Cursor
				}
				if saveFailed {
					s.recordHistoryError(errors.New("history save failed"))
					h.failedResponse(batch.ThreadType)
				} else {
					s.recordHistoryError(nil)
					h.received(batch.ThreadType, oldest, batch.More)
				}
			case info := <-ln.Closed():
				s.recordClose(info.Code)
				kicked = info.Code == 3000 || info.Code == 3003
				closed = true
			case info := <-ln.Disconnected():
				s.recordClose(info.Code)
				kicked = info.Code == 3000 || info.Code == 3003
				closed = true
			case err := <-ln.Error():
				s.recordListenerError(err)
				if time.Since(errorWindow) > 30*time.Second {
					errorWindow = time.Now()
					errorCount = 0
				}
				errorCount++
				if errorCount >= 20 {
					closed = true
				}
			case rx := <-ln.Reaction():
				s.handleReactionEvent(account, rx)
			case oldRx := <-ln.OldReactions():
				for _, rx := range oldRx.Reactions {
					s.handleReactionEvent(account, rx)
				}
			case ty := <-ln.Typing():
				s.handleTypingEvent(account, ty)
			case delivered := <-ln.DeliveredMessages():
				s.handleDeliveredEvents(ctx, c, account, delivered)
			case seen := <-ln.SeenMessages():
				s.handleSeenEvents(ctx, c, account, seen)
			case u := <-ln.Undo():
				s.handleUndoEvent(account, u)
			case <-ln.UploadAttachment():
			case <-ln.Friend():
			case <-ln.Group():
			}
		}
		s.interruptPhone(h)
		keyTimer.Stop()
		h.stop()
		ln.Stop()
		s.mu.Lock()
		if s.history == h {
			s.history = nil
			s.listener = nil
		}
		s.mu.Unlock()
		if ctx.Err() != nil {
			return
		}
		if kicked {
			s.setConnection(ctx, "disconnected")
			return
		}
		s.setConnection(ctx, "reconnecting")
		select {
		case <-ctx.Done():
			return
		case <-time.After(delay):
		}
		delay = min(delay*2, time.Minute)
	}
}

func (s *state) setConnection(ctx context.Context, status string) {
	s.mu.Lock()
	if ctx.Err() == nil && s.connection != status {
		s.connection = status
		s.revision.Add(1)
	}
	s.mu.Unlock()
}
