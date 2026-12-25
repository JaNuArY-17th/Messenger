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
	rowsErr := rows.Err()
	if rowsErr != nil {
		return nil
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
		if reactorID != account {
			var msgTs int64
			if s.db.QueryRowContext(ctx, "SELECT ts FROM zalo_messages WHERE account=? AND thread=? AND id=?", account, key, msgID).Scan(&msgTs) == nil && msgTs > 0 {
				s.upsertReadReceipt(ctx, account, key, reactorID, msgTs)
			}
		}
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
