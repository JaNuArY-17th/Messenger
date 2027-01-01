package zalo

import (
	"bytes"
	"encoding/json"
	"image"
	_ "image/png"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

// sendCustomSticker sends a locally created transparent PNG custom sticker as a
// photo message via Zalo's UploadAttachment + photo_original/send pipeline.
func (s *state) sendCustomSticker(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	threadID, typ, ok := parseThread(key)
	var in struct {
		FilePath string `json:"filePath"`
		Width    int    `json:"width"`
		Height   int    `json:"height"`
	}
	if !decode(w, r, &in) {
		return
	}
	if !ok {
		http.Error(w, "Invalid custom sticker request", 400)
		return
	}
	filePath, _, pathErr := s.resolveSafeUploadFile(in.FilePath, 10*1024*1024)
	if pathErr != nil {
		http.Error(w, "Sticker file unavailable or too large", 400)
		return
	}
	ext := strings.ToLower(filepath.Ext(filePath))
	if ext != ".png" && ext != ".webp" {
		http.Error(w, "Unsupported sticker format", 400)
		return
	}
	data, err := os.ReadFile(filePath)
	if err != nil || len(data) == 0 {
		http.Error(w, "Could not read sticker file", 400)
		return
	}
	wPx, hPx := in.Width, in.Height
	if cfg, _, err := image.DecodeConfig(bytes.NewReader(data)); err == nil && cfg.Width > 0 && cfg.Height > 0 {
		wPx, hPx = cfg.Width, cfg.Height
	}
	if wPx <= 0 || hPx <= 0 {
		wPx, hPx = 512, 512
	}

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

	up, err := c.UploadAttachment(r.Context(), threadID, typ, model.NewStringAttachment(filePath))
	if err != nil || len(up) == 0 || up[0].Image == nil || up[0].Image.PhotoID == "" {
		http.Error(w, "Custom sticker upload failed", 502)
		return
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
		p["grid"] = threadID
		p["visibility"] = 0
	} else {
		p["toid"] = threadID
	}
	resp, err := servicePostRequest(r.Context(), sc, "file", sendPath, p)
	if err != nil {
		http.Error(w, "Custom sticker send failed", 502)
		return
	}
	var parsed struct {
		MsgID any `json:"msgId"`
	}
	dec := json.NewDecoder(bytes.NewReader(resp))
	dec.UseNumber()
	_ = dec.Decode(&parsed)
	var msgID string
	switch v := parsed.MsgID.(type) {
	case string:
		msgID = strings.TrimSpace(v)
	case json.Number:
		if s := strings.TrimSpace(v.String()); s != "" && s != "0" {
			msgID = s
		}
	case float64:
		if v > 0 {
			msgID = strconv.FormatInt(int64(v), 10)
		}
	}
	if msgID == "" {
		msgID = "local-custom-sticker-" + strconv.FormatInt(cid, 10)
	}
	if s.db != nil {
		now := time.Now().UnixMilli()
		aspect := 1.0
		if hPx > 0 {
			aspect = float64(wPx) / float64(hPx)
		}
		att := attachment{
			ID:          msgID,
			Kind:        "image",
			URL:         img.NormalURL,
			PreviewURL:  img.ThumbURL,
			Title:       "Sticker",
			AspectRatio: aspect,
		}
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
