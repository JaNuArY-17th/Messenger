package zalo

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

const (
	// syncV2NoLimit matches yo.a in Zalo PC 26.11.10 (no per-partition message cap).
	syncV2NoLimit int64 = 2_147_483_647
	// syncV2MaxTS matches Number.MAX_SAFE_INTEGER.
	syncV2MaxTS int64 = 9_007_199_254_740_991
	// syncV2BatchSize matches transferBatchSize in Zalo PC's session manager.
	syncV2BatchSize int = 2000
	// syncV2PartitionsPerRequest matches Zalo PC chunking.
	syncV2PartitionsPerRequest int = 50
)

type syncV2PlannedPartition struct {
	Partition string `json:"partition"`
	ThreadID  string `json:"threadID"`
	IsGroup   bool   `json:"isGroup"`
	GlobalID  string `json:"globalID"`
}

type syncV2ThreadRef struct {
	ID      string
	IsGroup bool
}

type syncV2Plan struct {
	Partitions []syncV2PlannedPartition `json:"partitions"`
	Senders    map[string]string        `json:"senders"`
	Skipped    int                      `json:"skipped"`
}

type syncV2Query struct {
	Partition string `json:"partition"`
	From      int64  `json:"from"`
	To        int64  `json:"to"`
	Limit     int64  `json:"limit"`
}

type syncV2RequestBody struct {
	SyncID     string `json:"syncId"`
	SyncType   int    `json:"syncType"`
	EK         string `json:"ek"`
	IK         string `json:"ik"`
	ToDevice   int    `json:"toDevice"`
	TempKey    string `json:"tempKey"`
	DeviceName string `json:"deviceName"`
	Req        struct {
		Type      string        `json:"type"`
		Priority  int           `json:"priority"`
		Queries   []syncV2Query `json:"queries"`
		BatchSize int           `json:"batchSize"`
	} `json:"req"`
	Ver    int `json:"ver"`
	UssIdx int `json:"ussidx"`
}

type syncV2RequestState struct {
	SyncID       string    `json:"syncID"`
	UssIdx       int       `json:"ussidx"`
	Batches      int       `json:"batches"`
	Imported     int       `json:"imported"`
	Partitions   int       `json:"partitions"`
	LastSeen     bool      `json:"lastSeen"`
	LastActivity time.Time `json:"lastActivity,omitempty"`
}

type syncV2RequestEntry struct {
	mu           sync.Mutex
	account      string
	dir          string
	ussidx       int
	partitions   map[string]syncV2PlannedPartition
	senders      map[string]string
	pendingURLs  []string
	created      time.Time
	batches      int
	imported     int
	active       int
	lastActivity time.Time
	completedAt  time.Time
	lastSeen     bool
}

const (
	syncV2EntryTTL       = 30 * time.Minute
	syncV2CompletedGrace = 2 * time.Minute
)

type syncV2Registry struct {
	mu          sync.Mutex
	requests    map[string]*syncV2RequestEntry
	ownGlobalID map[string]string
}

func newSyncV2Registry() *syncV2Registry {
	return &syncV2Registry{
		requests:    make(map[string]*syncV2RequestEntry),
		ownGlobalID: make(map[string]string),
	}
}

var defaultSyncV2 = newSyncV2Registry()

func syncV2PartitionName(globalID string, isGroup bool) string {
	if isGroup {
		return "group/" + globalID
	}
	return "oneone/" + globalID
}

func plainSyncV2GroupID(id string) string {
	s := strings.TrimPrefix(id, "group_")
	s = strings.TrimPrefix(s, "g-")
	s = strings.TrimPrefix(s, "G-")
	s = strings.TrimPrefix(s, "g")
	s = strings.TrimPrefix(s, "G")
	return s
}

func planSyncV2Partitions(threads []syncV2ThreadRef, friends, groups map[string]string, send2meID string) syncV2Plan {
	plan := syncV2Plan{
		Partitions: make([]syncV2PlannedPartition, 0, len(threads)),
		Senders:    make(map[string]string, len(friends)),
	}
	for uid, gid := range friends {
		if gid != "" && uid != "" {
			plan.Senders[gid] = uid
		}
	}
	type dedupeKey struct {
		id      string
		isGroup bool
	}
	seen := make(map[dedupeKey]struct{}, len(threads))
	for _, t := range threads {
		if t.ID == "" || t.ID == send2meID {
			continue
		}
		dk := dedupeKey{id: t.ID, isGroup: t.IsGroup}
		if _, dup := seen[dk]; dup {
			continue
		}
		seen[dk] = struct{}{}
		var gid string
		var ok bool
		if t.IsGroup {
			gid, ok = groups[plainSyncV2GroupID(t.ID)]
		} else {
			gid, ok = friends[t.ID]
		}
		if !ok || gid == "" {
			plan.Skipped++
			continue
		}
		plan.Partitions = append(plan.Partitions, syncV2PlannedPartition{
			Partition: syncV2PartitionName(gid, t.IsGroup),
			ThreadID:  t.ID,
			IsGroup:   t.IsGroup,
			GlobalID:  gid,
		})
	}
	return plan
}

func buildSyncV2RequestPayload(syncID, ikPub, ekPub, tempKey, deviceName string, partitions []syncV2PlannedPartition, ussidx int) syncV2RequestBody {
	queries := make([]syncV2Query, 0, len(partitions))
	for _, p := range partitions {
		if p.Partition == "" {
			continue
		}
		queries = append(queries, syncV2Query{
			Partition: p.Partition,
			From:      0,
			To:        syncV2MaxTS,
			Limit:     syncV2NoLimit,
		})
	}
	var body syncV2RequestBody
	body.SyncID = syncID
	body.SyncType = 0
	body.EK = ekPub
	body.IK = ikPub
	body.ToDevice = 0
	body.TempKey = tempKey
	body.DeviceName = deviceName
	body.Req.Type = "message"
	body.Req.Priority = 1
	body.Req.Queries = queries
	body.Req.BatchSize = syncV2BatchSize
	body.Ver = 1
	body.UssIdx = ussidx
	return body
}

// --- Plain record & protobuf wire decoders (zalolite re-notes/70) ---


type syncV2StoredRow struct {
	MsgID      string
	ThreadKey  string
	SenderID   string
	SenderName string
	Body       string
	MsgType    string
	RawContent string
	TS         int64
	Outgoing   bool
	Reply      *reply
}

func extractSyncV2Quote(rawContent, account string) *reply {
	trimmed := strings.TrimSpace(rawContent)
	if !strings.HasPrefix(trimmed, "{") {
		return nil
	}
	var obj map[string]json.RawMessage
	if json.Unmarshal([]byte(trimmed), &obj) != nil || len(obj) == 0 {
		return nil
	}
	rawQuote := obj["quote"]
	if len(rawQuote) == 0 || string(rawQuote) == "null" {
		rawQuote = obj["quoteMsg"]
	}
	if len(rawQuote) == 0 || string(rawQuote) == "null" {
		return nil
	}
	var q model.TQuote
	if json.Unmarshal(rawQuote, &q) != nil {
		return nil
	}
	return replyFromQuote(&q, account)
}

func (r *syncV2Registry) toStoredRows(threadID string, isGroup bool, partnerGlobalID string, msgs []syncV2ProtoMsg, senders map[string]string, uin, myName string) []syncV2StoredRow {
	if !isGroup {
		for _, m := range msgs {
			if m.SenderID != "" && m.SenderID != partnerGlobalID {
				r.mu.Lock()
				if r.ownGlobalID == nil {
					r.ownGlobalID = make(map[string]string)
				}
				if r.ownGlobalID[uin] == "" {
					r.ownGlobalID[uin] = m.SenderID
				}
				r.mu.Unlock()
				break
			}
		}
	}
	r.mu.Lock()
	own := r.ownGlobalID[uin]
	r.mu.Unlock()

	key := threadKey(plainSyncV2GroupID(threadID), isGroup)
	if !isGroup {
		key = threadKey(strings.TrimPrefix(threadID, "u-"), false)
	}
	out := make([]syncV2StoredRow, 0, len(msgs))
	for _, m := range msgs {
		if m.Timestamp == 0 {
			continue
		}
		var outgoing bool
		if isGroup {
			outgoing = own != "" && m.SenderID == own
		} else {
			outgoing = m.SenderID != partnerGlobalID
		}
		senderID := threadID
		senderName := ""
		if outgoing {
			senderID = uin
			senderName = myName
		} else if isGroup {
			if uid, ok := senders[m.SenderID]; ok && uid != "" {
				senderID = uid
			} else {
				senderID = m.SenderID
			}
		}
		msgID := m.GlobalID
		if msgID == "" || msgID == "0" {
			msgID = fmt.Sprintf("%d", m.ClientID)
		}
		msgType, text := mobileMessageLabel(int64(m.MsgType), m.Content)
		out = append(out, syncV2StoredRow{
			MsgID:      msgID,
			ThreadKey:  key,
			SenderID:   senderID,
			SenderName: senderName,
			Body:       text,
			MsgType:    msgType,
			RawContent: m.Content,
			TS:         int64(m.Timestamp),
			Outgoing:   outgoing,
			Reply:      extractSyncV2Quote(m.Content, uin),
		})
	}
	return out
}

func (r *syncV2Registry) register(account, syncID, dir string, ussidx int, chunk []syncV2PlannedPartition, senders map[string]string) {
	parts := make(map[string]syncV2PlannedPartition, len(chunk))
	for _, p := range chunk {
		parts[p.Partition] = p
	}
	now := time.Now()
	var staleDirs []string
	r.mu.Lock()
	staleDirs = r.reapExpiredLocked(now)
	r.requests[syncID] = &syncV2RequestEntry{
		account:      account,
		dir:          dir,
		ussidx:       ussidx,
		partitions:   parts,
		senders:      senders,
		created:      now,
		lastActivity: now,
	}
	r.mu.Unlock()
	for _, d := range staleDirs {
		_ = os.RemoveAll(d)
	}
}

func (r *syncV2Registry) reapExpiredLocked(now time.Time) []string {
	var dirs []string
	for id, e := range r.requests {
		if e.active > 0 {
			continue
		}
		expired := !e.completedAt.IsZero() && now.Sub(e.completedAt) > syncV2CompletedGrace
		if !expired {
			ref := e.lastActivity
			if ref.IsZero() {
				ref = e.created
			}
			expired = now.Sub(ref) > syncV2EntryTTL
		}
		if expired {
			if e.dir != "" {
				dirs = append(dirs, e.dir)
			}
			delete(r.requests, id)
		}
	}
	return dirs
}

func (r *syncV2Registry) finishAccount(account string) {
	var dirs []string
	r.mu.Lock()
	for id, e := range r.requests {
		if e.account == account {
			if e.dir != "" {
				dirs = append(dirs, e.dir)
			}
			delete(r.requests, id)
		}
	}
	delete(r.ownGlobalID, account)
	r.mu.Unlock()
	for _, d := range dirs {
		_ = os.RemoveAll(d)
	}
}

func (r *syncV2Registry) finishAll() {
	r.mu.Lock()
	entries := r.requests
	r.requests = make(map[string]*syncV2RequestEntry)
	r.ownGlobalID = make(map[string]string)
	r.mu.Unlock()
	for _, e := range entries {
		if e.dir != "" {
			_ = os.RemoveAll(e.dir)
		}
	}
}

func (r *syncV2Registry) states(account string) []syncV2RequestState {
	r.mu.Lock()
	staleDirs := r.reapExpiredLocked(time.Now())
	out := make([]syncV2RequestState, 0, len(r.requests))
	for id, e := range r.requests {
		if e.account != account {
			continue
		}
		out = append(out, syncV2RequestState{
			SyncID:       shortSyncID(id),
			UssIdx:       e.ussidx,
			Batches:      e.batches,
			Imported:     e.imported,
			Partitions:   len(e.partitions),
			LastSeen:     e.lastSeen,
			LastActivity: e.lastActivity,
		})
	}
	r.mu.Unlock()
	for _, d := range staleDirs {
		_ = os.RemoveAll(d)
	}
	return out
}

func (s *state) clearAccountSyncV2(account string) {
	if account == "" {
		return
	}
	defaultSyncV2.finishAccount(account)
}

func shortSyncID(id string) string {
	if len(id) > 8 {
		return id[:8]
	}
	return id
}

func safeURLHost(raw string) string {
	u, err := url.Parse(raw)
	if err != nil {
		return ""
	}
	return u.Hostname()
}

func (s *state) extractFriendGlobalIDs(ctx context.Context) (map[string]string, error) {
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil {
		return nil, os.ErrInvalid
	}
	friends := make(map[string]string)
	for page := 1; page <= 20; page++ {
		users, err := c.GetAllFriends(ctx, model.OffsetPaginationOptions{Page: page, Count: 200})
		if err != nil || users == nil || len(*users) == 0 {
			break
		}
		for _, u := range *users {
			if u.UserId != "" && u.GlobalId != "" {
				friends[u.UserId] = u.GlobalId
			}
		}
		if len(*users) < 200 {
			break
		}
	}
	return friends, nil
}

func (s *state) extractGroupGlobalIDs(ctx context.Context, groupIDs []string) map[string]string {
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	out := make(map[string]string)
	if c == nil {
		return out
	}
	for i := 0; i < len(groupIDs); i += 50 {
		end := min(i+50, len(groupIDs))
		info, err := c.GetGroupInfo(ctx, groupIDs[i:end]...)
		if err != nil || info == nil {
			continue
		}
		for gid, g := range info.GridInfoMap {
			if g.GlobalID != "" {
				out[gid] = g.GlobalID
			}
		}
	}
	return out
}

func (s *state) buildSyncV2Plan(ctx context.Context, account string) (syncV2Plan, error) {
	rows, err := s.db.QueryContext(ctx, "SELECT id, is_group FROM zalo_threads WHERE account=? ORDER BY updated DESC", account)
	if err != nil {
		return syncV2Plan{}, err
	}
	var threads []syncV2ThreadRef
	var groupIDs []string
	for rows.Next() {
		var rawID string
		var isGroup bool
		if rows.Scan(&rawID, &isGroup) == nil {
			clean := strings.TrimPrefix(strings.TrimPrefix(rawID, "g-"), "u-")
			threads = append(threads, syncV2ThreadRef{ID: clean, IsGroup: isGroup})
			if isGroup {
				groupIDs = append(groupIDs, plainSyncV2GroupID(clean))
			}
		}
	}
	rowsErr := rows.Err()
	_ = rows.Close()
	if rowsErr != nil {
		return syncV2Plan{}, rowsErr
	}
	friends, _ := s.extractFriendGlobalIDs(ctx)
	groups := s.extractGroupGlobalIDs(ctx, groupIDs)
	return planSyncV2Partitions(threads, friends, groups, account), nil
}

func randomHex(nBytes int) string {
	b := make([]byte, nBytes)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

func (s *state) syncV2PlanHandler(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	plan, err := s.buildSyncV2Plan(r.Context(), account)
	if err != nil {
		http.Error(w, "Could not build sync v2 plan", 500)
		return
	}
	httpapi.WriteJSON(w, map[string]any{
		"partitions": len(plan.Partitions),
		"skipped":    plan.Skipped,
		"senders":    len(plan.Senders),
		"chunks":     (len(plan.Partitions) + syncV2PartitionsPerRequest - 1) / syncV2PartitionsPerRequest,
	})
}

func (s *state) syncV2StartHandler(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	ln := s.listener
	tempKey := s.mobileTempKey
	online := s.connection == "online"
	s.mu.RUnlock()
	if ln == nil || !online {
		http.Error(w, "Zalo WebSocket listener not online", 409)
		return
	}
	plan, err := s.buildSyncV2Plan(r.Context(), account)
	if err != nil {
		http.Error(w, "Could not build sync v2 plan", 500)
		return
	}
	if len(plan.Partitions) == 0 {
		httpapi.WriteJSON(w, map[string]any{"state": "empty", "requests": 0, "skipped": plan.Skipped})
		return
	}
	pcName := "Web"
	if host, e := os.Hostname(); e == nil && strings.TrimSpace(host) != "" {
		pcName = strings.TrimSpace(host)
	}
	syncV2Root := filepath.Join(os.TempDir(), "messenger-zalo-sync-v2")
	if root := strings.TrimSpace(s.importMediaRoot); root != "" && filepath.IsAbs(root) {
		syncV2Root = filepath.Join(filepath.Dir(root), "SyncV2Temp")
	}
	if account == "" || strings.ContainsAny(account, "/\\\x00") || account == "." || account == ".." || strings.Contains(account, "..") {
		http.Error(w, "Invalid account ID", 400)
		return
	}
	baseDir := filepath.Join(syncV2Root, account)
	var requestIDs []string
	var createdIDs []string
	cleanupCreated := func() {
		var dirs []string
		defaultSyncV2.mu.Lock()
		for _, id := range createdIDs {
			if e, ok := defaultSyncV2.requests[id]; ok {
				if e.dir != "" {
					dirs = append(dirs, e.dir)
				}
				delete(defaultSyncV2.requests, id)
			}
		}
		defaultSyncV2.mu.Unlock()
		for _, d := range dirs {
			_ = os.RemoveAll(d)
		}
	}
	ussidx := 0
	for i := 0; i < len(plan.Partitions); i += syncV2PartitionsPerRequest {
		end := min(i+syncV2PartitionsPerRequest, len(plan.Partitions))
		chunk := plan.Partitions[i:end]
		syncID := randomHex(16)
		dir := filepath.Join(baseDir, syncID)
		if err := os.MkdirAll(dir, 0700); err != nil {
			cleanupCreated()
			http.Error(w, "Could not create sync directory", 500)
			return
		}
		if _, err := ensureSyncV2Scripts(dir); err != nil {
			_ = os.RemoveAll(dir)
			cleanupCreated()
			http.Error(w, "Could not prepare sync helper scripts", 500)
			return
		}
		keys, err := syncV2GenerateKeys(r.Context(), dir)
		if err != nil {
			_ = os.RemoveAll(dir)
			cleanupCreated()
			http.Error(w, "Could not generate zproto keys: "+err.Error(), 502)
			return
		}
		defaultSyncV2.register(account, syncID, dir, ussidx, chunk, plan.Senders)
		createdIDs = append(createdIDs, syncID)
		payload := buildSyncV2RequestPayload(syncID, keys.IKPub, keys.EKPub, tempKey, pcName, chunk, ussidx)
		if err := sendSyncV2WS(r.Context(), ln, syncID, payload); err != nil {
			cleanupCreated()
			http.Error(w, "Could not send cmd 590 request: "+err.Error(), 502)
			return
		}
		requestIDs = append(requestIDs, shortSyncID(syncID))
		ussidx++
	}
	httpapi.WriteJSON(w, map[string]any{
		"state":      "requested",
		"requests":   len(requestIDs),
		"requestIDs": requestIDs,
		"partitions": len(plan.Partitions),
		"skipped":    plan.Skipped,
	})
}

func (s *state) syncV2StatusHandler(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	httpapi.WriteJSON(w, map[string]any{
		"requests": defaultSyncV2.states(account),
	})
}

func (s *state) syncV2CancelHandler(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	defaultSyncV2.finishAccount(account)
	httpapi.WriteJSON(w, map[string]string{"state": "canceled"})
}

func (s *state) storeSyncV2Rows(ctx context.Context, account string, rows []syncV2StoredRow) (int, error) {
	if len(rows) == 0 {
		return 0, nil
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return 0, err
	}
	defer tx.Rollback()
	var fts int
	hasFTS := tx.QueryRowContext(ctx, "SELECT count(*) FROM sqlite_master WHERE name='zalo_messages_fts'").Scan(&fts) == nil && fts > 0
	type threadAgg struct {
		isGroup bool
		title   string
		snippet string
		updated int64
	}
	threadsAgg := make(map[string]*threadAgg)
	imported := 0
	for _, row := range rows {
		rawID, threadType, ok := parseThread(row.ThreadKey)
		if !ok || row.MsgID == "" {
			continue
		}
		isGroup := threadType == model.ThreadTypeGroup
		res, execErr := tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES(?,?,?,?,?,?,?,?,0)",
			account, row.ThreadKey, row.MsgID, row.SenderID, row.SenderName, row.Body, row.TS, row.Outgoing)
		if execErr != nil {
			return 0, execErr
		}
		if row.Reply != nil {
			if rawRep, err := json.Marshal(row.Reply); err == nil {
				_, _ = tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_message_replies VALUES(?,?,?,?)", account, row.ThreadKey, row.MsgID, string(rawRep))
			}
		}
		if n, _ := res.RowsAffected(); n > 0 {
			repaired, e := repairRichMessage(tx, account, row.ThreadKey, row.MsgID, row.RawContent)
			if e != nil {
				return 0, e
			}
			if !repaired && hasFTS && strings.TrimSpace(row.Body) != "" {
				if _, e := tx.ExecContext(ctx, "INSERT INTO zalo_messages_fts(account,thread,id,body) VALUES(?,?,?,?)", account, row.ThreadKey, row.MsgID, row.Body); e != nil {
					return 0, e
				}
			}
			imported++
			if row.TS > 0 {
				agg := threadsAgg[row.ThreadKey]
				if agg == nil {
					agg = &threadAgg{isGroup: isGroup, title: rawID}
					threadsAgg[row.ThreadKey] = agg
				}
				if row.TS >= agg.updated {
					agg.updated = row.TS
					agg.snippet = row.Body
				}
			}
		}
	}
	for key, agg := range threadsAgg {
		if _, e := tx.ExecContext(ctx, `INSERT INTO zalo_threads(account,id,title,avatar,snippet,updated,unread,is_group) VALUES(?,?,?,'',?,?,0,?)
 ON CONFLICT(account,id) DO UPDATE SET
  title=CASE WHEN zalo_threads.title='' OR zalo_threads.title=substr(zalo_threads.id,3) THEN excluded.title ELSE zalo_threads.title END,
  snippet=CASE WHEN excluded.updated>=zalo_threads.updated THEN excluded.snippet ELSE zalo_threads.snippet END,
  updated=max(zalo_threads.updated,excluded.updated)`, account, key, agg.title, agg.snippet, agg.updated, agg.isGroup); e != nil {
			return 0, e
		}
	}
	if err := tx.Commit(); err != nil {
		return 0, err
	}
	if imported > 0 {
		s.revision.Add(1)
	}
	return imported, nil
}

// ParseFriendGlobalIDsFromRaw extracts userId -> globalId pairs from a raw
// getfriends response payload (matching zalolite phone_sync_v2::tests).
func parseFriendGlobalIDsFromRaw(raw json.RawMessage) map[string]string {
	var resp struct {
		Data []struct {
			UserID   any `json:"userId"`
			GlobalID any `json:"globalId"`
		} `json:"data"`
	}
	out := make(map[string]string)
	if json.Unmarshal(raw, &resp) != nil {
		return out
	}
	stringify := func(v any) string {
		switch x := v.(type) {
		case string:
			return strings.TrimSpace(x)
		case float64:
			return fmt.Sprintf("%.0f", x)
		default:
			return ""
		}
	}
	for _, item := range resp.Data {
		uid := stringify(item.UserID)
		gid := stringify(item.GlobalID)
		if uid != "" && gid != "" {
			out[uid] = gid
		}
	}
	return out
}
