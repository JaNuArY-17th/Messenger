package zalo

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/amrakk/zcago/api"
	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

func (s *state) searchStickers(w http.ResponseWriter, r *http.Request) {
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	if q == "" || len(q) > 100 {
		httpapi.WriteJSON(w, map[string]any{"items": []zaloPackSticker{}, "partial": false})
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
	suggestions, err := c.GetStickers(r.Context(), q)
	if err != nil {
		http.Error(w, "Sticker search failed", 502)
		return
	}
	if suggestions == nil || len(suggestions.SuggSticker) == 0 {
		httpapi.WriteJSON(w, map[string]any{"items": []zaloPackSticker{}, "partial": false})
		return
	}
	ids := make([]int, 0, min(len(suggestions.SuggSticker), 24))
	for _, st := range suggestions.SuggSticker {
		if len(ids) >= 24 {
			break
		}
		if st.StickerID > 0 {
			ids = append(ids, st.StickerID)
		}
	}
	items := make([]zaloPackSticker, 0, min(len(ids), 20))
	for _, id := range ids {
		if len(items) >= 20 {
			break
		}
		if d, e := c.GetStickerDetail(r.Context(), id); e == nil && d != nil {
			item := packStickerFromDetail(d, "", "")
			items = append(items, item)
			s.cacheStickerInfo(r.Context(), stickerInfo{
				ID:          d.ID,
				CateID:      item.CateID,
				Type:        item.StickerType,
				StaticURL:   item.URL,
				SpriteURL:   item.SpriteURL,
				TotalFrames: item.TotalFrames,
				DurationMs:  item.FrameDurationMs,
			})
		}
	}
	httpapi.WriteJSON(w, map[string]any{"items": items, "partial": len(suggestions.SuggSticker) > len(items)})
}

func (s *state) sendSticker(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	threadID, typ, ok := parseThread(key)
	var in struct {
		ReplyTo         string `json:"replyTo"`
		ID              int    `json:"id"`
		CateID          int    `json:"cateID"`
		Type            int    `json:"type"`
		URL             string `json:"url"`
		SpriteURL       string `json:"spriteURL"`
		TotalFrames     int    `json:"totalFrames"`
		FrameDurationMs int    `json:"frameDurationMs"`
	}
	if !decode(w, r, &in) {
		return
	}
	if in.ReplyTo != "" {
		http.Error(w, "Zalo does not support sending stickers with a reply through the current protocol", http.StatusUnprocessableEntity)
		return
	}
	if !ok || in.ID <= 0 {
		http.Error(w, "Invalid sticker", 400)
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
	if in.Type == 0 {
		in.Type = 7
	}
	resp, err := c.SendSticker(r.Context(), threadID, typ, api.SendStickerPayload{ID: in.ID, CateID: in.CateID, Type: in.Type})
	if err != nil {
		http.Error(w, "Sticker send failed", 502)
		return
	}
	msgID := ""
	if resp != nil {
		msgID = resp.MsgID
	}
	if msgID == "" {
		msgID = fmt.Sprintf("local-sticker-%d", time.Now().UnixMilli())
	}
	info := s.enrichStickerInfo(r.Context(), stickerInfo{
		ID:          in.ID,
		CateID:      in.CateID,
		Type:        in.Type,
		StaticURL:   stickerStaticURL(in.CateID, in.ID, in.URL),
		SpriteURL:   sanitizeStickerSpriteURL(in.SpriteURL),
		TotalFrames: in.TotalFrames,
		DurationMs:  in.FrameDurationMs,
	})
	if info.SpriteURL == "" && in.ID > 0 && in.CateID > 0 {
		if d, e := c.GetStickerDetail(r.Context(), in.ID); e == nil && d != nil {
			ps := packStickerFromDetail(d, "", "")
			info.StaticURL = ps.URL
			info.SpriteURL = ps.SpriteURL
			info.TotalFrames = ps.TotalFrames
			info.DurationMs = ps.FrameDurationMs
		}
	}
	s.recordRecentSticker(r.Context(), account, info)
	if s.db != nil {
		now := time.Now().UnixMilli()
		att := stickerAttachment(msgID, info)
		if tx, err := s.db.BeginTx(r.Context(), nil); err == nil {
			_, _ = tx.Exec("INSERT OR REPLACE INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES(?,?,?,?,?,?,?,?,0)", account, key, msgID, account, "You", "", now, 1)
			if rawAtt, e := json.Marshal([]attachment{att}); e == nil {
				_, _ = tx.Exec("INSERT OR REPLACE INTO zalo_message_media VALUES(?,?,?,?)", account, key, msgID, string(rawAtt))
			}
			_, _ = tx.Exec("UPDATE zalo_threads SET snippet='[Sticker]', updated=MAX(updated,?) WHERE account=? AND id=?", now, account, key)
			_ = tx.Commit()
		}
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "sent", "messageID": msgID})
}

func (s *state) sendCard(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	threadID, typ, ok := parseThread(key)
	var in struct {
		UserID      string `json:"userID"`
		PhoneNumber string `json:"phoneNumber"`
	}
	if !decode(w, r, &in) {
		return
	}
	if !ok || in.UserID == "" {
		http.Error(w, "Invalid contact card", 400)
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
	resp, err := c.SendCard(r.Context(), threadID, typ, api.SendCardOptions{UserID: in.UserID, PhoneNumber: in.PhoneNumber})
	if err != nil {
		http.Error(w, "Card send failed", 502)
		return
	}
	msgID := ""
	if resp != nil && resp.MsgID > 0 {
		msgID = strconv.Itoa(resp.MsgID)
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "sent", "messageID": msgID})
}

func (s *state) forwardMessage(w http.ResponseWriter, r *http.Request) {
	var in struct {
		FromThread string   `json:"fromThread"`
		MessageID  string   `json:"messageID"`
		ToThreads  []string `json:"toThreads"`
	}
	if !decode(w, r, &in) {
		return
	}
	if in.FromThread == "" || in.MessageID == "" || len(in.ToThreads) == 0 || len(in.ToThreads) > 20 {
		http.Error(w, "Invalid forward request", 400)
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
	var body string
	if err := s.db.QueryRowContext(r.Context(), "SELECT body FROM zalo_messages WHERE account=? AND thread=? AND id=?", account, in.FromThread, in.MessageID).Scan(&body); err != nil {
		http.Error(w, "Source message not found", 404)
		return
	}
	if strings.TrimSpace(body) == "" {
		// Try forwarding image attachment via download -> UploadAttachment -> photo_original/send.
		var rawMedia string
		if s.db.QueryRowContext(r.Context(), "SELECT attachments FROM zalo_message_media WHERE account=? AND thread=? AND message=?", account, in.FromThread, in.MessageID).Scan(&rawMedia) == nil {
			var atts []attachment
			if json.Unmarshal([]byte(rawMedia), &atts) == nil && len(atts) > 0 && atts[0].Kind == "image" && atts[0].URL != "" {
				if parsed, err := url.Parse(atts[0].URL); err == nil && trustedCDN(parsed) {
					if sc, ctxErr := c.GetContext(); ctxErr == nil {
						req, err := http.NewRequestWithContext(r.Context(), http.MethodGet, atts[0].URL, nil)
						if err == nil {
							client := &http.Client{
								Timeout:       30 * time.Second,
								CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
							}
							if resp, err := client.Do(req); err == nil {
								var data []byte
								var readErr error
								if resp.StatusCode == 200 {
									data, readErr = io.ReadAll(io.LimitReader(resp.Body, maxZaloPhotoBytes+1))
								}
								_ = resp.Body.Close()
								if resp.StatusCode == 200 && readErr == nil && len(data) > 0 && len(data) <= maxZaloPhotoBytes {
									ext := filepath.Ext(parsed.Path)
									if !isSupportedZaloImageExt(ext) {
										ext = ".jpg"
									}
									tmp, tmpErr := os.CreateTemp("", "zalo-fwd-*"+strings.ToLower(ext))
									if tmpErr == nil {
										tmpPath := tmp.Name()
										_, _ = tmp.Write(data)
										_ = tmp.Close()
										defer os.Remove(tmpPath)
										wPx, hPx := decodeImageDimensions(data)
										succeeded, failed := 0, 0
										for _, t := range in.ToThreads {
											tid, typ, ok := parseThread(t)
											if !ok {
												failed++
												continue
											}
											up, err := c.UploadAttachment(r.Context(), tid, typ, model.NewStringAttachment(tmpPath))
											if err != nil || len(up) == 0 || up[0].Image == nil || up[0].Image.PhotoID == "" {
												failed++
												continue
											}
											img := up[0].Image
											cid := time.Now().UnixMilli()
											var pid any = img.PhotoID
											if n, e := strconv.ParseInt(img.PhotoID, 10, 64); e == nil {
												pid = n
											}
											p := map[string]any{
												"photoId":   pid,
												"clientId":  cid,
												"desc":      "",
												"width":     wPx,
												"height":    hPx,
												"rawUrl":    img.NormalURL,
												"hdUrl":     img.HDURL,
												"thumbUrl":  img.ThumbURL,
												"oriUrl":    img.NormalURL,
												"normalUrl": img.NormalURL,
												"hdSize":    int64(len(data)),
												"zsource":   -1,
												"jcp":       `{"convertible":true}`,
												"imei":      sc.IMEI(),
											}
											sendPath := "/api/message/photo_original/send"
											if typ == model.ThreadTypeGroup {
												sendPath = "/api/group/photo_original/send"
												p["grid"] = tid
												p["visibility"] = 0
											} else {
												p["toid"] = tid
											}
											if _, err := servicePostRequest(r.Context(), sc, "file", sendPath, p); err == nil {
												succeeded++
											} else {
												failed++
											}
										}
										s.revision.Add(1)
										httpapi.WriteJSON(w, map[string]any{"state": "ok", "succeeded": succeeded, "failed": failed})
										return
									}
								}
							} else if resp != nil {
								_ = resp.Body.Close()
							}
						}
					}
				}
			}
		}
		http.Error(w, "Only text or image messages can be forwarded", 400)
		return
	}
	userTargets := []string{}
	groupTargets := []string{}
	for _, t := range in.ToThreads {
		id, typ, ok := parseThread(t)
		if !ok {
			continue
		}
		if typ == model.ThreadTypeGroup {
			groupTargets = append(groupTargets, id)
		} else {
			userTargets = append(userTargets, id)
		}
	}
	payload := api.ForwardMessagePayload{Message: body}
	if ref, err := s.messageWireRef(r.Context(), account, in.FromThread, in.MessageID); err == nil && ref.MsgID != "" {
		payload.Reference = &api.ForwardMessageReference{ID: ref.MsgID, TS: int(ref.TS), LogSrcType: 1, FwLvl: 1}
	}
	succeeded := 0
	failed := 0
	if len(userTargets) > 0 {
		resp, err := c.ForwardMessage(r.Context(), userTargets, model.ThreadTypeUser, payload)
		if err != nil {
			failed += len(userTargets)
		} else if resp != nil {
			succeeded += len(resp.Success)
			failed += len(resp.Fail)
		}
	}
	if len(groupTargets) > 0 {
		resp, err := c.ForwardMessage(r.Context(), groupTargets, model.ThreadTypeGroup, payload)
		if err != nil {
			failed += len(groupTargets)
		} else if resp != nil {
			succeeded += len(resp.Success)
			failed += len(resp.Fail)
		}
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{"state": "ok", "succeeded": succeeded, "failed": failed})
}

func (s *state) uploadAttachment(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	threadID, typ, ok := parseThread(key)
	var in struct {
		FilePath string `json:"filePath"`
	}
	if !decode(w, r, &in) {
		return
	}
	if !ok || strings.TrimSpace(in.FilePath) == "" {
		http.Error(w, "Invalid upload request", 400)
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
	res, err := c.UploadAttachment(r.Context(), threadID, typ, model.NewStringAttachment(in.FilePath))
	if err != nil {
		http.Error(w, "Upload failed", 502)
		return
	}
	httpapi.WriteJSON(w, map[string]any{"state": "uploaded", "items": res})
}
