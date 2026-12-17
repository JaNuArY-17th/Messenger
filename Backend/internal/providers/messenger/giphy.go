package messenger

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

type giphyCatalog struct {
	mu      sync.Mutex
	owner   int64
	expires time.Time
	items   map[string]giphyEntry
}

type giphyEntry struct {
	ID         string `json:"id"`
	Title      string `json:"title"`
	Width      int    `json:"width"`
	Height     int    `json:"height"`
	previewURL string
	mediaURL   string
}

type giphyRendition struct {
	URL    string `json:"url"`
	Width  string `json:"width"`
	Height string `json:"height"`
}

func validGiphyID(id string) bool {
	if len(id) == 0 || len(id) > 80 {
		return false
	}
	for _, c := range id {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9') {
			return false
		}
	}
	return true
}

func validGiphyMediaURL(raw string) bool {
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.User != nil || u.Port() != "" {
		return false
	}
	host := strings.ToLower(u.Hostname())
	return host == "media.giphy.com" || (strings.HasPrefix(host, "media") && strings.HasSuffix(host, ".giphy.com"))
}

var giphyHTTP = &http.Client{
	Timeout: 30 * time.Second,
	CheckRedirect: func(req *http.Request, via []*http.Request) error {
		if len(via) >= 4 || !validGiphyMediaURL(req.URL.String()) {
			return errors.New("invalid GIPHY redirect")
		}
		return nil
	},
}

var giphyAPIHTTP = &http.Client{
	Timeout: 30 * time.Second,
	CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
		return http.ErrUseLastResponse
	},
}

func fetchGiphyMedia(ctx context.Context, raw string) ([]byte, string, error) {
	if !validGiphyMediaURL(raw) {
		return nil, "", errors.New("invalid GIPHY media URL")
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, raw, nil)
	if err != nil {
		return nil, "", err
	}
	resp, err := giphyHTTP.Do(req)
	if err != nil {
		return nil, "", errors.New("GIPHY media download failed")
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, "", errors.New("GIPHY media unavailable")
	}
	const limit = 50 * 1024 * 1024
	data, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	if err != nil || len(data) > limit || len(data) == 0 {
		return nil, "", errors.New("invalid GIPHY media")
	}
	return data, http.DetectContentType(data), nil
}

func (s *messengerRuntime) giphyItem(id string) (giphyEntry, bool) {
	s.mu.RLock()
	owner, connected := s.userID, s.status == "connected"
	s.mu.RUnlock()
	s.giphy.mu.Lock()
	defer s.giphy.mu.Unlock()
	if !connected || owner <= 0 || s.giphy.owner != owner || time.Now().After(s.giphy.expires) {
		return giphyEntry{}, false
	}
	item, ok := s.giphy.items[id]
	return item, ok
}

func registerGiphyRoutes(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/giphy/status", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, map[string]bool{"enabled": strings.TrimSpace(os.Getenv("GIPHY_API_KEY")) != ""})
	})
	mux.HandleFunc("GET /v1/giphy/search", func(w http.ResponseWriter, r *http.Request) {
		key := strings.TrimSpace(os.Getenv("GIPHY_API_KEY"))
		state.mu.RLock()
		owner, connected := state.userID, state.status == "connected"
		state.mu.RUnlock()
		if key == "" || !connected || owner <= 0 {
			http.Error(w, "GIPHY is unavailable", http.StatusServiceUnavailable)
			return
		}
		query := strings.TrimSpace(r.URL.Query().Get("q"))
		if len([]rune(query)) < 2 || len([]rune(query)) > 50 {
			http.Error(w, "Search must contain 2 to 50 characters", http.StatusBadRequest)
			return
		}
		params := url.Values{"api_key": {key}, "q": {query}, "limit": {"40"}, "rating": {"pg-13"}}
		req, err := http.NewRequestWithContext(r.Context(), http.MethodGet, "https://api.giphy.com/v1/gifs/search?"+params.Encode(), nil)
		if err != nil {
			http.Error(w, "GIPHY search failed", http.StatusBadGateway)
			return
		}
		resp, err := giphyAPIHTTP.Do(req)
		if err != nil {
			http.Error(w, "GIPHY search failed", http.StatusBadGateway)
			return
		}
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			http.Error(w, "GIPHY search failed", http.StatusBadGateway)
			return
		}
		var result struct {
			Data []struct {
				ID     string `json:"id"`
				Title  string `json:"title"`
				Images struct {
					Preview   giphyRendition `json:"fixed_width_small_still"`
					Downsized giphyRendition `json:"downsized"`
					Original  giphyRendition `json:"original"`
				} `json:"images"`
			} `json:"data"`
		}
		if err := json.NewDecoder(io.LimitReader(resp.Body, 4*1024*1024)).Decode(&result); err != nil {
			http.Error(w, "Invalid GIPHY response", http.StatusBadGateway)
			return
		}
		items := make([]giphyEntry, 0, len(result.Data))
		cached := make(map[string]giphyEntry)
		for _, gif := range result.Data {
			media := gif.Images.Downsized
			if !validGiphyMediaURL(media.URL) {
				media = gif.Images.Original
			}
			if !validGiphyID(gif.ID) || !validGiphyMediaURL(media.URL) || !validGiphyMediaURL(gif.Images.Preview.URL) {
				continue
			}
			width, _ := strconv.Atoi(media.Width)
			height, _ := strconv.Atoi(media.Height)
			item := giphyEntry{gif.ID, gif.Title, width, height, gif.Images.Preview.URL, media.URL}
			items = append(items, item)
			cached[item.ID] = item
		}
		state.giphy.mu.Lock()
		if state.giphy.owner != owner || time.Now().After(state.giphy.expires) || len(state.giphy.items)+len(cached) > 1000 {
			state.giphy.items = make(map[string]giphyEntry)
		}
		for id, item := range cached {
			state.giphy.items[id] = item
		}
		state.giphy.owner, state.giphy.expires = owner, time.Now().Add(15*time.Minute)
		state.giphy.mu.Unlock()
		writeJSON(w, items)
	})
	mux.HandleFunc("GET /v1/giphy/gifs/{id}/preview", func(w http.ResponseWriter, r *http.Request) {
		item, ok := state.giphyItem(r.PathValue("id"))
		if !ok {
			http.NotFound(w, r)
			return
		}
		data, mime, err := fetchGiphyMedia(r.Context(), item.previewURL)
		if err != nil || !strings.HasPrefix(mime, "image/") {
			http.Error(w, "GIPHY preview unavailable", http.StatusBadGateway)
			return
		}
		writeMedia(w, data, mime)
	})
}
