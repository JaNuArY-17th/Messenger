package zalo

import (
	"context"
	"encoding/json"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

type customStickerPack struct {
	CategoryID  int    `json:"cate_id"`
	Name        string `json:"name"`
	StickerIDs  []int  `json:"sticker_ids"`
	StickerType int    `json:"sticker_type"`
}

func validCustomPacks(packs []customStickerPack) bool {
	if len(packs) > 30 {
		return false
	}
	seen := map[int]bool{}
	for i := range packs {
		p := &packs[i]
		p.Name = strings.TrimSpace(p.Name)
		if p.CategoryID <= 0 || seen[p.CategoryID] || p.Name == "" || utf8.RuneCountInString(p.Name) > 100 || len(p.StickerIDs) == 0 || len(p.StickerIDs) > 100 {
			return false
		}
		seen[p.CategoryID] = true
		if p.StickerType == 0 {
			p.StickerType = 7
		}
		if p.StickerType < 1 || p.StickerType > 255 {
			return false
		}
		ids := map[int]bool{}
		for _, id := range p.StickerIDs {
			if id <= 0 || ids[id] {
				return false
			}
			ids[id] = true
		}
	}
	return true
}

func (s *state) customPacks(account string) ([]customStickerPack, error) {
	packs := []customStickerPack{}
	var raw string
	if err := s.db.QueryRow("SELECT coalesce((SELECT packs FROM zalo_custom_sticker_packs WHERE account=?),'[]')", account).Scan(&raw); err != nil {
		return nil, err
	}
	if err := json.Unmarshal([]byte(raw), &packs); err != nil {
		return nil, err
	}
	return packs, nil
}
func (s *state) getCustomPacks(w http.ResponseWriter, r *http.Request) {
	packs, err := s.customPacks(httpapi.AccountID(r.Context()))
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	httpapi.WriteJSON(w, packs)
}
func (s *state) saveCustomPacks(w http.ResponseWriter, r *http.Request) {
	var packs []customStickerPack
	if !decode(w, r, &packs) {
		return
	}
	if !validCustomPacks(packs) {
		http.Error(w, "Invalid sticker packs", 400)
		return
	}
	if packs == nil {
		packs = []customStickerPack{}
	}
	raw, _ := json.Marshal(packs)
	if _, err := s.db.Exec("INSERT INTO zalo_custom_sticker_packs(account,packs) VALUES(?,?) ON CONFLICT(account) DO UPDATE SET packs=excluded.packs", httpapi.AccountID(r.Context()), string(raw)); err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	httpapi.WriteJSON(w, packs)
}

// Custom packs reference real Zalo sticker IDs. Only trusted Zalo image URLs are returned.
func (s *state) customStickerItems(w http.ResponseWriter, r *http.Request, category string) {
	id, err := strconv.Atoi(category)
	if err != nil || id <= 0 {
		http.Error(w, "Invalid pack", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	packs, err := s.customPacks(account)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	var pack *customStickerPack
	for i := range packs {
		if packs[i].CategoryID == id {
			pack = &packs[i]
			break
		}
	}
	if pack == nil {
		http.Error(w, "Pack not found", 404)
		return
	}
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	items := make([]zaloPackSticker, 0, len(pack.StickerIDs))
	// Missing details retain a trusted thumbnail URL.
	for i, stickerID := range pack.StickerIDs {
		if r.Context().Err() != nil {
			return
		}
		item := zaloPackSticker{PackID: "custom-" + category, StickerID: strconv.Itoa(stickerID), Label: pack.Name + " #" + strconv.Itoa(i+1), URL: stickerStaticURL(id, stickerID, ""), Width: 130, Height: 130, CateID: id, StickerType: pack.StickerType}
		items = append(items, item)
	}
	ctx, cancel := context.WithTimeout(r.Context(), 15*time.Second)
	defer cancel()
	var wg sync.WaitGroup
	jobs := make(chan int)
	for worker := 0; worker < 6; worker++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := range jobs {
				request, stop := context.WithTimeout(ctx, 3*time.Second)
				d, e := c.GetStickerDetail(request, pack.StickerIDs[i])
				stop()
				if e == nil && d != nil {
					detail := packStickerFromDetail(d, items[i].PackID, items[i].Label)
					detail.CateID = id
					detail.StickerType = pack.StickerType
					if detail.URL != "" {
						items[i] = detail
					}
				}
			}
		}()
	}
	for i := range items {
		select {
		case jobs <- i:
		case <-ctx.Done():
		}
	}
	close(jobs)
	wg.Wait()
	httpapi.WriteJSON(w, items)
}
