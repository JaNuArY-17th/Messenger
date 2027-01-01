package zalo

import (
	"context"
	"encoding/json"
	"fmt"
	"image"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"log"
	"net/http"
	"net/url"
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

// The SDK classifies GIF and BMP as async files, not photo uploads.
func requiresFileUpload(path string) bool {
	switch strings.ToLower(filepath.Ext(path)) {
	case ".gif", ".bmp":
		return true
	}
	return false
}

func isSupportedZaloImageExt(ext string) bool {
	switch strings.ToLower(strings.TrimPrefix(ext, ".")) {
	case "png", "jpg", "jpeg", "webp", "gif", "bmp":
		return true
	default:
		return false
	}
}

var photoCDNClient = &http.Client{
	Timeout:       30 * time.Second,
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
}

// The caller owns the staged file. Close the response before starting an upload.
func downloadStagedPhoto(ctx context.Context, raw string) (string, error) {
	return downloadStagedPhotoInDir(ctx, raw, "")
}

func downloadStagedPhotoInDir(ctx context.Context, raw, dir string) (string, error) {
	u, err := url.Parse(raw)
	if err != nil || !trustedCDN(u) {
		return "", fmt.Errorf("invalid Zalo photo URL")
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, raw, nil)
	if err != nil {
		return "", err
	}
	resp, err := photoCDNClient.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK || resp.ContentLength > maxZaloPhotoBytes {
		return "", fmt.Errorf("invalid Zalo photo response")
	}
	return stageQuickImageInDir(dir, resp.Body, maxZaloPhotoBytes)
}

func photoDimensions(path string) (int, int) {
	f, err := os.Open(path)
	if err != nil {
		return 800, 600
	}
	defer f.Close()
	cfg, _, err := image.DecodeConfig(io.LimitReader(f, maxZaloPhotoBytes))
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
		totalSize  int64
	)
	ct := strings.ToLower(r.Header.Get("Content-Type"))
	if strings.HasPrefix(ct, "multipart/form-data") {
		r.Body = http.MaxBytesReader(w, r.Body, maxZaloPhotoBytes+(1<<20))
		if err := r.ParseMultipartForm(4 << 20); err != nil {
			http.Error(w, "Invalid multipart photo", 400)
			return
		}
		defer func() {
			if r.MultipartForm != nil {
				_ = r.MultipartForm.RemoveAll()
			}
		}()
		file, hdr, err := r.FormFile("file")
		if err != nil {
			http.Error(w, "Missing photo file", 400)
			return
		}
		defer file.Close()
		caption = strings.TrimSpace(r.FormValue("caption"))
		ext := filepath.Ext(hdr.Filename)
		if ext == "" {
			ext = ".jpg"
		}
		if !isSupportedZaloImageExt(ext) {
			http.Error(w, "Unsupported image format", 400)
			return
		}
		tmp, err := os.CreateTemp("", "zalo-photo-*"+strings.ToLower(ext))
		if err != nil {
			http.Error(w, "Failed to stage photo", 500)
			return
		}
		tmpPath := tmp.Name()
		written, copyErr := io.Copy(tmp, io.LimitReader(file, maxZaloPhotoBytes+1))
		closeErr := tmp.Close()
		if copyErr != nil || closeErr != nil || written == 0 {
			_ = os.Remove(tmpPath)
			http.Error(w, "Empty photo file", 400)
			return
		}
		if written > maxZaloPhotoBytes {
			_ = os.Remove(tmpPath)
			http.Error(w, "Photo exceeds 50 MB limit", 400)
			return
		}
		totalSize = written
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
		safePath, info, pathErr := s.resolveSafeUploadFile(in.FilePath, maxZaloPhotoBytes)
		if pathErr != nil {
			http.Error(w, "Invalid photo file", 400)
			return
		}
		uploadPath = safePath
		caption = strings.TrimSpace(in.Caption)
		ext := filepath.Ext(uploadPath)
		if !isSupportedZaloImageExt(ext) {
			s.sendUploadedAsyncFile(w, r, c, account, key, threadID, typ, uploadPath)
			return
		}
		totalSize = info.Size()
		cleanup = func() {}
	}
	defer cleanup()
	if requiresFileUpload(uploadPath) {
		if caption != "" {
			http.Error(w, "GIF and BMP must be sent as files without a caption", http.StatusUnsupportedMediaType)
			return
		}
		s.sendUploadedAsyncFile(w, r, c, account, key, threadID, typ, uploadPath)
		return
	}
	width, height := photoDimensions(uploadPath)

	uploaded, err := c.UploadAttachment(r.Context(), threadID, typ, model.NewStringAttachment(uploadPath))
	if err != nil {
		log.Printf("zalo photo upload failed: %v", err)
		http.Error(w, "Photo upload failed", 502)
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
		http.Error(w, "Photo send failed", 502)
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
		s.mu.RLock()
		sameAccount := s.account == account
		senderName := s.name
		s.mu.RUnlock()
		if senderName == "" {
			senderName = "You"
		}
		if sameAccount {
			now := time.Now().UnixMilli()
			snippet := caption
			if snippet == "" {
				snippet = "[Photo]"
			}
			saveCtx, saveCancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer saveCancel()
			if tx, err := s.db.BeginTx(saveCtx, nil); err == nil {
				defer tx.Rollback()
				_, _ = tx.ExecContext(saveCtx, "INSERT OR REPLACE INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES(?,?,?,?,?,?,?,?,0)", account, key, msgID, account, senderName, caption, now, 1)
				if caption != "" {
					_, _ = tx.ExecContext(saveCtx, "INSERT INTO zalo_messages_fts(account,thread,id,body) VALUES(?,?,?,?)", account, key, msgID, caption)
				}
				if rawAtt, e := json.Marshal([]attachment{att}); e == nil {
					_, _ = tx.ExecContext(saveCtx, "INSERT OR REPLACE INTO zalo_message_media VALUES(?,?,?,?)", account, key, msgID, string(rawAtt))
				}
				_, _ = tx.ExecContext(saveCtx, "UPDATE zalo_threads SET snippet=?, updated=MAX(updated,?) WHERE account=? AND id=?", snippet, now, account, key)
				_ = tx.Commit()
			}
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
	if !decode(w, r, &in) {
		return
	}
	path, _, pathErr := s.resolveSafeUploadFile(in.FilePath, maxZaloPhotoBytes)
	if pathErr != nil {
		http.Error(w, "Invalid file", 400)
		return
	}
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
		"checksum":    f.Checksum,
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
