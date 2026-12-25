package zalo

import (
	"context"
	"encoding/json"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/amrakk/zcago"
	"github.com/amrakk/zcago/model"
)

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


func normalizeTimestampMs(ts int64) int64 {
	if ts > 0 && ts < 100000000000 {
		return ts * 1000
	}
	return ts
}

func (s *state) resolveReadTimestamp(ctx context.Context, account, key, realMsgID, msgID string, fallbackTs int64) int64 {
	if s.db != nil && account != "" && key != "" {
		candidates := make([]string, 0, 2)
		if realMsgID != "" {
			candidates = append(candidates, realMsgID)
		}
		if msgID != "" && msgID != realMsgID {
			candidates = append(candidates, msgID)
		}
		for _, id := range candidates {
			var ts int64
			if s.db.QueryRowContext(ctx, "SELECT ts FROM zalo_messages WHERE account=? AND thread=? AND id=?", account, key, id).Scan(&ts) == nil && ts > 0 {
				return ts
			}
		}
	}
	if fallbackTs > 0 {
		return normalizeTimestampMs(fallbackTs)
	}
	return time.Now().UnixMilli()
}

func (s *state) upsertReadReceipt(ctx context.Context, account, key, contactID string, readAt int64) bool {
	if s.db == nil || account == "" || key == "" || contactID == "" || contactID == "0" || contactID == account || readAt <= 0 {
		return false
	}
	res, err := s.db.ExecContext(ctx, `INSERT INTO zalo_read_receipts(account,thread,contact_id,read_at) VALUES(?,?,?,?)
 ON CONFLICT(account,thread,contact_id) DO UPDATE SET read_at=excluded.read_at WHERE excluded.read_at>zalo_read_receipts.read_at`,
		account, key, contactID, readAt)
	if err != nil {
		return false
	}
	n, _ := res.RowsAffected()
	return n > 0
}

func (s *state) ensureContactsCached(ctx context.Context, c zcago.API, account string, userIDs []string) {
	if s.db == nil || c == nil || account == "" || len(userIDs) == 0 {
		return
	}
	unique := make([]string, 0, len(userIDs))
	seen := make(map[string]struct{}, len(userIDs))
	for _, uid := range userIDs {
		if uid == "" || uid == "0" || uid == account {
			continue
		}
		if _, ok := seen[uid]; ok {
			continue
		}
		seen[uid] = struct{}{}
		unique = append(unique, uid)
	}
	if len(unique) == 0 {
		return
	}
	hasAvatar := make(map[string]bool, len(unique))
	placeholders := strings.TrimSuffix(strings.Repeat("?,", len(unique)), ",")
	args := make([]any, 0, len(unique)+1)
	args = append(args, account)
	for _, uid := range unique {
		args = append(args, uid)
	}
	if rows, err := s.db.QueryContext(ctx, "SELECT id, avatar FROM zalo_contacts WHERE account=? AND id IN ("+placeholders+")", args...); err == nil {
		for rows.Next() {
			var id, avatar string
			if rows.Scan(&id, &avatar) == nil && avatar != "" {
				hasAvatar[id] = true
			}
		}
		_ = rows.Close()
	}
	missing := make([]string, 0, len(unique))
	for _, uid := range unique {
		if !hasAvatar[uid] {
			missing = append(missing, uid)
		}
	}
	if len(missing) == 0 {
		return
	}
	go func() {
		fetchCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
		defer cancel()
		updated := false
		for len(missing) > 0 {
			n := min(50, len(missing))
			profiles, err := c.GetUserInfo(fetchCtx, missing[:n]...)
			missing = missing[n:]
			if err != nil || profiles == nil {
				break
			}
			for id, p := range profiles.ChangedProfiles {
				name := p.ZaloName
				if name == "" {
					name = p.DisplayName
				}
				if name == "" && p.Avatar == "" {
					continue
				}
				_, execErr := s.db.ExecContext(fetchCtx, `INSERT INTO zalo_contacts(account,id,title,avatar) VALUES(?,?,?,?)
 ON CONFLICT(account,id) DO UPDATE SET title=CASE WHEN excluded.title<>'' THEN excluded.title ELSE zalo_contacts.title END, avatar=CASE WHEN excluded.avatar<>'' THEN excluded.avatar ELSE zalo_contacts.avatar END`,
					account, id, name, p.Avatar)
				if execErr == nil {
					updated = true
				}
			}
		}
		if updated {
			s.revision.Add(1)
		}
	}()
}

func (s *state) handleSeenEvents(ctx context.Context, c zcago.API, account string, seenMsgs []model.SeenMessage) {
	if len(seenMsgs) == 0 || s.db == nil {
		return
	}
	changed := false
	var contactIDs []string
	for _, seen := range seenMsgs {
		if seen == nil || seen.IsSelf() {
			continue
		}
		switch v := seen.(type) {
		case model.UserSeenMessage:
			if v.Data.IDTo == "" || v.Data.IDTo == account {
				continue
			}
			key := threadKey(v.Data.IDTo, false)
			readAt := s.resolveReadTimestamp(ctx, account, key, v.Data.RealMsgID, v.Data.MsgID, 0)
			if s.upsertReadReceipt(ctx, account, key, v.Data.IDTo, readAt) {
				changed = true
			}
			contactIDs = append(contactIDs, v.Data.IDTo)
		case model.GroupSeenMessage:
			gid := strings.TrimPrefix(strings.TrimPrefix(v.Data.GroupID, "g-"), "g")
			if gid == "" {
				continue
			}
			key := threadKey(gid, true)
			readAt := s.resolveReadTimestamp(ctx, account, key, "", v.Data.MsgID, 0)
			for _, uid := range v.Data.SeenUIDs {
				if uid == "" || uid == account {
					continue
				}
				if s.upsertReadReceipt(ctx, account, key, uid, readAt) {
					changed = true
				}
				contactIDs = append(contactIDs, uid)
			}
		}
	}
	if changed {
		s.revision.Add(1)
	}
	s.ensureContactsCached(ctx, c, account, contactIDs)
}

func (s *state) handleDeliveredEvents(ctx context.Context, c zcago.API, account string, deliveredMsgs []model.DeliveredMessage) {
	if len(deliveredMsgs) == 0 || s.db == nil {
		return
	}
	changed := false
	var contactIDs []string
	for _, delivered := range deliveredMsgs {
		if delivered == nil || delivered.IsSelf() {
			continue
		}
		switch v := delivered.(type) {
		case model.UserDeliveredMessage:
			if len(v.Data.DeliveredUIDs) == 0 {
				continue
			}
			uid := v.Data.DeliveredUIDs[0]
			if uid == "" || uid == account {
				continue
			}
			if v.Data.Seen <= 0 && !slices.Contains(v.Data.SeenUIDs, uid) {
				continue
			}
			key := threadKey(uid, false)
			readAt := s.resolveReadTimestamp(ctx, account, key, v.Data.RealMsgID, v.Data.MsgID, int64(v.Data.MSTs))
			if s.upsertReadReceipt(ctx, account, key, uid, readAt) {
				changed = true
			}
			contactIDs = append(contactIDs, uid)
		case model.GroupDeliveredMessage:
			if len(v.Data.SeenUIDs) == 0 {
				continue
			}
			gid := strings.TrimPrefix(strings.TrimPrefix(v.Data.GroupID, "g-"), "g")
			if gid == "" {
				continue
			}
			key := threadKey(gid, true)
			readAt := s.resolveReadTimestamp(ctx, account, key, v.Data.RealMsgID, v.Data.MsgID, int64(v.Data.MSTs))
			for _, uid := range v.Data.SeenUIDs {
				if uid == "" || uid == account {
					continue
				}
				if s.upsertReadReceipt(ctx, account, key, uid, readAt) {
					changed = true
				}
				contactIDs = append(contactIDs, uid)
			}
		}
	}
	if changed {
		s.revision.Add(1)
	}
	s.ensureContactsCached(ctx, c, account, contactIDs)
}

func (s *state) loadZaloReadReceiptsForPage(ctx context.Context, account, key string, newestFirst []message) map[string][]readReceipt {
	result := make(map[string][]readReceipt)
	if s.db == nil || len(newestFirst) == 0 || account == "" || key == "" {
		return result
	}
	rows, err := s.db.QueryContext(ctx, `SELECT r.contact_id, r.read_at, COALESCE(NULLIF(c.title,''), r.contact_id), COALESCE(c.avatar,'')
		FROM zalo_read_receipts r
		LEFT JOIN zalo_contacts c ON c.account=r.account AND c.id=r.contact_id
		WHERE r.account=? AND r.thread=?
		ORDER BY r.read_at DESC, r.contact_id ASC`, account, key)
	if err != nil {
		return result
	}
	defer rows.Close()
	for rows.Next() {
		var contactID, name, avatarURL string
		var readAt int64
		if err := rows.Scan(&contactID, &readAt, &name, &avatarURL); err != nil {
			continue
		}
		if readAt <= 0 || contactID == "" || contactID == account {
			continue
		}
		for _, msg := range newestFirst {
			if msg.Timestamp > 0 && msg.Timestamp <= readAt {
				result[msg.ID] = append(result[msg.ID], readReceipt{
					UserID:          contactID,
					Name:            name,
					ReadTimestampMs: readAt,
					AvatarURL:       avatarURL,
				})
				break
			}
		}
	}
	return result
}
