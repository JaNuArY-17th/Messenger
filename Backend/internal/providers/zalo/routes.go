package zalo

import (
	"context"
	"encoding/json"
	"net/http"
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
		s.authMu.Lock()
		defer s.authMu.Unlock()
		s.disconnect()
		if _, err := s.db.ExecContext(r.Context(), "DELETE FROM zalo_session"); err != nil {
			http.Error(w, "Could not remove session", 500)
			return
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
	m.HandleFunc("POST /v1/zalo/sync", func(w http.ResponseWriter, r *http.Request) {
		s.triggerSync()
		httpapi.WriteJSON(w, map[string]string{"state": "requested"})
	})
	m.HandleFunc("POST /v1/zalo/flags/{id}", s.flags)
	m.HandleFunc("GET /v1/zalo/revision", func(w http.ResponseWriter, r *http.Request) {
		httpapi.WriteJSON(w, map[string]int64{"revision": s.revision.Load()})
	})
	m.HandleFunc("GET /v1/zalo/inbox", s.inbox)
	m.HandleFunc("GET /v1/zalo/messages/{id}", s.messages)
	m.HandleFunc("GET /v1/zalo/threads/{id}/members", s.members)
	m.HandleFunc("PUT /v1/zalo/threads/{id}/aliases/{contact}", s.members)
	m.HandleFunc("POST /v1/zalo/history/{id}", s.historyPage)
	m.HandleFunc("POST /v1/zalo/send/{id}", s.send)
	m.HandleFunc("POST /v1/zalo/read/{id}", s.read)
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
	rows, err := s.db.QueryContext(r.Context(), `SELECT t.id,t.title,t.avatar,t.snippet,t.updated,t.unread,t.is_group,coalesce(f.muted,0),coalesce(f.pinned,0),coalesce(a.members,'[]') FROM zalo_threads t LEFT JOIN zalo_flags f ON t.account=f.account AND t.id=f.id LEFT JOIN zalo_group_avatars a ON a.account=t.account AND a.id=t.id WHERE t.account=? AND t.updated>0 ORDER BY coalesce(f.pinned,0) DESC,t.updated DESC,t.id`, account)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	result := []thread{}
	for rows.Next() {
		var t thread
		var members string
		if rows.Scan(&t.ID, &t.Title, &t.AvatarURL, &t.Snippet, &t.UpdatedAt, &t.Unread, &t.IsGroup, &t.Muted, &t.Pinned, &members) != nil {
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
		rows, err := s.db.QueryContext(r.Context(), `SELECT m.id,m.sender,m.name,m.body,m.ts,m.outgoing,coalesce(v.attachments,'[]'),coalesce(z.data,'null'),coalesce(meta.data,'null') FROM zalo_messages m LEFT JOIN zalo_message_media v ON v.account=m.account AND v.thread=m.thread AND v.message=m.id LEFT JOIN zalo_message_replies z ON z.account=m.account AND z.thread=m.thread AND z.message=m.id LEFT JOIN zalo_message_meta meta ON meta.account=m.account AND meta.thread=m.thread AND meta.message=m.id WHERE m.account=? AND m.thread=? AND (m.ts<? OR (m.ts=? AND m.id<?)) ORDER BY m.ts DESC,m.id DESC LIMIT ?`, account, key, before, before, beforeID, zaloPageSize+1)
		if err != nil {
			return nil, false, err
		}
		defer rows.Close()
		out := []message{}
		for rows.Next() {
			var v message
			var media, replyRaw, metaRaw string
			if scanErr := rows.Scan(&v.ID, &v.SenderID, &v.SenderName, &v.Body, &v.Timestamp, &v.Outgoing, &media, &replyRaw, &metaRaw); scanErr != nil {
				return nil, false, scanErr
			}
			_ = json.Unmarshal([]byte(media), &v.Attachments)
			_ = json.Unmarshal([]byte(replyRaw), &v.ReplyTo)
			var tmsg model.TGroupMessage
			if metaRaw != "" && metaRaw != "null" && json.Unmarshal([]byte(metaRaw), &tmsg) == nil && len(tmsg.Mentions) > 0 {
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
			out = append(out, v)
		}
		if err := rows.Err(); err != nil {
			return nil, false, err
		}
		more := len(out) > zaloPageSize
		if more {
			out = out[:zaloPageSize]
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
	if _, err := s.db.ExecContext(r.Context(), "UPDATE zalo_threads SET unread=0 WHERE account=? AND id=?", httpapi.AccountID(r.Context()), key); err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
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
		var raw string
		if len(in.ReplyTo) > 128 || s.db.QueryRowContext(r.Context(), "SELECT data FROM zalo_message_meta WHERE account=? AND thread=? AND message=?", account, key, in.ReplyTo).Scan(&raw) != nil {
			http.Error(w, "Reply target unavailable", 409)
			return
		}
		var d model.TMessage
		if json.Unmarshal([]byte(raw), &d) != nil || d.Content.String == nil || d.MsgID == "" || (d.MsgType != "" && d.MsgType != "webchat") {
			http.Error(w, "Only text messages can be quoted", 400)
			return
		}
		quote = &api.SendMessageQuote{MsgID: d.MsgID, CliMsgID: d.CliMsgID, MsgType: "webchat", UIDFrom: d.UIDFrom, Content: d.Content, PropertyExt: d.PropertyExt, TS: d.TS, TTL: d.TTL}
		quoteName = d.DName
		if quoteName == "" {
			quoteName = d.UIDFrom
		}
	}
	// Include the quote target in the idempotency comparison without changing the displayed body.
	res, err := s.db.ExecContext(r.Context(), "INSERT OR IGNORE INTO zalo_sends(account,request_id,thread,body,state,reply_to) VALUES(?,?,?,?,'pending',?)", account, in.RequestID, key, in.Body, in.ReplyTo)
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
			d.Quote = &model.TQuote{OwnerID: quote.UIDFrom, GlobalMsgID: n, FromD: quoteName, Msg: *quote.Content.String}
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
		http.Error(w, "Group unavailable", 502)
		return
	}
	group, exists := info.GridInfoMap[id]
	if !exists {
		http.Error(w, "Members unavailable", 403)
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
	for _, mid := range group.MemberIDs {
		if mid == "" {
			continue
		}
		if _, seen := byID[mid]; !seen {
			missing = append(missing, mid)
			isAdmin := adminSet[mid]
			byID[mid] = memberOut{ContactID: mid, Name: mid, IsAdmin: &isAdmin, IsSelf: mid == account}
		}
	}
	if len(missing) > 0 {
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
			}
			if p.Avatar != "" {
				m.AvatarURL = p.Avatar
			}
			byID[id] = m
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
	rows, err := s.db.QueryContext(r.Context(), "SELECT request_id,thread,body FROM zalo_sends WHERE account=? AND state='uncertain'", httpapi.AccountID(r.Context()))
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	items := []map[string]string{}
	for rows.Next() {
		var id, thread, body string
		if rows.Scan(&id, &thread, &body) != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
		items = append(items, map[string]string{"clientRequestID": id, "threadID": thread, "body": body})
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
