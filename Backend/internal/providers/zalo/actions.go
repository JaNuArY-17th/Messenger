package zalo

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/amrakk/zcago/api"
	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

const recalledMessageText = "Tin nhắn đã được thu hồi"

type reactionSummary struct {
	Emoji   string   `json:"emoji"`
	Count   int      `json:"count"`
	Me      bool     `json:"me"`
	UserIDs []string `json:"userIDs,omitempty"`
}

type reactionRow struct {
	ReactorID string
	Icon      string
}

type wireRef struct {
	MsgID    string
	CliMsgID string
	UIDFrom  string
	IDTo     string
	MsgType  string
	TS       int64
	ST       int
	AT       int
	CMD      int
}

// normalizeReactionEmoji maps common Unicode emoji (including picker aliases
// documented in zalolite re-notes/59) to canonical Zalo ReactionIcon codes.
func normalizeReactionEmoji(input string) (model.ReactionIcon, string, bool) {
	s := strings.TrimSpace(strings.ReplaceAll(input, "\ufe0f", ""))
	switch s {
	case "", "none", "remove":
		return model.ReactionNone, "", true
	case "❤", "♥", "♡", "💕", "💖", "💗", "😍", "/-heart":
		return model.ReactionHeart, "❤️", true
	case "👍", "/-strong":
		return model.ReactionLike, "👍", true
	case "😂", "😆", "🤣", "😄", ":>":
		return model.ReactionHaha, "😂", true
	case "😮", "😲", "😯", "😱", ":o":
		return model.ReactionWow, "😮", true
	case "😢", "😭", "😥", "😞", ":-(", ":-((":
		return model.ReactionCry, "😢", true
	case "😡", "😠", "🤬", ":-h":
		return model.ReactionAngry, "😡", true
	case "👎", "/-weak":
		return model.ReactionDislike, "👎", true
	case "😘", "😗", "😙", "😚", ":-*":
		return model.ReactionKiss, "😘", true
	case "🌹", "🥀", "/-rose":
		return model.ReactionRose, "🌹", true
	case "💔", "/-break":
		return model.ReactionBrokenHeart, "💔", true
	case "🙏", "/-thanks", "_()_":
		return model.ReactionPray, "🙏", true
	case "👌", "/-ok":
		return model.ReactionOK, "👌", true
	case "👏", ":handclap":
		return model.ReactionHandclap, "👏", true
	case "🍺", "🍻", "/-beer":
		return model.ReactionBeer, "🍺", true
	case "💩", "/-shit":
		return model.ReactionShit, "💩", true
	case "🎉", "🎂", "/-bd":
		return model.ReactionBirthday, "🎂", true
	case "💣", "/-bome":
		return model.ReactionBomb, "💣", true
	case "😎", "x-)", "b-)":
		return model.ReactionCool, "😎", true
	default:
		if strings.HasPrefix(s, "/-") || strings.HasPrefix(s, ":-") || strings.HasPrefix(s, ";-") {
			icon := model.ReactionIcon(s)
			if icon.TypeCode() >= 0 {
				return icon, reactionIconToEmoji(icon), true
			}
		}
		return "", "", false
	}
}

func reactionIconToEmoji(icon model.ReactionIcon) string {
	switch icon {
	case model.ReactionHeart:
		return "❤️"
	case model.ReactionLike:
		return "👍"
	case model.ReactionHaha:
		return "😂"
	case model.ReactionWow:
		return "😮"
	case model.ReactionCry:
		return "😢"
	case model.ReactionAngry:
		return "😡"
	case model.ReactionDislike:
		return "👎"
	case model.ReactionKiss:
		return "😘"
	case model.ReactionRose:
		return "🌹"
	case model.ReactionBrokenHeart:
		return "💔"
	case model.ReactionPray, model.ReactionThanks:
		return "🙏"
	case model.ReactionOK:
		return "👌"
	case model.ReactionHandclap:
		return "👏"
	case model.ReactionBeer:
		return "🍺"
	case model.ReactionShit:
		return "💩"
	case model.ReactionBirthday:
		return "🎂"
	case model.ReactionBomb:
		return "💣"
	case model.ReactionCool, model.ReactionSunglasses:
		return "😎"
	case model.ReactionNone:
		return ""
	default:
		return string(icon)
	}
}

// aggregateReactions collapses Zalo's own-account sentinel "0" into the active
// account ID and deduplicates reactors so one user is never counted twice
// (zalolite re-notes/75).
func aggregateReactions(account string, rows []reactionRow) []reactionSummary {
	if len(rows) == 0 {
		return nil
	}
	byReactor := make(map[string]string, len(rows))
	for _, r := range rows {
		uid := r.ReactorID
		if uid == "" || uid == "0" {
			uid = account
		}
		if r.Icon == "" || r.Icon == string(model.ReactionNone) {
			delete(byReactor, uid)
			continue
		}
		byReactor[uid] = r.Icon
	}
	if len(byReactor) == 0 {
		return nil
	}
	grouped := make(map[string]*reactionSummary)
	for uid, rawIcon := range byReactor {
		emoji := reactionIconToEmoji(model.ReactionIcon(rawIcon))
		if emoji == "" {
			continue
		}
		entry, ok := grouped[emoji]
		if !ok {
			entry = &reactionSummary{Emoji: emoji}
			grouped[emoji] = entry
		}
		entry.Count++
		entry.UserIDs = append(entry.UserIDs, uid)
		if uid == account {
			entry.Me = true
		}
	}
	out := make([]reactionSummary, 0, len(grouped))
	for _, v := range grouped {
		sort.Strings(v.UserIDs)
		out = append(out, *v)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Count != out[j].Count {
			return out[i].Count > out[j].Count
		}
		return out[i].Emoji < out[j].Emoji
	})
	return out
}

func (s *state) messageWireRef(ctx context.Context, account, key, msgID string) (wireRef, error) {
	var raw string
	err := s.db.QueryRowContext(ctx, "SELECT data FROM zalo_message_meta WHERE account=? AND thread=? AND message=?", account, key, msgID).Scan(&raw)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			var id, sender string
			var ts int64
			if qErr := s.db.QueryRowContext(ctx, "SELECT id, sender, ts FROM zalo_messages WHERE account=? AND thread=? AND id=?", account, key, msgID).Scan(&id, &sender, &ts); qErr == nil && id != "" {
				return wireRef{MsgID: id, CliMsgID: id, UIDFrom: sender, TS: ts}, nil
			}
		}
		return wireRef{}, err
	}
	var gm model.TGroupMessage
	if err := json.Unmarshal([]byte(raw), &gm); err != nil {
		return wireRef{}, err
	}
	ref := wireRef{
		MsgID:    gm.MsgID,
		CliMsgID: gm.CliMsgID,
		UIDFrom:  gm.UIDFrom,
		IDTo:     gm.IDTo,
		MsgType:  gm.MsgType,
		ST:       gm.ST,
		AT:       gm.AT,
		CMD:      gm.CMD,
	}
	if ref.MsgID == "" {
		ref.MsgID = msgID
	}
	if gm.TS != "" {
		if ts, e := strconv.ParseInt(gm.TS, 10, 64); e == nil {
			ref.TS = ts
		}
	}
	return ref, nil
}

func (s *state) loadMessageReactions(ctx context.Context, account, key string, msgIDs []string) map[string][]reactionSummary {
	if len(msgIDs) == 0 {
		return nil
	}
	placeholders := strings.Repeat("?,", len(msgIDs))
	placeholders = placeholders[:len(placeholders)-1]
	args := make([]any, 0, 2+len(msgIDs))
	args = append(args, account, key)
	for _, id := range msgIDs {
		args = append(args, id)
	}
	rows, err := s.db.QueryContext(ctx, "SELECT message, reactor_id, icon FROM zalo_message_reactions WHERE account=? AND thread=? AND message IN ("+placeholders+")", args...)
	if err != nil {
		return nil
	}
	defer rows.Close()
	byMsg := make(map[string][]reactionRow)
	for rows.Next() {
		var msgID, reactorID, icon string
		if rows.Scan(&msgID, &reactorID, &icon) == nil {
			byMsg[msgID] = append(byMsg[msgID], reactionRow{ReactorID: reactorID, Icon: icon})
		}
	}
	out := make(map[string][]reactionSummary, len(byMsg))
	for msgID, rr := range byMsg {
		if agg := aggregateReactions(account, rr); len(agg) > 0 {
			out[msgID] = agg
		}
	}
	return out
}

func (s *state) saveReaction(ctx context.Context, account, key, msgID, reactorID string, icon model.ReactionIcon) error {
	if msgID == "" {
		return nil
	}
	if reactorID == "" || reactorID == "0" {
		reactorID = account
	}
	if icon == model.ReactionNone || icon == "" {
		_, err := s.db.ExecContext(ctx, "DELETE FROM zalo_message_reactions WHERE account=? AND thread=? AND message=? AND reactor_id=?", account, key, msgID, reactorID)
		if err == nil {
			s.revision.Add(1)
		}
		return err
	}
	_, err := s.db.ExecContext(ctx, `INSERT INTO zalo_message_reactions(account,thread,message,reactor_id,icon,updated_at) VALUES(?,?,?,?,?,?)
 ON CONFLICT(account,thread,message,reactor_id) DO UPDATE SET icon=excluded.icon, updated_at=excluded.updated_at`,
		account, key, msgID, reactorID, string(icon), time.Now().UnixMilli())
	if err == nil {
		s.revision.Add(1)
	}
	return err
}

func (s *state) reactMessage(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	threadID, typ, ok := parseThread(key)
	var in struct {
		MessageID string `json:"messageID"`
		Emoji     string `json:"emoji"`
	}
	if !decode(w, r, &in) {
		return
	}
	if !ok || in.MessageID == "" || len(in.MessageID) > 128 {
		http.Error(w, "Invalid request", 400)
		return
	}
	icon, emoji, valid := normalizeReactionEmoji(in.Emoji)
	if !valid {
		http.Error(w, "Unsupported reaction", 400)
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
	ref, err := s.messageWireRef(r.Context(), account, key, in.MessageID)
	if err != nil {
		http.Error(w, "Message metadata unavailable", 409)
		return
	}
	// Always prefer the stored cliMsgId over timestamp (zalolite re-notes/75).
	cliID := ref.CliMsgID
	if cliID == "" {
		cliID = strconv.FormatInt(ref.TS, 10)
	}
	if icon == model.ReactionNone {
		sc, ctxErr := c.GetContext()
		if ctxErr != nil {
			http.Error(w, "Not signed in", 401)
			return
		}
		gMsgID, _ := strconv.ParseInt(ref.MsgID, 10, 64)
		cMsgID, _ := strconv.ParseInt(cliID, 10, 64)
		msgJSON, _ := json.Marshal(map[string]any{
			"rMsg": []map[string]any{{
				"gMsgID":  gMsgID,
				"cMsgID":  cMsgID,
				"msgType": 1,
			}},
			"rIcon":  "",
			"rType":  -1,
			"source": model.DefaultReactionSource,
		})
		payload := map[string]any{
			"react_list": []map[string]any{{
				"message":  string(msgJSON),
				"clientId": time.Now().UnixMilli(),
			}},
		}
		path := "/api/message/reaction"
		if typ == model.ThreadTypeGroup {
			path = "/api/group/reaction"
			payload["grid"] = threadID
			payload["imei"] = sc.IMEI()
		} else {
			payload["toid"] = threadID
		}
		if _, err := servicePostRequest(r.Context(), sc, "reaction", path, payload); err != nil {
			http.Error(w, "Reaction failed", 502)
			return
		}
	} else {
		data := model.NewReactionData(icon)
		dest := api.AddReactionDestination{
			ThreadID: threadID,
			Type:     typ,
			Data:     api.AddReactionData{MsgID: ref.MsgID, CliMsgID: cliID},
		}
		if _, err := c.AddReaction(r.Context(), dest, data); err != nil {
			http.Error(w, "Reaction failed", 502)
			return
		}
	}
	_ = s.saveReaction(r.Context(), account, key, in.MessageID, account, icon)
	httpapi.WriteJSON(w, map[string]any{"state": "ok", "emoji": emoji})
}

func (s *state) markMessageRecalled(ctx context.Context, account, key, msgID string) error {
	if msgID == "" {
		return nil
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	res, err := tx.ExecContext(ctx, "UPDATE zalo_messages SET body=?, recalled=1 WHERE account=? AND thread=? AND id=?", recalledMessageText, account, key, msgID)
	if err != nil {
		return err
	}
	n, _ := res.RowsAffected()
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_rich_source WHERE account=? AND thread=? AND id=?", account, key, msgID)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_messages_fts WHERE account=? AND thread=? AND id=?", account, key, msgID)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_message_media WHERE account=? AND thread=? AND message=?", account, key, msgID)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_message_replies WHERE account=? AND thread=? AND message=?", account, key, msgID)
	_, _ = tx.ExecContext(ctx, "DELETE FROM zalo_message_reactions WHERE account=? AND thread=? AND message=?", account, key, msgID)
	// Update thread snippet if the recalled message is the latest one.
	var latestID string
	if tx.QueryRowContext(ctx, "SELECT id FROM zalo_messages WHERE account=? AND thread=? ORDER BY ts DESC, id DESC LIMIT 1", account, key).Scan(&latestID) == nil && latestID == msgID {
		_, _ = tx.ExecContext(ctx, "UPDATE zalo_threads SET snippet=? WHERE account=? AND id=?", recalledMessageText, account, key)
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	if n > 0 {
		s.revision.Add(1)
	}
	return nil
}

func (s *state) unsendMessage(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	threadID, typ, ok := parseThread(key)
	var in struct {
		MessageID string `json:"messageID"`
	}
	if !decode(w, r, &in) {
		return
	}
	if !ok || in.MessageID == "" || len(in.MessageID) > 128 {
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
	ref, err := s.messageWireRef(r.Context(), account, key, in.MessageID)
	if err != nil {
		http.Error(w, "Message metadata unavailable", 409)
		return
	}
	cliID := ref.CliMsgID
	if cliID == "" {
		cliID = ref.MsgID
	}
	if _, err := c.UndoMessage(r.Context(), threadID, typ, api.UndoMessageData{MsgID: ref.MsgID, CliMsgID: cliID}); err != nil {
		http.Error(w, "Recall failed", 502)
		return
	}
	if err := s.markMessageRecalled(r.Context(), account, key, in.MessageID); err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	httpapi.WriteJSON(w, map[string]string{"state": "recalled"})
}

func (s *state) deleteMessageForMe(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	threadID, typ, ok := parseThread(key)
	var in struct {
		MessageID string `json:"messageID"`
	}
	if !decode(w, r, &in) {
		return
	}
	if !ok || in.MessageID == "" || len(in.MessageID) > 128 {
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
	ref, err := s.messageWireRef(r.Context(), account, key, in.MessageID)
	if err != nil {
		http.Error(w, "Message metadata unavailable", 409)
		return
	}
	cliID := ref.CliMsgID
	if cliID == "" {
		cliID = ref.MsgID
	}
	uidFrom := ref.UIDFrom
	if uidFrom == "" {
		uidFrom = account
	}
	dest := api.DeleteMessageDestination{
		ThreadID: threadID,
		Type:     typ,
		Data:     api.DeleteMessageData{MsgID: ref.MsgID, CliMsgID: cliID, UIDFrom: uidFrom},
	}
	if _, err := c.DeleteMessage(r.Context(), dest, true); err != nil {
		http.Error(w, "Delete failed", 502)
		return
	}
	tx, err := s.db.BeginTx(r.Context(), nil)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer tx.Rollback()
	_, _ = tx.ExecContext(r.Context(), "DELETE FROM zalo_messages WHERE account=? AND thread=? AND id=?", account, key, in.MessageID)
	_, _ = tx.ExecContext(r.Context(), "DELETE FROM zalo_rich_source WHERE account=? AND thread=? AND id=?", account, key, in.MessageID)
	_, _ = tx.ExecContext(r.Context(), "DELETE FROM zalo_messages_fts WHERE account=? AND thread=? AND id=?", account, key, in.MessageID)
	_, _ = tx.ExecContext(r.Context(), "DELETE FROM zalo_message_meta WHERE account=? AND thread=? AND message=?", account, key, in.MessageID)
	_, _ = tx.ExecContext(r.Context(), "DELETE FROM zalo_message_media WHERE account=? AND thread=? AND message=?", account, key, in.MessageID)
	_, _ = tx.ExecContext(r.Context(), "DELETE FROM zalo_message_replies WHERE account=? AND thread=? AND message=?", account, key, in.MessageID)
	_, _ = tx.ExecContext(r.Context(), "DELETE FROM zalo_message_reactions WHERE account=? AND thread=? AND message=?", account, key, in.MessageID)
	var body string
	var ts int64
	if err := tx.QueryRowContext(r.Context(), "SELECT body, ts FROM zalo_messages WHERE account=? AND thread=? ORDER BY ts DESC, id DESC LIMIT 1", account, key).Scan(&body, &ts); err == nil {
		if body == "" {
			body = "Attachment"
		}
		_, _ = tx.ExecContext(r.Context(), "UPDATE zalo_threads SET snippet=?, updated=? WHERE account=? AND id=?", body, ts, account, key)
	} else if errors.Is(err, sql.ErrNoRows) {
		_, _ = tx.ExecContext(r.Context(), "UPDATE zalo_threads SET snippet='' WHERE account=? AND id=?", account, key)
	}
	if err := tx.Commit(); err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "deleted"})
}

func (s *state) sendTyping(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	threadID, typ, ok := parseThread(key)
	if !ok {
		http.Error(w, "Invalid thread", 400)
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
	_, err := c.SendTypingEvent(r.Context(), threadID, typ, model.DestTypeUser)
	if err != nil {
		http.Error(w, "Typing event failed", 502)
		return
	}
	httpapi.WriteJSON(w, map[string]string{"state": "sent"})
}

// buildSeenOutboundMessages constructs the Zalo PC seenv2 payload from the
// newest incoming messages in a thread (max 50, skipping outgoing rows;
// zalolite re-notes/83).
func (s *state) sendSeenForThread(ctx context.Context, account, key string) {
	id, typ, ok := parseThread(key)
	if !ok {
		return
	}
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		return
	}
	rows, err := s.db.QueryContext(ctx, `SELECT m.id, coalesce(meta.data,'') FROM zalo_messages m LEFT JOIN zalo_message_meta meta ON meta.account=m.account AND meta.thread=m.thread AND meta.message=m.id WHERE m.account=? AND m.thread=? AND m.outgoing=0 ORDER BY m.ts DESC, m.id DESC LIMIT 50`, account, key)
	if err != nil {
		return
	}
	defer rows.Close()
	outbound := make([]model.OutboundMessage, 0, 16)
	for rows.Next() {
		var msgID, raw string
		if rows.Scan(&msgID, &raw) != nil {
			continue
		}
		var gm model.TGroupMessage
		if raw != "" {
			_ = json.Unmarshal([]byte(raw), &gm)
		}
		if gm.MsgID == "" {
			gm.MsgID = msgID
		}
		if gm.CliMsgID == "" {
			gm.CliMsgID = gm.MsgID
		}
		uidFrom := gm.UIDFrom
		if uidFrom == "" {
			uidFrom = id
		}
		idTo := gm.IDTo
		if typ == model.ThreadTypeGroup {
			idTo = id
		} else if idTo == "" {
			idTo = account
		}
		mt := gm.MsgType
		if mt == "" {
			mt = "webchat"
		}
		var ts int64
		if gm.TS != "" {
			ts, _ = strconv.ParseInt(gm.TS, 10, 64)
		}
		outbound = append(outbound, model.OutboundMessage{
			MsgType:  mt,
			UIDFrom:  uidFrom,
			IDTo:     idTo,
			CliMsgID: gm.CliMsgID,
			MsgID:    gm.MsgID,
			TS:       ts,
			ST:       gm.ST,
			AT:       gm.AT,
			CMD:      gm.CMD,
		})
	}
	if len(outbound) == 0 {
		return
	}
	seenCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	_, _ = c.SendSeenEvent(seenCtx, outbound, typ)
}

const typingTTL = 6 * time.Second

func (s *state) recordTyping(threadKey, uid string) {
	if threadKey == "" || uid == "" {
		return
	}
	now := time.Now()
	s.mu.Lock()
	if s.typing == nil {
		s.typing = make(map[string]map[string]time.Time)
	}
	if s.typing[threadKey] == nil {
		s.typing[threadKey] = make(map[string]time.Time)
	}
	s.typing[threadKey][uid] = now.Add(typingTTL)
	s.mu.Unlock()
	s.revision.Add(1)
}

func (s *state) clearTyping(threadKey, uid string) {
	s.mu.Lock()
	if m, ok := s.typing[threadKey]; ok {
		delete(m, uid)
		if len(m) == 0 {
			delete(s.typing, threadKey)
		}
	}
	s.mu.Unlock()
}

func (s *state) activeTyping(threadKey string) []string {
	now := time.Now()
	s.mu.Lock()
	defer s.mu.Unlock()
	m := s.typing[threadKey]
	if len(m) == 0 {
		return nil
	}
	out := make([]string, 0, len(m))
	for uid, exp := range m {
		if now.After(exp) {
			delete(m, uid)
			continue
		}
		out = append(out, uid)
	}
	if len(m) == 0 {
		delete(s.typing, threadKey)
	}
	sort.Strings(out)
	return out
}

func (s *state) handleReactionEvent(account string, rx model.Reaction) {
	group := rx.Type == model.ThreadTypeGroup
	key := threadKey(strings.TrimPrefix(strings.TrimPrefix(rx.ThreadID, "g-"), "g"), group)
	if _, _, ok := parseThread(key); !ok {
		return
	}
	reactor := rx.Data.UIDFrom
	if reactor == "" || reactor == "0" || rx.IsSelf {
		reactor = account
	}
	icon := rx.Data.Content.RIcon
	if len(rx.Data.Content.RMsg) == 0 {
		if rx.Data.MsgID != "" {
			_ = s.saveReaction(s.ctx, account, key, rx.Data.MsgID, reactor, icon)
		}
		return
	}
	for _, ref := range rx.Data.Content.RMsg {
		if ref.GMsgID <= 0 {
			continue
		}
		_ = s.saveReaction(s.ctx, account, key, strconv.Itoa(ref.GMsgID), reactor, icon)
	}
}

func (s *state) handleTypingEvent(account string, t model.Typing) {
	if t == nil || t.IsSelf() {
		return
	}
	switch v := t.(type) {
	case model.UserTyping:
		if v.Data.UID == "" || v.Data.UID == account {
			return
		}
		s.recordTyping(threadKey(v.Data.UID, false), v.Data.UID)
	case model.GroupTyping:
		if v.Data.GID == "" || v.Data.UID == "" || v.Data.UID == account {
			return
		}
		s.recordTyping(threadKey(strings.TrimPrefix(strings.TrimPrefix(v.Data.GID, "g-"), "g"), true), v.Data.UID)
	}
}

func (s *state) handleUndoEvent(account string, u model.Undo) {
	key := threadKey(strings.TrimPrefix(strings.TrimPrefix(u.ThreadID, "g-"), "g"), u.IsGroup)
	if _, _, ok := parseThread(key); !ok {
		return
	}
	msgID := u.Data.MsgID
	if u.Data.Content.GlobalMsgID > 0 {
		msgID = strconv.FormatInt(u.Data.Content.GlobalMsgID, 10)
	}
	if msgID == "" {
		return
	}
	_ = s.markMessageRecalled(s.ctx, account, key, msgID)
}
