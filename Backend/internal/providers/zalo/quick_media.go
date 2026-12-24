package zalo

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

// Send only media returned by this account's quick-message list.
func (s *state) sendQuickMedia(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	if _, _, ok := parseThread(key); !ok {
		http.Error(w, "Invalid thread", 400)
		return
	}
	var in struct {
		ID int `json:"id"`
	}
	if !decode(w, r, &in) {
		return
	}
	if in.ID <= 0 {
		http.Error(w, "Invalid quick message", 400)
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
	list, err := c.GetQuickMessageList(r.Context())
	if err != nil || list == nil {
		http.Error(w, "Quick messages unavailable", 502)
		return
	}
	var urls []string
	for _, item := range list.Items {
		if item.ID != in.ID || item.Type != 1 || item.Media == nil {
			continue
		}
		for _, media := range item.Media.Items {
			if media.Type != 0 {
				continue
			}
			raw := media.HDURL
			if raw == "" {
				raw = media.NormalURL
			}
			if raw == "" {
				raw = media.RawURL
			}
			urls = append(urls, raw)
		}
		break
	}
	if len(urls) == 0 || len(urls) > 20 {
		http.Error(w, "Unsupported quick media", 400)
		return
	}
	client := &http.Client{Timeout: 30 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	sent := 0
	for _, raw := range urls {
		u, err := url.Parse(raw)
		if err != nil || !trustedCDN(u) {
			continue
		}
		req, err := http.NewRequestWithContext(r.Context(), "GET", raw, nil)
		if err != nil {
			continue
		}
		resp, err := client.Do(req)
		if err != nil {
			continue
		}
		data, readErr := io.ReadAll(io.LimitReader(resp.Body, maxZaloPhotoBytes+1))
		_ = resp.Body.Close()
		if resp.StatusCode != 200 || readErr != nil || len(data) == 0 || len(data) > maxZaloPhotoBytes {
			continue
		}
		ext := map[string]string{"image/jpeg": ".jpg", "image/png": ".png", "image/gif": ".gif", "image/webp": ".webp", "image/bmp": ".bmp"}[strings.Split(http.DetectContentType(data), ";")[0]]
		if ext == "" {
			continue
		}
		file, err := os.CreateTemp("", "zalo-quick-*"+ext)
		if err != nil {
			continue
		}
		path := file.Name()
		_, writeErr := file.Write(data)
		_ = file.Close()
		if writeErr != nil {
			_ = os.Remove(path)
			continue
		}
		body, _ := json.Marshal(map[string]string{"filePath": path, "caption": ""})
		request := r.Clone(r.Context())
		request.Body = io.NopCloser(bytes.NewReader(body))
		request.Header = r.Header.Clone()
		request.Header.Set("Content-Type", "application/json")
		recorder := &quickPhotoResponse{header: make(http.Header)}
		s.sendPhoto(recorder, request)
		_ = os.Remove(path)
		if recorder.status == 200 {
			sent++
		}
	}
	httpapi.WriteJSON(w, map[string]any{"state": "sent", "sent": sent, "failed": len(urls) - sent})
}

type quickPhotoResponse struct {
	header http.Header
	status int
}

func (w *quickPhotoResponse) Header() http.Header { return w.header }
func (w *quickPhotoResponse) WriteHeader(status int) {
	if w.status == 0 {
		w.status = status
	}
}
func (w *quickPhotoResponse) Write(b []byte) (int, error) {
	if w.status == 0 {
		w.status = 200
	}
	return len(b), nil
}
