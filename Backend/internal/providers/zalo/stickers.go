package zalo

import (
	"bytes"
	"compress/gzip"
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/amrakk/zcago/model"
	"github.com/amrakk/zcago/session"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

type stickerInfo struct {
	ID          int    `json:"stickerID"`
	CateID      int    `json:"cateID"`
	Type        int    `json:"stickerType"`
	StaticURL   string `json:"url"`
	SpriteURL   string `json:"spriteURL,omitempty"`
	TotalFrames int    `json:"totalFrames,omitempty"`
	DurationMs  int    `json:"frameDurationMs,omitempty"`
	Label       string `json:"label,omitempty"`
}

type zaloStickerPack struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	IconURL    string `json:"iconURL,omitempty"`
	TotalImage int    `json:"totalImage,omitempty"`
}

type zaloPackSticker struct {
	PackID          string `json:"packID"`
	StickerID       string `json:"stickerID"`
	Label           string `json:"label"`
	URL             string `json:"url"`
	Width           int    `json:"width"`
	Height          int    `json:"height"`
	CateID          int    `json:"cateID"`
	StickerType     int    `json:"stickerType"`
	SpriteURL       string `json:"spriteURL,omitempty"`
	TotalFrames     int    `json:"totalFrames,omitempty"`
	FrameDurationMs int    `json:"frameDurationMs,omitempty"`
}

var mobileStickerCodeRe = regexp.MustCompile(`^\[\^(\d+),(\d+)\^\]$`)

var stickerPackCache = struct {
	mu      sync.Mutex
	packs   []zaloStickerPack
	fetched time.Time
	items   map[string][]zaloPackSticker
}{
	items: make(map[string][]zaloPackSticker),
}

func stickerStaticURL(cateID, stickerID int, rawURL string) string {
	u := strings.TrimSpace(rawURL)
	if strings.HasPrefix(u, "http://") {
		u = "https://" + strings.TrimPrefix(u, "http://")
	}
	if u != "" {
		if parsed, err := url.Parse(u); err == nil && trustedCDN(parsed) {
			return u
		}
	}
	if cateID == 0 && stickerID > 0 {
		return fmt.Sprintf("https://stc-chat.zdn.vn/images/stickers/default/thumb/%d.png", stickerID)
	}
	if stickerID > 0 {
		return fmt.Sprintf("https://api.zaloapp.com/api/emoticon/sticker/webpc?eid=%d&size=130", stickerID)
	}
	return ""
}

func sanitizeStickerSpriteURL(raw string) string {
	u := strings.TrimSpace(raw)
	if strings.HasPrefix(u, "http://") {
		u = "https://" + strings.TrimPrefix(u, "http://")
	}
	if parsed, err := url.Parse(u); err == nil && trustedCDN(parsed) {
		return u
	}
	return ""
}

func clampStickerDuration(ms int) int {
	if ms <= 0 {
		return 250
	}
	if ms < 16 {
		return 16
	}
	if ms > 2000 {
		return 2000
	}
	return ms
}

func parseMobileStickerCode(s string) (int, int, bool) {
	m := mobileStickerCodeRe.FindStringSubmatch(strings.TrimSpace(s))
	if len(m) != 3 {
		return 0, 0, false
	}
	cateID, err1 := strconv.Atoi(m[1])
	stickerID, err2 := strconv.Atoi(m[2])
	if err1 != nil || err2 != nil || stickerID <= 0 {
		return 0, 0, false
	}
	return cateID, stickerID, true
}

func anyInt(v any) int {
	switch t := v.(type) {
	case float64:
		return int(t)
	case int:
		return t
	case int64:
		return int(t)
	case string:
		n, _ := strconv.Atoi(strings.TrimSpace(t))
		return n
	default:
		return 0
	}
}

func anyStr(v any) string {
	if s, ok := v.(string); ok {
		return strings.TrimSpace(s)
	}
	return ""
}

func parseStickerMap(m map[string]any) (stickerInfo, bool) {
	if len(m) == 0 {
		return stickerInfo{}, false
	}
	id := anyInt(m["id"])
	if id <= 0 {
		id = anyInt(m["stickerId"])
	}
	if id <= 0 {
		id = anyInt(m["stickerID"])
	}
	if id <= 0 {
		return stickerInfo{}, false
	}
	cateID := anyInt(m["catId"])
	if cateID == 0 {
		cateID = anyInt(m["cateId"])
	}
	if cateID == 0 {
		cateID = anyInt(m["cateID"])
	}
	stype := anyInt(m["type"])
	if stype == 0 {
		stype = 7
	}
	rawURL := anyStr(m["stickerWebpUrl"])
	if rawURL == "" {
		rawURL = anyStr(m["stickerUrl"])
	}
	if rawURL == "" {
		rawURL = anyStr(m["uri"])
	}
	sprite := sanitizeStickerSpriteURL(anyStr(m["stickerSpriteUrl"]))
	frames := anyInt(m["totalFrames"])
	dur := clampStickerDuration(anyInt(m["duration"]))
	if sprite == "" || frames <= 1 || frames > 600 {
		sprite = ""
		frames = 0
		dur = 0
	}
	return stickerInfo{
		ID:          id,
		CateID:      cateID,
		Type:        stype,
		StaticURL:   stickerStaticURL(cateID, id, rawURL),
		SpriteURL:   sprite,
		TotalFrames: frames,
		DurationMs:  dur,
		Label:       anyStr(m["text"]),
	}, true
}

func hasStrictStickerFields(m map[string]any) bool {
	if len(m) == 0 {
		return false
	}
	hasCat := m["catId"] != nil || m["cateId"] != nil || m["cateID"] != nil
	hasTypeOrChild := m["type"] != nil || m["childNumber"] != nil
	hasExplicitID := m["stickerId"] != nil || m["stickerID"] != nil
	return (hasCat && hasTypeOrChild) || hasExplicitID
}

func parseStrictStickerMap(m map[string]any) (stickerInfo, bool) {
	if !hasStrictStickerFields(m) {
		return stickerInfo{}, false
	}
	return parseStickerMap(m)
}

func parseStrictStickerJSON(raw string) (stickerInfo, bool) {
	trimmed := strings.TrimSpace(raw)
	if !strings.HasPrefix(trimmed, "{") || len(trimmed) > 1<<20 {
		return stickerInfo{}, false
	}
	var m map[string]any
	if json.Unmarshal([]byte(trimmed), &m) != nil {
		return stickerInfo{}, false
	}
	return parseStrictStickerMap(m)
}

func parseZaloSticker(rawBody string, other map[string]any, attParams string) (stickerInfo, bool) {
	if info, ok := parseStickerMap(other); ok {
		return info, true
	}
	trimmed := strings.TrimSpace(rawBody)
	if cateID, stickerID, ok := parseMobileStickerCode(trimmed); ok {
		return stickerInfo{
			ID:        stickerID,
			CateID:    cateID,
			Type:      7,
			StaticURL: stickerStaticURL(cateID, stickerID, ""),
		}, true
	}
	if strings.HasPrefix(trimmed, "{") {
		var m map[string]any
		if json.Unmarshal([]byte(trimmed), &m) == nil {
			if info, ok := parseStickerMap(m); ok {
				return info, true
			}
		}
	}
	if strings.TrimSpace(attParams) != "" {
		var m map[string]any
		if json.Unmarshal([]byte(attParams), &m) == nil {
			if info, ok := parseStickerMap(m); ok {
				return info, true
			}
		}
	}
	return stickerInfo{}, false
}

func stickerAttachment(msgID string, info stickerInfo) attachment {
	return attachment{
		ID:          msgID,
		Kind:        "sticker",
		URL:         info.StaticURL,
		PlayableURL: info.SpriteURL,
		TotalFrames: info.TotalFrames,
		DurationMs:  info.DurationMs,
		AspectRatio: 1.0,
		Title:       info.Label,
	}
}

type sqlExecer interface {
	ExecContext(ctx context.Context, query string, args ...any) (sql.Result, error)
}

func cacheStickerInfoExec(ctx context.Context, execer sqlExecer, info stickerInfo) {
	if execer == nil || info.ID <= 0 || info.StaticURL == "" {
		return
	}
	_, _ = execer.ExecContext(ctx, `INSERT INTO zalo_sticker_cache(id,cate_id,sticker_type,static_url,sprite_url,total_frames,duration_ms,updated_at)
		VALUES(?,?,?,?,?,?,?,?)
		ON CONFLICT(id) DO UPDATE SET
			cate_id=excluded.cate_id,
			sticker_type=excluded.sticker_type,
			static_url=excluded.static_url,
			sprite_url=CASE WHEN excluded.sprite_url<>'' THEN excluded.sprite_url ELSE zalo_sticker_cache.sprite_url END,
			total_frames=CASE WHEN excluded.total_frames>1 THEN excluded.total_frames ELSE zalo_sticker_cache.total_frames END,
			duration_ms=CASE WHEN excluded.duration_ms>0 THEN excluded.duration_ms ELSE zalo_sticker_cache.duration_ms END,
			updated_at=excluded.updated_at`,
		info.ID, info.CateID, info.Type, info.StaticURL, info.SpriteURL, info.TotalFrames, info.DurationMs, time.Now().UnixMilli(),
	)
}

func (s *state) cacheStickerInfo(ctx context.Context, info stickerInfo) {
	if s.db == nil {
		return
	}
	cacheStickerInfoExec(ctx, s.db, info)
}

func (s *state) enrichStickerInfo(ctx context.Context, info stickerInfo) stickerInfo {
	if s.db == nil || info.ID <= 0 {
		return info
	}
	var cateID, stype, frames, dur int
	var staticURL, spriteURL string
	if s.db.QueryRowContext(ctx, "SELECT cate_id,sticker_type,static_url,sprite_url,total_frames,duration_ms FROM zalo_sticker_cache WHERE id=?", info.ID).
		Scan(&cateID, &stype, &staticURL, &spriteURL, &frames, &dur) == nil {
		if info.CateID == 0 {
			info.CateID = cateID
		}
		if info.Type == 0 {
			info.Type = stype
		}
		if info.StaticURL == "" {
			info.StaticURL = staticURL
		}
		if info.SpriteURL == "" && spriteURL != "" && frames > 1 {
			info.SpriteURL = spriteURL
			info.TotalFrames = frames
			info.DurationMs = clampStickerDuration(dur)
		}
	}
	return info
}

func (s *state) recordRecentSticker(ctx context.Context, account string, info stickerInfo) {
	if s.db == nil || account == "" || info.ID <= 0 {
		return
	}
	s.cacheStickerInfo(ctx, info)
	_, _ = s.db.ExecContext(ctx, `INSERT INTO zalo_recent_stickers(account,id,cate_id,sticker_type,static_url,sprite_url,total_frames,duration_ms,used_at)
		VALUES(?,?,?,?,?,?,?,?,?)
		ON CONFLICT(account,id) DO UPDATE SET
			cate_id=excluded.cate_id,
			sticker_type=excluded.sticker_type,
			static_url=excluded.static_url,
			sprite_url=excluded.sprite_url,
			total_frames=excluded.total_frames,
			duration_ms=excluded.duration_ms,
			used_at=excluded.used_at`,
		account, info.ID, info.CateID, info.Type, info.StaticURL, info.SpriteURL, info.TotalFrames, info.DurationMs, time.Now().UnixMilli(),
	)
}

func packStickerFromDetail(d *model.StickerDetail, packID, label string) zaloPackSticker {
	static := stickerStaticURL(d.CateID, d.ID, anyStr(d.StickerWebpURL))
	if static == "" {
		static = stickerStaticURL(d.CateID, d.ID, d.StickerURL)
	}
	sprite := sanitizeStickerSpriteURL(d.StickerSpriteURL)
	frames := d.TotalFrames
	dur := clampStickerDuration(d.Duration)
	if sprite == "" || frames <= 1 || frames > 600 {
		sprite = ""
		frames = 0
		dur = 0
	}
	if label == "" {
		label = strings.TrimSpace(d.Text)
	}
	if label == "" {
		label = fmt.Sprintf("Sticker #%d", d.ID)
	}
	if packID == "" {
		packID = strconv.Itoa(d.CateID)
	}
	return zaloPackSticker{
		PackID:          packID,
		StickerID:       strconv.Itoa(d.ID),
		Label:           label,
		URL:             static,
		Width:           130,
		Height:          130,
		CateID:          d.CateID,
		StickerType:     d.Type,
		SpriteURL:       sprite,
		TotalFrames:     frames,
		FrameDurationMs: dur,
	}
}

func defaultCuhanhStickers() []zaloPackSticker {
	out := make([]zaloPackSticker, 0, 30)
	for id := 1; id <= 30; id++ {
		out = append(out, zaloPackSticker{
			PackID:      "0",
			StickerID:   strconv.Itoa(id),
			Label:       fmt.Sprintf("Củ hành #%d", id),
			URL:         stickerStaticURL(0, id, ""),
			Width:       130,
			Height:      130,
			CateID:      0,
			StickerType: 7,
		})
	}
	return out
}

func fetchZaloStickerPacks(ctx context.Context, sc session.Context) ([]zaloStickerPack, error) {
	stickerPackCache.mu.Lock()
	if len(stickerPackCache.packs) > 1 && time.Since(stickerPackCache.fetched) < 30*time.Minute {
		cached := append([]zaloStickerPack(nil), stickerPackCache.packs...)
		stickerPackCache.mu.Unlock()
		return cached, nil
	}
	stickerPackCache.mu.Unlock()

	raw, err := serviceRequest(ctx, sc, "sticker", "/api/message/sticker/category/list/v2", "")
	if err != nil {
		return nil, err
	}
	var listResp struct {
		ExCateIDs []int  `json:"exCateIds"`
		DataURL   string `json:"dataUrl"`
	}
	if err := json.Unmarshal(raw, &listResp); err != nil {
		return nil, err
	}
	exSet := make(map[int]struct{}, len(listResp.ExCateIDs))
	for _, id := range listResp.ExCateIDs {
		exSet[id] = struct{}{}
	}
	dataURL := strings.TrimSpace(listResp.DataURL)
	if dataURL == "" {
		dataURL = "https://zalo-api.zadn.vn/api/emoticon/pcweb/getAllCate"
	}
	if strings.HasPrefix(dataURL, "http://") {
		dataURL = "https://" + strings.TrimPrefix(dataURL, "http://")
	}
	parsed, err := url.Parse(dataURL)
	if err != nil || !trustedCDN(parsed) {
		return nil, fmt.Errorf("untrusted sticker dataUrl")
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, dataURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", sc.UserAgent())
	client := &http.Client{
		Timeout:       20 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return nil, fmt.Errorf("status_%d", resp.StatusCode)
	}
	rawBytes, err := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
	if err != nil {
		return nil, err
	}
	var jsonBytes []byte
	if len(rawBytes) >= 2 && rawBytes[0] == 0x1f && rawBytes[1] == 0x8b {
		gz, err := gzip.NewReader(bytes.NewReader(rawBytes))
		if err != nil {
			return nil, err
		}
		jsonBytes, err = io.ReadAll(io.LimitReader(gz, 16<<20))
		_ = gz.Close()
		if err != nil {
			return nil, err
		}
	} else {
		jsonBytes = rawBytes
	}
	var arr []struct {
		ID         int    `json:"id"`
		Name       string `json:"name"`
		TotalImage int    `json:"totalImage"`
		IconURL    string `json:"iconUrl"`
		ThumbImg   string `json:"thumbImg"`
	}
	if err := json.Unmarshal(jsonBytes, &arr); err != nil {
		return nil, err
	}
	packs := make([]zaloStickerPack, 0, len(arr)+1)
	for _, it := range arr {
		if it.ID <= 0 {
			continue
		}
		if _, excluded := exSet[it.ID]; excluded {
			continue
		}
		name := strings.TrimSpace(it.Name)
		if name == "" || strings.Contains(strings.ToLower(name), "test") {
			continue
		}
		icon := strings.TrimSpace(it.IconURL)
		if icon == "" {
			icon = strings.TrimSpace(it.ThumbImg)
		}
		if strings.HasPrefix(icon, "http://") {
			icon = "https://" + strings.TrimPrefix(icon, "http://")
		}
		packs = append(packs, zaloStickerPack{
			ID:         strconv.Itoa(it.ID),
			Name:       name,
			IconURL:    icon,
			TotalImage: it.TotalImage,
		})
	}
	sort.Slice(packs, func(i, j int) bool {
		a, _ := strconv.Atoi(packs[i].ID)
		b, _ := strconv.Atoi(packs[j].ID)
		return a > b
	})
	packs = append([]zaloStickerPack{{
		ID:         "0",
		Name:       "Củ hành (Mặc định)",
		IconURL:    stickerStaticURL(0, 1, ""),
		TotalImage: 30,
	}}, packs...)

	stickerPackCache.mu.Lock()
	stickerPackCache.packs = append([]zaloStickerPack(nil), packs...)
	stickerPackCache.fetched = time.Now()
	stickerPackCache.mu.Unlock()
	return packs, nil
}

func (s *state) listStickerPacks(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	sc, err := c.GetContext()
	if err != nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	packs, err := fetchZaloStickerPacks(r.Context(), sc)
	if err != nil {
		http.Error(w, "Failed to load sticker packs", 502)
		return
	}
	custom, err := s.customPacks(account)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	for _, pack := range custom {
		icon := ""
		if len(pack.StickerIDs) > 0 {
			icon = stickerStaticURL(pack.CategoryID, pack.StickerIDs[0], "")
		}
		packs = append(packs, zaloStickerPack{ID: "custom-" + strconv.Itoa(pack.CategoryID), Name: pack.Name, IconURL: icon, TotalImage: len(pack.StickerIDs)})
	}
	httpapi.WriteJSON(w, packs)
}

func (s *state) getStickerPack(w http.ResponseWriter, r *http.Request) {
	packID := strings.TrimSpace(r.PathValue("id"))
	if packID == "" {
		http.Error(w, "Invalid sticker pack", 400)
		return
	}
	if strings.HasPrefix(packID, "custom-") {
		s.customStickerItems(w, r, strings.TrimPrefix(packID, "custom-"))
		return
	}
	if packID == "0" {
		httpapi.WriteJSON(w, defaultCuhanhStickers())
		return
	}
	stickerPackCache.mu.Lock()
	if cached := stickerPackCache.items[packID]; len(cached) > 0 {
		out := append([]zaloPackSticker(nil), cached...)
		stickerPackCache.mu.Unlock()
		httpapi.WriteJSON(w, out)
		return
	}
	stickerPackCache.mu.Unlock()

	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	sc, err := c.GetContext()
	if err != nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	raw, err := serviceRequest(r.Context(), sc, "sticker", "/api/message/sticker/category/sticker_detail", map[string]string{"cid": packID})
	if err != nil {
		http.Error(w, "Failed to load sticker pack", 502)
		return
	}
	var rows []model.StickerDetail
	if err := json.Unmarshal(raw, &rows); err != nil {
		http.Error(w, "Invalid sticker pack response", 502)
		return
	}
	items := make([]zaloPackSticker, 0, len(rows))
	for i := range rows {
		row := &rows[i]
		if row.ID <= 0 {
			continue
		}
		if row.CateID == 0 {
			row.CateID, _ = strconv.Atoi(packID)
		}
		item := packStickerFromDetail(row, packID, fmt.Sprintf("Sticker #%d", i+1))
		items = append(items, item)
		s.cacheStickerInfo(r.Context(), stickerInfo{
			ID:          row.ID,
			CateID:      item.CateID,
			Type:        item.StickerType,
			StaticURL:   item.URL,
			SpriteURL:   item.SpriteURL,
			TotalFrames: item.TotalFrames,
			DurationMs:  item.FrameDurationMs,
		})
	}
	if len(items) > 0 {
		stickerPackCache.mu.Lock()
		stickerPackCache.items[packID] = append([]zaloPackSticker(nil), items...)
		stickerPackCache.mu.Unlock()
	}
	httpapi.WriteJSON(w, items)
}

func (s *state) recentStickers(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	if s.db == nil {
		httpapi.WriteJSON(w, []any{})
		return
	}
	rows, err := s.db.QueryContext(r.Context(), `SELECT id,cate_id,sticker_type,static_url,sprite_url,total_frames,duration_ms,used_at
		FROM zalo_recent_stickers WHERE account=? ORDER BY used_at DESC LIMIT 40`, account)
	if err != nil {
		httpapi.WriteJSON(w, []any{})
		return
	}
	defer rows.Close()
	type recentItem struct {
		StickerID       string `json:"stickerID"`
		AttachmentID    string `json:"attachmentID"`
		MimeType        string `json:"mimeType,omitempty"`
		Width           int64  `json:"width,omitempty"`
		Height          int64  `json:"height,omitempty"`
		UpdatedAt       int64  `json:"updatedAt,omitempty"`
		CateID          int    `json:"cateID"`
		StickerType     int    `json:"stickerType"`
		URL             string `json:"url"`
		SpriteURL       string `json:"spriteURL,omitempty"`
		TotalFrames     int    `json:"totalFrames,omitempty"`
		FrameDurationMs int    `json:"frameDurationMs,omitempty"`
	}
	out := make([]recentItem, 0, 24)
	for rows.Next() {
		var id, cateID, stype, frames, dur int
		var staticURL, spriteURL string
		var usedAt int64
		if rows.Scan(&id, &cateID, &stype, &staticURL, &spriteURL, &frames, &dur, &usedAt) != nil {
			continue
		}
		out = append(out, recentItem{
			StickerID:       strconv.Itoa(id),
			AttachmentID:    strconv.Itoa(id),
			MimeType:        "image/webp",
			Width:           130,
			Height:          130,
			UpdatedAt:       usedAt,
			CateID:          cateID,
			StickerType:     stype,
			URL:             staticURL,
			SpriteURL:       spriteURL,
			TotalFrames:     frames,
			FrameDurationMs: dur,
		})
	}
	httpapi.WriteJSON(w, out)
}
