package instagram

import (
	"context"
	"net/http"
	"strconv"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"

	"go.mau.fi/mautrix-meta/pkg/instameow/slidetypes"
	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
)

type stickerPack struct {
	ID    string        `json:"id"`
	Name  string        `json:"name"`
	Items []traySticker `json:"items"`
}
type traySticker struct {
	PackID    string `json:"packID"`
	StickerID string `json:"stickerID"`
	Label     string `json:"label"`
	URL       string `json:"url"`
	Width     int    `json:"width"`
	Height    int    `json:"height"`
}

func (s *runtimeState) stickerTray(w http.ResponseWriter, r *http.Request) {
	client, _, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	resp, err := client.GetStickerTray(r.Context())
	if err != nil || resp == nil {
		fail(w)
		return
	}
	packs := []stickerPack{}
	for _, edge := range resp.Data.Sections.Edges {
		section := edge.Node
		if section == nil || section.ID == "" {
			continue
		}
		pack := stickerPack{ID: section.ID, Name: section.Title, Items: []traySticker{}}
		for _, item := range section.Stickers.Edges {
			sticker := item.Node
			if sticker == nil || sticker.ID == "" || sticker.AnimatedInfo == nil || sticker.AnimatedInfo.WebP == nil {
				continue
			}
			image := sticker.AnimatedInfo.WebP
			if image.URL == "" {
				continue
			}
			pack.Items = append(pack.Items, traySticker{PackID: section.ID, StickerID: sticker.ID,
				Label: sticker.AltText, URL: image.URL, Width: image.Width, Height: image.Height})
		}
		if len(pack.Items) > 0 {
			packs = append(packs, pack)
		}
	}
	httpapi.WriteJSON(w, packs)
}

func (s *runtimeState) sendSticker(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var input struct {
		RequestID string `json:"requestID"`
		StickerID string `json:"stickerID"`
		ReplyTo   string `json:"replyTo"`
	}
	if !decode(w, r, &input) {
		return
	}
	if !validID(id) || !validID(input.StickerID) || input.RequestID == "" || len(input.RequestID) > 128 || (input.ReplyTo != "" && !validID(input.ReplyTo)) {
		http.Error(w, "Invalid sticker request", 400)
		return
	}
	client, account, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	fingerprint := "sticker:" + input.StickerID + ":reply:" + input.ReplyTo
	result, err := s.db.ExecContext(r.Context(), "INSERT OR IGNORE INTO instagram_sends(account,request_id,thread_id,body,state,created_at) VALUES(?,?,?,?, 'pending',?)", account, input.RequestID, id, fingerprint, time.Now().UnixMilli())
	if err != nil {
		fail(w)
		return
	}
	count, _ := result.RowsAffected()
	if count == 0 {
		var threadID, body, state string
		err = s.db.QueryRowContext(r.Context(), "SELECT thread_id,body,state FROM instagram_sends WHERE account=? AND request_id=?", account, input.RequestID).Scan(&threadID, &body, &state)
		if err != nil || threadID != id || body != fingerprint {
			http.Error(w, "Request ID conflict", 409)
			return
		}
		httpapi.WriteJSON(w, map[string]string{"state": state})
		return
	}
	state, messageID := "uncertain", ""
	var reply *string
	if input.ReplyTo != "" {
		reply = &input.ReplyTo
	}
	resp, err := client.SendStoreSticker(r.Context(), &slidetypes.SendStoreStickerRequest{
		Data:     slidetypes.StoreStickerData{StickerID: input.StickerID},
		SendData: slidetypes.StickerSendData{ThreadID: id, ReplyToMessageID: reply, OfflineThreadingID: strconv.FormatInt(methods.GenerateEpochID(), 10)},
	})
	if err == nil && resp != nil && resp.Message.MessageID != "" {
		state, messageID = "sent", resp.Message.MessageID
	}
	if _, err = s.db.ExecContext(context.Background(), "UPDATE instagram_sends SET state=?,message_id=? WHERE account=? AND request_id=?", state, messageID, account, input.RequestID); err != nil {
		fail(w)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": state})
}
