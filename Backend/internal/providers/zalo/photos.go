package zalo

import (
	"bytes"
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"image"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/amrakk/zcago"
	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

const maxZaloPhotoBytes = 50 << 20

func isSupportedZaloImageExt(ext string) bool {
	switch strings.ToLower(strings.TrimPrefix(ext, ".")) {
	case "png", "jpg", "jpeg", "webp", "gif", "bmp":
		return true
	default:
		return false
	}
}

func decodeImageDimensions(data []byte) (int, int) {
	cfg, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || cfg.Width <= 0 || cfg.Height <= 0 {
		return 800, 600
	}
	return cfg.Width, cfg.Height
}

func (s *state) sendPhoto(w http.ResponseWriter, r *http.Request) {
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
	sc, err := c.GetContext()
	if err != nil {
		http.Error(w, "Not signed in", 401)
		return
	}

	var (
		uploadPath string
		cleanup    func()
		caption    string
		width      int
		height     int
		totalSize  int64
	)
	ct := strings.ToLower(r.Header.Get("Content-Type"))
	if strings.HasPrefix(ct, "multipart/form-data") {
		if err := r.ParseMultipartForm(maxZaloPhotoBytes); err != nil {
			http.Error(w, "Invalid multipart photo", 400)
			return
		}
		file, hdr, err := r.FormFile("file")
		if err != nil {
			http.Error(w, "Missing photo file", 400)
			return
		}
		defer file.Close()
		caption = strings.TrimSpace(r.FormValue("caption"))
		data, err := io.ReadAll(io.LimitReader(file, maxZaloPhotoBytes+1))
		if err != nil || len(data) == 0 {
			http.Error(w, "Empty photo file", 400)
			return
		}
		if len(data) > maxZaloPhotoBytes {
			http.Error(w, "Photo exceeds 50 MB limit", 400)
			return
		}
		ext := filepath.Ext(hdr.Filename)
		if ext == "" {
			ext = ".jpg"
		}
		if !isSupportedZaloImageExt(ext) {
			http.Error(w, "Unsupported image format", 400)
			return
		}
		width, height = decodeImageDimensions(data)
		totalSize = int64(len(data))
		tmp, err := os.CreateTemp("", "zalo-photo-*"+strings.ToLower(ext))
		if err != nil {
			http.Error(w, "Failed to stage photo", 500)
			return
		}
		tmpPath := tmp.Name()
		if _, err := tmp.Write(data); err != nil {
			_ = tmp.Close()
			_ = os.Remove(tmpPath)
			http.Error(w, "Failed to stage photo", 500)
			return
		}
		_ = tmp.Close()
		uploadPath = tmpPath
		cleanup = func() { _ = os.Remove(tmpPath) }
	} else {
		var in struct {
			FilePath string `json:"filePath"`
			Caption  string `json:"caption"`
		}
		if !decode(w, r, &in) {
			return
		}
		uploadPath = strings.TrimSpace(in.FilePath)
		caption = strings.TrimSpace(in.Caption)
		if uploadPath == "" {
			http.Error(w, "Invalid upload request", 400)
			return
		}
		ext := filepath.Ext(uploadPath)
		if !isSupportedZaloImageExt(ext) {
			s.sendUploadedAsyncFile(w, r, c, account, key, threadID, typ, uploadPath)
			return
		}
		info, err := os.Stat(uploadPath)
		if err != nil || info.Size() <= 0 || info.Size() > maxZaloPhotoBytes {
			http.Error(w, "Invalid photo file", 400)
			return
		}
		totalSize = info.Size()
		if raw, err := os.ReadFile(uploadPath); err == nil {
			width, height = decodeImageDimensions(raw)
		} else {
			width, height = 800, 600
		}
		cleanup = func() {}
	}
	defer cleanup()

	uploaded, err := c.UploadAttachment(r.Context(), threadID, typ, model.NewStringAttachment(uploadPath))
	if err != nil {
		log.Printf("zalo photo upload failed: %v", err)
		http.Error(w, "Photo upload failed: "+err.Error(), 502)
		return
	}
	if len(uploaded) == 0 || uploaded[0].Image == nil || uploaded[0].Image.PhotoID == "" || uploaded[0].Image.NormalURL == "" {
		log.Printf("zalo photo upload returned incomplete response: count=%d", len(uploaded))
		http.Error(w, "Photo upload failed: incomplete response", 502)
		return
	}
	up := uploaded[0].Image
	if up.Width > 0 {
		width = up.Width
	}
	if up.Height > 0 {
		height = up.Height
	}
	if up.HDSize > 0 {
		totalSize = up.HDSize
	} else if uploaded[0].TotalSize > 0 {
		totalSize = uploaded[0].TotalSize
	}
	hdURL := up.HDURL
	if hdURL == "" {
		hdURL = up.NormalURL
	}
	thumbURL := up.ThumbURL
	if thumbURL == "" {
		thumbURL = up.NormalURL
	}

	clientID := time.Now().UnixMilli()
	var photoIDVal any = up.PhotoID
	if n, err := strconv.ParseInt(up.PhotoID, 10, 64); err == nil {
		photoIDVal = n
	}
	payload := map[string]any{
		"photoId":   photoIDVal,
		"clientId":  clientID,
		"desc":      caption,
		"width":     width,
		"height":    height,
		"rawUrl":    up.NormalURL,
		"hdUrl":     hdURL,
		"thumbUrl":  thumbURL,
		"oriUrl":    up.NormalURL,
		"normalUrl": up.NormalURL,
		"hdSize":    totalSize,
		"zsource":   -1,
		"jcp":       `{"convertible":true}`,
		"imei":      sc.IMEI(),
	}
	sendPath := "/api/message/photo_original/send"
	if typ == model.ThreadTypeGroup {
		sendPath = "/api/group/photo_original/send"
		payload["grid"] = threadID
		payload["visibility"] = 0
	} else {
		payload["toid"] = threadID
	}
	rawResp, err := servicePostRequest(r.Context(), sc, "file", sendPath, payload)
	if err != nil {
		log.Printf("zalo photo send failed: %v", err)
		http.Error(w, "Photo send failed: "+err.Error(), 502)
		return
	}
	var sendResp struct {
		MsgID any `json:"msgId"`
	}
	_ = json.Unmarshal(rawResp, &sendResp)
	msgID := fmt.Sprintf("local-photo-%d", clientID)
	if sendResp.MsgID != nil {
		s := strings.TrimSpace(fmt.Sprint(sendResp.MsgID))
		if s != "" && s != "<nil>" && s != "0" {
			msgID = s
		}
	}

	ratio := 1.0
	if width > 0 && height > 0 {
		ratio = float64(width) / float64(height)
	}
	att := attachment{
		ID:          msgID,
		Kind:        "image",
		URL:         hdURL,
		PreviewURL:  thumbURL,
		AspectRatio: ratio,
	}
	if s.db != nil {
		now := time.Now().UnixMilli()
		snippet := caption
		if snippet == "" {
			snippet = "[Photo]"
		}
		if tx, err := s.db.BeginTx(r.Context(), nil); err == nil {
			_, _ = tx.Exec("INSERT OR REPLACE INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES(?,?,?,?,?,?,?,?,0)", account, key, msgID, account, "You", caption, now, 1)
			if rawAtt, e := json.Marshal([]attachment{att}); e == nil {
				_, _ = tx.Exec("INSERT OR REPLACE INTO zalo_message_media VALUES(?,?,?,?)", account, key, msgID, string(rawAtt))
			}
			_, _ = tx.Exec("UPDATE zalo_threads SET snippet=?, updated=MAX(updated,?) WHERE account=? AND id=?", snippet, now, account, key)
			_ = tx.Commit()
		}
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{
		"state":       "sent",
		"messageID":   msgID,
		"url":         hdURL,
		"previewURL":  thumbURL,
		"aspectRatio": ratio,
	})
}

func isZaloVideoExt(ext string) bool {
	switch strings.ToLower(strings.TrimPrefix(ext, ".")) {
	case "mp4", "mov", "mkv", "webm", "avi":
		return true
	default:
		return false
	}
}

func (s *state) sendAttachmentFile(w http.ResponseWriter, r *http.Request) {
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
	var in struct {
		FilePath string `json:"filePath"`
	}
	if !decode(w, r, &in) || strings.TrimSpace(in.FilePath) == "" {
		http.Error(w, "Invalid file request", 400)
		return
	}
	path := strings.TrimSpace(in.FilePath)
	s.sendUploadedAsyncFile(w, r, c, account, key, threadID, typ, path)
}

func (s *state) sendUploadedAsyncFile(w http.ResponseWriter, r *http.Request, c zcago.API, account, key, threadID string, typ model.ThreadType, uploadPath string) {
	sc, err := c.GetContext()
	if err != nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	info, err := os.Stat(uploadPath)
	if err != nil || info.Size() <= 0 || info.Size() > maxZaloPhotoBytes {
		http.Error(w, "Invalid file", 400)
		return
	}
	rawBytes, err := os.ReadFile(uploadPath)
	if err != nil {
		http.Error(w, "Failed to read file", 500)
		return
	}
	sum := md5.Sum(rawBytes)
	checksum := hex.EncodeToString(sum[:])
	fileName := filepath.Base(uploadPath)
	ext := strings.ToLower(strings.TrimPrefix(filepath.Ext(uploadPath), "."))
	totalSize := info.Size()

	uploaded, err := c.UploadAttachment(r.Context(), threadID, typ, model.NewStringAttachment(uploadPath))
	if err != nil || len(uploaded) == 0 || uploaded[0].File == nil || uploaded[0].File.FileID == "" {
		http.Error(w, "File upload failed", 502)
		return
	}
	f := uploaded[0].File
	clientID := time.Now().UnixMilli()
	var fidVal any = f.FileID
	if n, err := strconv.ParseInt(f.FileID, 10, 64); err == nil {
		fidVal = n
	}
	fType := 1
	kind := "file"
	snippet := "[File] " + fileName
	if isZaloVideoExt(ext) {
		fType = 2
		kind = "video"
		snippet = "[Video]"
	}
	payload := map[string]any{
		"fileId":      fidVal,
		"checksum":    checksum,
		"checksumSha": "",
		"extension":   ext,
		"totalSize":   totalSize,
		"fileName":    fileName,
		"clientId":    clientID,
		"fType":       fType,
		"fileCount":   0,
		"fdata":       "{}",
		"imei":        sc.IMEI(),
	}
	if f.FileURL != "" {
		payload["fileUrl"] = f.FileURL
	}
	sendPath := "/api/message/asyncfile/msg"
	if typ == model.ThreadTypeGroup {
		sendPath = "/api/group/asyncfile/msg"
		payload["grid"] = threadID
	} else {
		payload["toid"] = threadID
	}
	rawResp, err := servicePostRequest(r.Context(), sc, "file", sendPath, payload)
	if err != nil {
		http.Error(w, "File send failed", 502)
		return
	}
	var sendResp struct {
		MsgID any `json:"msgId"`
	}
	_ = json.Unmarshal(rawResp, &sendResp)
	msgID := fmt.Sprintf("local-file-%d", clientID)
	if sendResp.MsgID != nil {
		sID := strings.TrimSpace(fmt.Sprint(sendResp.MsgID))
		if sID != "" && sID != "<nil>" && sID != "0" {
			msgID = sID
		}
	}
	att := attachment{
		ID:       msgID,
		Kind:     kind,
		URL:      f.FileURL,
		Title:    fileName,
		FileSize: totalSize,
	}
	if s.db != nil {
		now := time.Now().UnixMilli()
		if tx, err := s.db.BeginTx(r.Context(), nil); err == nil {
			_, _ = tx.Exec("INSERT OR REPLACE INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES(?,?,?,?,?,?,?,?,0)", account, key, msgID, account, "You", "", now, 1)
			if rawAtt, e := json.Marshal([]attachment{att}); e == nil {
				_, _ = tx.Exec("INSERT OR REPLACE INTO zalo_message_media VALUES(?,?,?,?)", account, key, msgID, string(rawAtt))
			}
			_, _ = tx.Exec("UPDATE zalo_threads SET snippet=?, updated=MAX(updated,?) WHERE account=? AND id=?", snippet, now, account, key)
			_ = tx.Commit()
		}
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{
		"state":     "sent",
		"messageID": msgID,
		"url":       f.FileURL,
	})
}
