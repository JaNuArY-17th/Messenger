package zalo

import (
	"context"
	"crypto/rand"
	"encoding/binary"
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
	dir          string
	ussidx       int
	partitions   map[string]syncV2PlannedPartition
	senders      map[string]string
	pendingURLs  []string
	created      time.Time
	batches      int
	imported     int
	lastActivity time.Time
	lastSeen     bool
}

type syncV2Registry struct {
	mu          sync.Mutex
	requests    map[string]*syncV2RequestEntry
	ownGlobalID string
	tempKey     string
}

func newSyncV2Registry() *syncV2Registry {
	return &syncV2Registry{requests: make(map[string]*syncV2RequestEntry)}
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

type syncV2PlainRecord struct {
	Kind byte
	Body []byte
}

// splitSyncV2PlainRecords splits `u8 kind | u32 LE length | bytes` records,
// stopping cleanly on any truncated trailing record.
func splitSyncV2PlainRecords(data []byte) []syncV2PlainRecord {
	var out []syncV2PlainRecord
	offset := 0
	for offset+5 <= len(data) {
		kind := data[offset]
		length := int(binary.LittleEndian.Uint32(data[offset+1 : offset+5]))
		start := offset + 5
		if length < 0 || start+length > len(data) {
			break
		}
		body := make([]byte, length)
		copy(body, data[start:start+length])
		out = append(out, syncV2PlainRecord{Kind: kind, Body: body})
		offset = start + length
	}
	return out
}

type syncV2ProtoMsg struct {
	SenderID  string
	ClientID  uint64
	MsgStatus int32
	MsgType   int32
	Timestamp uint64
	GlobalID  string
	Content   string
}

type syncV2ProtoPartition struct {
	ID       string
	Messages []syncV2ProtoMsg
}

func parseVLI(buf []byte, offset int) (uint64, int, bool) {
	var result uint64
	var shift uint
	for offset < len(buf) {
		b := buf[offset]
		offset++
		result |= uint64(b&0x7f) << shift
		if b&0x80 == 0 {
			return result, offset, true
		}
		shift += 7
		if shift >= 64 {
			return 0, offset, false
		}
	}
	return 0, offset, false
}

func parseSyncV2Message(buf []byte) (syncV2ProtoMsg, bool) {
	var msg syncV2ProtoMsg
	offset := 0
	for offset < len(buf) {
		tag, next, ok := parseVLI(buf, offset)
		if !ok {
			return msg, false
		}
		offset = next
		fieldNum := tag >> 3
		wireType := tag & 0x07
		switch wireType {
		case 0:
			val, n, ok := parseVLI(buf, offset)
			if !ok {
				return msg, false
			}
			offset = n
			switch fieldNum {
			case 2:
				msg.ClientID = val
			case 3:
				msg.MsgStatus = int32(val)
			case 4:
				msg.MsgType = int32(val)
			case 5:
				msg.Timestamp = val
			}
		case 2:
			length, n, ok := parseVLI(buf, offset)
			if !ok || n+int(length) > len(buf) {
				return msg, false
			}
			bytes := buf[n : n+int(length)]
			offset = n + int(length)
			switch fieldNum {
			case 1:
				msg.SenderID = string(bytes)
			case 6:
				msg.GlobalID = string(bytes)
			case 7:
				msg.Content = string(bytes)
			}
		case 1:
			if offset+8 > len(buf) {
				return msg, false
			}
			offset += 8
		case 5:
			if offset+4 > len(buf) {
				return msg, false
			}
			offset += 4
		default:
			return msg, false
		}
	}
	return msg, true
}

func parseSyncV2Partition(buf []byte) (syncV2ProtoPartition, bool) {
	var part syncV2ProtoPartition
	offset := 0
	for offset < len(buf) {
		tag, next, ok := parseVLI(buf, offset)
		if !ok {
			return part, false
		}
		offset = next
		fieldNum := tag >> 3
		wireType := tag & 0x07
		switch {
		case fieldNum == 1 && wireType == 2:
			length, n, ok := parseVLI(buf, offset)
			if !ok || n+int(length) > len(buf) {
				return part, false
			}
			part.ID = string(buf[n : n+int(length)])
			offset = n + int(length)
		case fieldNum == 2 && wireType == 2:
			length, n, ok := parseVLI(buf, offset)
			if !ok || n+int(length) > len(buf) {
				return part, false
			}
			if m, ok := parseSyncV2Message(buf[n : n+int(length)]); ok {
				part.Messages = append(part.Messages, m)
			}
			offset = n + int(length)
		case wireType == 0:
			_, n, ok := parseVLI(buf, offset)
			if !ok {
				return part, false
			}
			offset = n
		case wireType == 2:
			length, n, ok := parseVLI(buf, offset)
			if !ok || n+int(length) > len(buf) {
				return part, false
			}
			offset = n + int(length)
		default:
			return part, false
		}
	}
	return part, true
}

func parseSyncV2Chunk(buf []byte) ([]syncV2ProtoPartition, bool) {
	var parts []syncV2ProtoPartition
	offset := 0
	for offset < len(buf) {
		tag, next, ok := parseVLI(buf, offset)
		if !ok {
			return nil, false
		}
		offset = next
		fieldNum := tag >> 3
		wireType := tag & 0x07
		switch {
		case fieldNum == 2 && wireType == 2:
			length, n, ok := parseVLI(buf, offset)
			if !ok || n+int(length) > len(buf) {
				return nil, false
			}
			if p, ok := parseSyncV2Partition(buf[n : n+int(length)]); ok {
				parts = append(parts, p)
			}
			offset = n + int(length)
		case wireType == 0:
			_, n, ok := parseVLI(buf, offset)
			if !ok {
				return nil, false
			}
			offset = n
		case wireType == 2:
			length, n, ok := parseVLI(buf, offset)
			if !ok || n+int(length) > len(buf) {
				return nil, false
			}
			offset = n + int(length)
		default:
			return nil, false
		}
	}
	return parts, true
}

// mobileMessageLabel maps numeric phone/Sync-v2 msg_type values to canonical
// Zalo message types and readable placeholders (zalolite history_sync.rs).
func mobileMessageLabel(msgType int64, content string) (string, string) {
	text := strings.TrimSpace(content)
	kind, placeholder := "webchat", ""
	switch msgType {
	case 3:
		kind, placeholder = "chat.photo", "[Hình ảnh]"
	case 6:
		kind, placeholder = "chat.voice", "[Tin nhắn thoại]"
	case 10:
		kind, placeholder = "chat.sticker", "[Nhãn dán]"
	case 12:
		kind, placeholder = "chat.link", "[Liên kết]"
	case 18:
		kind, placeholder = "chat.location.new", "[Vị trí]"
	case 19, 25:
		kind, placeholder = "chat.video.msg", "[Video]"
	case 22:
		kind, placeholder = "share.file", "[Tập tin]"
	case 23:
		kind, placeholder = "chat.gif", "[GIF]"
	}
	if text == "" || (kind != "webchat" && strings.HasPrefix(text, "{")) {
		text = placeholder
	}
	return kind, text
}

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
}

func (r *syncV2Registry) toStoredRows(threadID string, isGroup bool, partnerGlobalID string, msgs []syncV2ProtoMsg, senders map[string]string, uin, myName string) []syncV2StoredRow {
	if !isGroup {
		for _, m := range msgs {
			if m.SenderID != "" && m.SenderID != partnerGlobalID {
				r.mu.Lock()
				if r.ownGlobalID == "" {
					r.ownGlobalID = m.SenderID
				}
				r.mu.Unlock()
				break
			}
		}
	}
	r.mu.Lock()
	own := r.ownGlobalID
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
		})
	}
	return out
}

func (r *syncV2Registry) register(syncID, dir string, ussidx int, chunk []syncV2PlannedPartition, senders map[string]string) {
	parts := make(map[string]syncV2PlannedPartition, len(chunk))
	for _, p := range chunk {
		parts[p.Partition] = p
	}
	r.mu.Lock()
	r.requests[syncID] = &syncV2RequestEntry{
		dir:        dir,
		ussidx:     ussidx,
		partitions: parts,
		senders:    senders,
		created:    time.Now(),
	}
	r.mu.Unlock()
}

func (r *syncV2Registry) finishAll() {
	r.mu.Lock()
	entries := r.requests
	r.requests = make(map[string]*syncV2RequestEntry)
	r.mu.Unlock()
	for _, e := range entries {
		if e.dir != "" {
			_ = os.RemoveAll(e.dir)
		}
	}
}

func (r *syncV2Registry) states() []syncV2RequestState {
	r.mu.Lock()
	defer r.mu.Unlock()
	out := make([]syncV2RequestState, 0, len(r.requests))
	for id, e := range r.requests {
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
	return out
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
	defer rows.Close()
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
	baseDir := filepath.Join(syncV2Root, account)
	var requestIDs []string
	ussidx := 0
	for i := 0; i < len(plan.Partitions); i += syncV2PartitionsPerRequest {
		end := min(i+syncV2PartitionsPerRequest, len(plan.Partitions))
		chunk := plan.Partitions[i:end]
		syncID := randomHex(16)
		dir := filepath.Join(baseDir, syncID)
		if err := os.MkdirAll(dir, 0700); err != nil {
			http.Error(w, "Could not create sync directory", 500)
			return
		}
		keys, err := syncV2GenerateKeys(r.Context(), dir)
		if err != nil {
			_ = os.RemoveAll(dir)
			http.Error(w, "Could not generate zproto keys: "+err.Error(), 502)
			return
		}
		defaultSyncV2.register(syncID, dir, ussidx, chunk, plan.Senders)
		payload := buildSyncV2RequestPayload(syncID, keys.IKPub, keys.EKPub, tempKey, pcName, chunk, ussidx)
		if err := sendSyncV2WS(r.Context(), ln, syncID, payload); err != nil {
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
	httpapi.WriteJSON(w, map[string]any{
		"requests": defaultSyncV2.states(),
	})
}

func (s *state) syncV2CancelHandler(w http.ResponseWriter, r *http.Request) {
	defaultSyncV2.finishAll()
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
	imported := 0
	for _, row := range rows {
		if _, _, ok := parseThread(row.ThreadKey); !ok || row.MsgID == "" {
			continue
		}
		res, execErr := tx.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES(?,?,?,?,?,?,?,?,0)",
			account, row.ThreadKey, row.MsgID, row.SenderID, row.SenderName, row.Body, row.TS, row.Outgoing)
		if execErr == nil {
			if n, _ := res.RowsAffected(); n > 0 {
				if !row.Outgoing {
					if _, e := repairRichMessage(tx, account, row.ThreadKey, row.MsgID, row.RawContent); e != nil {
						return 0, e
					}
				}
				imported++
			}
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
