package zalo

import (
	"context"
	"encoding/json"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/amrakk/zcago"
	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/domain"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

func (s *state) inbox(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	rows, err := s.db.QueryContext(r.Context(), `SELECT t.id,t.title,t.avatar,t.snippet,COALESCE((SELECT m.outgoing FROM zalo_messages m WHERE m.account=t.account AND m.thread=t.id AND m.recalled=0 ORDER BY m.ts DESC LIMIT 1),0),CASE WHEN t.is_group=1 AND COALESCE((SELECT m.outgoing FROM zalo_messages m WHERE m.account=t.account AND m.thread=t.id AND m.recalled=0 ORDER BY m.ts DESC LIMIT 1),0)=0 THEN COALESCE((SELECT COALESCE(NULLIF(c.title,''),NULLIF(m.name,''),'') FROM zalo_messages m LEFT JOIN zalo_contacts c ON c.account=m.account AND c.id=m.sender WHERE m.account=t.account AND m.thread=t.id AND m.recalled=0 ORDER BY m.ts DESC LIMIT 1),'') ELSE '' END,COALESCE((SELECT v.attachments FROM zalo_messages m LEFT JOIN zalo_message_media v ON v.account=m.account AND v.thread=m.thread AND v.message=m.id WHERE m.account=t.account AND m.thread=t.id AND m.recalled=0 ORDER BY m.ts DESC, m.id DESC LIMIT 1),''),t.updated,t.unread,t.is_group,coalesce(f.muted,0),coalesce(f.pinned,0),coalesce(a.members,'[]'),coalesce(a.member_count,0),coalesce(p.hidden_local,0),coalesce(p.category,''),coalesce(p.priority,0) FROM zalo_threads t LEFT JOIN zalo_flags f ON t.account=f.account AND t.id=f.id LEFT JOIN zalo_group_avatars a ON a.account=t.account AND a.id=t.id LEFT JOIN zalo_thread_prefs p ON p.account=t.account AND p.id=t.id WHERE t.account=? AND t.updated>0 ORDER BY coalesce(f.pinned,0) DESC,t.updated DESC,t.id`, account)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	result := []thread{}
	for rows.Next() {
		var t thread
		var members, lastMedia string
		if rows.Scan(&t.ID, &t.Title, &t.AvatarURL, &t.Snippet, &t.LastMessageOutgoing, &t.LastSenderName, &lastMedia, &t.UpdatedAt, &t.Unread, &t.IsGroup, &t.Muted, &t.Pinned, &members, &t.MemberCount, &t.HiddenLocal, &t.Category, &t.Priority) != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
		attKind, attName := "", ""
		if lastMedia != "" && lastMedia != "[]" {
			var atts []attachment
			if json.Unmarshal([]byte(lastMedia), &atts) == nil && len(atts) > 0 {
				attKind, attName = atts[0].Kind, atts[0].Title
			}
		}
		snippetInput := t.Snippet
		if strings.HasPrefix(strings.TrimSpace(snippetInput), "{") {
			if title, cards, ok := parseZaloRich(snippetInput); ok && len(cards) > 0 {
				snippetInput = title
				if attKind == "" {
					attKind, attName = cards[0].Kind, cards[0].Title
				}
			}
		}
		if preview, kind, name := domain.InferMessagePreview(snippetInput, attKind, attName); preview != "" {
			t.Snippet = preview
			t.LastMessageKind = kind
			t.LastAttachmentName = name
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
		type pendingStickerLookup struct {
			msgIndex int
			info     stickerInfo
			clearRaw bool
		}
		var pendingStickers []pendingStickerLookup
		out := []message{}
		msgIDs := make([]string, 0, zaloPageSize)
		for rows.Next() {
			var v message
			var media, replyRaw, metaRaw string
			if scanErr := rows.Scan(&v.ID, &v.SenderID, &v.SenderName, &v.SenderAvatarURL, &v.Body, &v.Timestamp, &v.Outgoing, &v.Recalled, &media, &replyRaw, &metaRaw); scanErr != nil {
				return nil, false, scanErr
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
			if !v.Recalled {
				v.Body, v.Mentions = displayEmoticonsWithMentions(v.Body, v.Mentions)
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
					// Defer DB lookup until after rows.Close() to avoid deadlocking on SetMaxOpenConns(1).
					if info, ok := parseZaloSticker(rawContent, tmsg.Content.Other, attParams); ok {
						pendingStickers = append(pendingStickers, pendingStickerLookup{
							msgIndex: len(out),
							info:     info,
							clearRaw: v.Body == "[Sticker]" || v.Body == "[Nhãn dán]" || mobileStickerCodeRe.MatchString(strings.TrimSpace(v.Body)) || strings.HasPrefix(strings.TrimSpace(v.Body), "{"),
						})
					} else if info, ok := parseZaloSticker(v.Body, nil, ""); ok {
						pendingStickers = append(pendingStickers, pendingStickerLookup{
							msgIndex: len(out),
							info:     info,
							clearRaw: true,
						})
					}
				} else if info, ok := parseStrictStickerJSON(v.Body); ok {
					pendingStickers = append(pendingStickers, pendingStickerLookup{
						msgIndex: len(out),
						info:     info,
						clearRaw: true,
					})
				} else if info, ok := parseStrictStickerJSON(rawContent); ok {
					pendingStickers = append(pendingStickers, pendingStickerLookup{
						msgIndex: len(out),
						info:     info,
						clearRaw: v.Body == "[Sticker]" || v.Body == "[Nhãn dán]" || strings.HasPrefix(strings.TrimSpace(v.Body), "{"),
					})
				} else if info, ok := parseStrictStickerMap(tmsg.Content.Other); ok {
					pendingStickers = append(pendingStickers, pendingStickerLookup{
						msgIndex: len(out),
						info:     info,
						clearRaw: v.Body == "[Sticker]" || v.Body == "[Nhãn dán]" || strings.HasPrefix(strings.TrimSpace(v.Body), "{"),
					})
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
		for _, ps := range pendingStickers {
			info := s.enrichStickerInfo(r.Context(), ps.info)
			out[ps.msgIndex].Attachments = append(out[ps.msgIndex].Attachments, stickerAttachment(out[ps.msgIndex].ID, info))
			if ps.clearRaw {
				out[ps.msgIndex].Body = ""
			}
		}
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
	baseCtx := s.ctx
	if baseCtx == nil {
		baseCtx = context.Background()
	}
	go func() {
		seenCtx, cancel := context.WithTimeout(baseCtx, 15*time.Second)
		defer cancel()
		s.sendSeenForThread(seenCtx, account, key)
	}()
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "read"})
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
		placeholders := strings.TrimSuffix(strings.Repeat("?,", len(missing)), ",")
		args := make([]any, 0, len(missing)+1)
		args = append(args, account)
		for _, mid := range missing {
			args = append(args, mid)
		}
		if cRows, qErr := s.db.QueryContext(r.Context(), "SELECT id,title,avatar FROM zalo_contacts WHERE account=? AND id IN ("+placeholders+")", args...); qErr == nil {
			for cRows.Next() {
				var cid, title, avatar string
				if cRows.Scan(&cid, &title, &avatar) == nil {
					entry := byID[cid]
					if title != "" {
						entry.Name = title
					}
					if avatar != "" {
						entry.AvatarURL = avatar
					}
					byID[cid] = entry
				}
			}
			_ = cRows.Close()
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
	aliases, complete := s.getCachedAliases(r.Context(), c, account)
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
func (s *state) getCachedAliases(ctx context.Context, c zcago.API, account string) (map[string]string, bool) {
	s.aliasMu.Lock()
	if s.aliasAccount == account && s.aliasCache != nil && time.Since(s.aliasAt) < 60*time.Second {
		copied := make(map[string]string, len(s.aliasCache))
		for k, v := range s.aliasCache {
			copied[k] = v
		}
		complete := s.aliasComplete
		s.aliasMu.Unlock()
		return copied, complete
	}
	s.aliasMu.Unlock()

	aliases := map[string]string{}
	complete := false
	for page := 1; page <= 100; page++ {
		a, e := c.GetAliasList(ctx, model.OffsetPaginationOptions{Page: page, Count: 100})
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
	s.aliasMu.Lock()
	s.mu.RLock()
	same := s.account == account
	s.mu.RUnlock()
	if same {
		s.aliasAccount = account
		s.aliasCache = aliases
		s.aliasComplete = complete
		s.aliasAt = time.Now()
	}
	s.aliasMu.Unlock()
	return aliases, complete
}
