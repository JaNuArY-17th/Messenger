package messenger

import (
	"context"
	"errors"
	"net/http"
	"strings"
	"sync"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix"
)

// Catalog entries are scoped to the signed-in account. URLs are only accepted
// from the Messenger tray and pack responses.
type stickerPackCache struct {
	mu       sync.Mutex
	owner    int64
	expires  time.Time
	packs    []messagix.StickerPack
	contents map[string][]messagix.Sticker
}

type stickerPackItem struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

type packStickerItem struct {
	PackID    string `json:"packID"`
	StickerID string `json:"stickerID"`
	Label     string `json:"label"`
	URL       string `json:"url"`
	Width     int    `json:"width"`
	Height    int    `json:"height"`
}

func (s *messengerRuntime) stickerSession() (*messagix.Client, int64, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.client == nil || s.status != "connected" || s.userID <= 0 {
		return nil, 0, errors.New("Messenger is not connected")
	}
	return s.client, s.userID, nil
}

func (s *messengerRuntime) fetchStickerPacks(ctx context.Context, client *messagix.Client, owner int64) ([]messagix.StickerPack, error) {
	cache := &s.stickerPacks
	cache.mu.Lock()
	if cache.owner == owner && time.Now().Before(cache.expires) {
		packs := cache.packs
		cache.mu.Unlock()
		return packs, nil
	}
	cache.mu.Unlock()
	packs, err := client.FetchStickerTray(ctx)
	if err != nil {
		return nil, err
	}
	cache.mu.Lock()
	cache.owner, cache.expires, cache.packs = owner, time.Now().Add(5*time.Minute), packs
	cache.contents = make(map[string][]messagix.Sticker)
	cache.mu.Unlock()
	return packs, nil
}

func (s *messengerRuntime) fetchStickerPack(ctx context.Context, client *messagix.Client, owner int64, id string) ([]messagix.Sticker, error) {
	packs, err := s.fetchStickerPacks(ctx, client, owner)
	if err != nil {
		return nil, err
	}
	allowed := false
	for _, pack := range packs {
		if pack.ID == id {
			allowed = true
			break
		}
	}
	if !allowed {
		return nil, errStickerPackUnavailable
	}
	cache := &s.stickerPacks
	cache.mu.Lock()
	if cache.owner == owner {
		if stickers, ok := cache.contents[id]; ok {
			cache.mu.Unlock()
			return stickers, nil
		}
	}
	cache.mu.Unlock()
	stickers, err := client.FetchStickerPack(ctx, id)
	if err != nil {
		return nil, err
	}
	cache.mu.Lock()
	if cache.owner == owner {
		cache.contents[id] = stickers
	}
	cache.mu.Unlock()
	return stickers, nil
}

var errStickerPackUnavailable = errors.New("sticker pack is not available on this account")

func (s *messengerRuntime) cachedPackSticker(owner int64, id string) (messagix.Sticker, bool) {
	cache := &s.stickerPacks
	cache.mu.Lock()
	defer cache.mu.Unlock()
	if cache.owner != owner || !time.Now().Before(cache.expires) {
		return messagix.Sticker{}, false
	}
	for _, stickers := range cache.contents {
		for _, sticker := range stickers {
			if sticker.ID == id {
				return sticker, true
			}
		}
	}
	return messagix.Sticker{}, false
}

func packStickerResponse(packID string, stickers []messagix.Sticker) []packStickerItem {
	items := make([]packStickerItem, 0, len(stickers))
	for _, s := range stickers {
		if _, err := validateMetaMediaURL(s.URL); err != nil {
			continue
		}
		items = append(items, packStickerItem{packID, s.ID, s.Label, s.URL, s.Width, s.Height})
	}
	return items
}

func registerStickerPackRoutes(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/sticker-packs", func(w http.ResponseWriter, r *http.Request) {
		client, owner, err := state.stickerSession()
		if err != nil {
			http.Error(w, err.Error(), http.StatusServiceUnavailable)
			return
		}
		packs, err := state.fetchStickerPacks(r.Context(), client, owner)
		if err != nil {
			http.Error(w, "Sticker packs could not be loaded", http.StatusBadGateway)
			return
		}
		items := make([]stickerPackItem, 0, len(packs))
		for _, p := range packs {
			items = append(items, stickerPackItem{p.ID, p.Name})
		}
		writeJSON(w, items)
	})
	mux.HandleFunc("GET /v1/sticker-packs/{packID}", func(w http.ResponseWriter, r *http.Request) {
		client, owner, err := state.stickerSession()
		if err != nil {
			http.Error(w, err.Error(), http.StatusServiceUnavailable)
			return
		}
		stickers, err := state.fetchStickerPack(r.Context(), client, owner, r.PathValue("packID"))
		if errors.Is(err, errStickerPackUnavailable) {
			http.Error(w, err.Error(), http.StatusNotFound)
			return
		}
		if err != nil {
			http.Error(w, "Sticker pack could not be loaded", http.StatusBadGateway)
			return
		}
		writeJSON(w, packStickerResponse(r.PathValue("packID"), stickers))
	})
	mux.HandleFunc("GET /v1/sticker-search", func(w http.ResponseWriter, r *http.Request) {
		query := strings.ToLower(strings.TrimSpace(r.URL.Query().Get("q")))
		if len([]rune(query)) < 2 {
			writeJSON(w, map[string]any{"items": []packStickerItem{}, "partial": false})
			return
		}
		client, owner, err := state.stickerSession()
		if err != nil {
			http.Error(w, err.Error(), http.StatusServiceUnavailable)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 45*time.Second)
		defer cancel()
		packs, err := state.fetchStickerPacks(ctx, client, owner)
		if err != nil {
			http.Error(w, "Sticker packs could not be loaded", http.StatusBadGateway)
			return
		}
		// Search labels in the account's available packs, limiting concurrent requests.
		var mu sync.Mutex
		var wg sync.WaitGroup
		results := make([]packStickerItem, 0)
		seen := make(map[string]bool)
		failed := false
		jobs := make(chan messagix.StickerPack)
		for i := 0; i < 4; i++ {
			wg.Add(1)
			go func() {
				defer wg.Done()
				for pack := range jobs {
					stickers, fetchErr := state.fetchStickerPack(ctx, client, owner, pack.ID)
					mu.Lock()
					if fetchErr != nil {
						failed = true
					} else {
						for _, item := range packStickerResponse(pack.ID, stickers) {
							if len(results) < 200 && !seen[item.StickerID] && (strings.Contains(strings.ToLower(item.Label), query) || strings.Contains(strings.ToLower(pack.Name), query)) {
								seen[item.StickerID] = true
								results = append(results, item)
							}
						}
					}
					mu.Unlock()
				}
			}()
		}
		for _, pack := range packs {
			select {
			case jobs <- pack:
			case <-ctx.Done():
			}
			if ctx.Err() != nil {
				break
			}
		}
		close(jobs)
		wg.Wait()
		failed = failed || ctx.Err() != nil
		if failed && len(results) == 0 {
			http.Error(w, "Sticker search could not be completed", http.StatusBadGateway)
			return
		}
		writeJSON(w, struct {
			Items   []packStickerItem `json:"items"`
			Partial bool              `json:"partial"`
		}{results, failed})
	})
}
