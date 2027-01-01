package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"log"
	messengermedia "messenger-native/backend/internal/providers/messenger/media"
	outboxstore "messenger-native/backend/internal/providers/messenger/storage/outbox"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/httpclient"
	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waMediaTransport"
)

// Sticker and animated GIF sending is built entirely on capabilities that the
// pinned mautrix-meta messagix layer already exposes:
//
//   - socket.SendMessageTask with SendType table.STICKER and StickerId
//     (pkg/messagix/socket/threads.go) for Lightspeed sticker sends, matching
//     how Messenger web sends catalog stickers.
//   - whatsmeow ConsumerApplication_Content_StickerMessage with
//     waMediaTransport.StickerTransport for encrypted threads, matching
//     mautrix-meta pkg/msgconv/to-whatsapp.go.
//   - The existing Mercury upload + table.MEDIA attachment pipeline for GIF
//     re-sends, which re-uploads the original bytes so animation is preserved.
//
// mautrix-meta does not ship a sticker package catalog or a Giphy picker query
// (the only sticker GraphQL in the module is Instagram-only), so the panels
// list the stickers and animated GIFs that actually exist in the signed-in
// account's synced history instead of inventing catalog endpoints.

type stickerCatalogItem struct {
	StickerID    string `json:"stickerID"`
	AttachmentID string `json:"attachmentID"`
	MimeType     string `json:"mimeType"`
	Width        int64  `json:"width"`
	Height       int64  `json:"height"`
	UpdatedAt    int64  `json:"updatedAt"`
}

type gifCatalogItem struct {
	AttachmentID string `json:"attachmentID"`
	Filename     string `json:"filename"`
	MimeType     string `json:"mimeType"`
	Width        int64  `json:"width"`
	Height       int64  `json:"height"`
	FileSize     int64  `json:"fileSize"`
	HasLocalData bool   `json:"hasLocalData"`
	UpdatedAt    int64  `json:"updatedAt"`
}

func registerStickerRoutes(mux *http.ServeMux, state *messengerRuntime) {
	db := state.db

	mux.HandleFunc("GET /v1/stickers", func(w http.ResponseWriter, r *http.Request) {
		items, err := queryStickerCatalog(r.Context(), db)
		if err != nil {
			http.Error(w, "sticker catalog unavailable", http.StatusInternalServerError)
			return
		}
		writeJSON(w, items)
	})

	mux.HandleFunc("POST /v1/threads/{threadID}/stickers", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			ClientRequestID  string `json:"clientRequestID"`
			StickerID        string `json:"stickerID"`
			PackID           string `json:"packID"`
			ReplyToMessageID string `json:"replyToMessageID"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil || command.ClientRequestID == "" || command.StickerID == "" {
			http.Error(w, "clientRequestID and stickerID are required", http.StatusBadRequest)
			return
		}
		stickerID, err := strconv.ParseInt(command.StickerID, 10, 64)
		if err != nil || stickerID <= 0 {
			http.Error(w, "stickerID must be a positive Messenger sticker ID", http.StatusBadRequest)
			return
		}
		var attachmentID, mimeType string
		var width, height int64
		lookupErr := db.QueryRowContext(r.Context(), `
			SELECT a.attachment_id, a.mime_type, a.preview_width, a.preview_height
			FROM messages m JOIN message_attachments a ON a.message_id = m.id
			WHERE m.sticker_id = ? AND a.attachment_kind = 'sticker'
			ORDER BY m.timestamp DESC LIMIT 1`, stickerID).Scan(&attachmentID, &mimeType, &width, &height)
		state.mu.RLock()
		client := state.client
		connectionState := state.status
		waClient, self, owner := state.waClient, state.userID, state.waClientUserID
		state.mu.RUnlock()
		var packURL string
		if errors.Is(lookupErr, sql.ErrNoRows) {
			sticker, ok := state.cachedPackSticker(self, command.StickerID)
			if !ok && command.PackID != "" {
				packClient, packOwner, sessionErr := state.stickerSession()
				if sessionErr == nil {
					if stickers, packErr := state.fetchStickerPack(r.Context(), packClient, packOwner, command.PackID); packErr == nil {
						for _, candidate := range stickers {
							if candidate.ID == command.StickerID {
								sticker, ok = candidate, true
								break
							}
						}
					}
				}
			}
			if !ok {
				http.Error(w, "Sticker is unavailable; reopen its pack", http.StatusNotFound)
				return
			}
			packURL, width, height = sticker.URL, int64(sticker.Width), int64(sticker.Height)
			mimeType = "image/webp"
		} else if lookupErr != nil {
			http.Error(w, "Sticker lookup failed", http.StatusInternalServerError)
			return
		}
		var encrypted, group bool
		if err := db.QueryRowContext(r.Context(), `SELECT is_e2ee OR EXISTS (SELECT 1 FROM hybrid_thread_mappings hm WHERE hm.wa_thread_jid=threads.id),is_group FROM threads WHERE id=?`, r.PathValue("threadID")).Scan(&encrypted, &group); err != nil || self <= 0 {
			http.Error(w, "thread unavailable", http.StatusBadRequest)
			return
		}
		var reply *mediaReply
		if command.ReplyToMessageID != "" {
			reply = &mediaReply{id: command.ReplyToMessageID}
			if err := db.QueryRowContext(r.Context(), `SELECT sender_id,body FROM messages WHERE id=? AND thread_id=?`, reply.id, r.PathValue("threadID")).Scan(&reply.sender, &reply.body); err != nil || reply.sender <= 0 {
				http.Error(w, "Reply target unavailable", http.StatusConflict)
				return
			}
		}
		payloadHash, err := outboxstore.FingerprintPayload(outboxstore.PayloadFingerprint{
			Kind:             "sticker",
			ThreadID:         r.PathValue("threadID"),
			Body:             "sticker:" + command.StickerID,
			ReplyToMessageID: command.ReplyToMessageID,
		})
		if err != nil {
			http.Error(w, "could not fingerprint send request", http.StatusInternalServerError)
			return
		}
		created, currentState, err := outboxstore.InsertRequest(r.Context(), db, command.ClientRequestID, r.PathValue("threadID"), "sticker:"+command.StickerID, payloadHash)
		if errors.Is(err, outboxstore.ErrIdempotencyConflict) {
			http.Error(w, err.Error(), http.StatusConflict)
			return
		}
		if err != nil {
			http.Error(w, "outbox unavailable", http.StatusInternalServerError)
			return
		}
		if !created {
			w.WriteHeader(http.StatusOK)
			writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": currentState})
			return
		}
		if encrypted {
			liveWA, liveUserID, ok := waitForE2EEReady(r.Context(), state, 10*time.Second)
			if !ok || liveUserID != self {
				if waClient == nil || owner != self || !waClient.IsConnected() || !waClient.IsLoggedIn() {
					http.Error(w, "encrypted sticker send is unavailable for this session", http.StatusServiceUnavailable)
					return
				}
			} else {
				waClient = liveWA
			}
		} else {
			if client == nil || connectionState != "connected" {
				liveClient, liveUserID, ok := waitForLightspeedReady(r.Context(), state, 8*time.Second)
				if !ok || liveUserID != self {
					http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
					return
				}
				client = liveClient
			}
		}
		if _, err := db.ExecContext(r.Context(), `UPDATE outbox SET state='sending' WHERE request_id=?`, command.ClientRequestID); err != nil {
			http.Error(w, "failed to prepare send request", http.StatusInternalServerError)
			return
		}
		if encrypted {
			sendCtx, cancel := context.WithTimeout(r.Context(), 2*time.Minute)
			defer cancel()
			var payload []byte
			var resolvedMIME string
			var resolveErr error
			if packURL != "" {
				payload, resolvedMIME, resolveErr = fetchMetaMedia(sendCtx, state, packURL, mimeType)
			} else {
				payload, resolvedMIME, resolveErr = resolveAttachmentMediaBytes(sendCtx, state, attachmentID)
			}
			if resolveErr != nil || len(payload) == 0 {
				_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='failed' WHERE request_id=?`, command.ClientRequestID)
				http.Error(w, "sticker media could not be resolved for encrypted send", http.StatusBadGateway)
				return
			}
			if resolvedMIME == "" {
				resolvedMIME = firstNonEmpty(mimeType, "image/webp")
			}
			_, _, sendErr := sendE2EEMediaMessage(sendCtx, db, state.events, waClient, self, r.PathValue("threadID"), group, "sticker.webp", resolvedMIME, "sticker", payload, width, height, reply)
			if sendErr != nil {
				_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
				http.Error(w, "encrypted sticker send failed: "+sendErr.Error(), http.StatusBadGateway)
				return
			}
			saveCtx, saveCancel := context.WithTimeout(context.WithoutCancel(r.Context()), 5*time.Second)
			defer saveCancel()
			if _, err := db.ExecContext(saveCtx, `UPDATE outbox SET state='sent' WHERE request_id=?`, command.ClientRequestID); err != nil {
				http.Error(w, "sticker sent but local send status could not be saved", http.StatusInternalServerError)
				return
			}
			writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": "sent"})
			return
		}
		threadID, err := strconv.ParseInt(r.PathValue("threadID"), 10, 64)
		if err != nil || threadID <= 0 {
			_, _ = db.ExecContext(r.Context(), `UPDATE outbox SET state='failed' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "threadID must be a Messenger thread ID", http.StatusBadRequest)
			return
		}
		sendCtx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		if err := client.WaitUntilCanSendMessages(sendCtx, 15*time.Second); err != nil {
			failCtx, failCancel := context.WithTimeout(context.WithoutCancel(r.Context()), 5*time.Second)
			defer failCancel()
			_, _ = db.ExecContext(failCtx, `UPDATE outbox SET state='failed' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "Messenger is not ready to send messages", http.StatusServiceUnavailable)
			return
		}
		otid := methods.GenerateEpochID()
		task := &socket.SendMessageTask{
			ThreadId:         threadID,
			Otid:             otid,
			Source:           table.MESSENGER_INBOX_IN_THREAD,
			SendType:         table.STICKER,
			StickerId:        stickerID,
			SyncGroup:        1,
			InitiatingSource: table.FACEBOOK_INBOX,
		}
		if reply != nil {
			task.ReplyMetaData = &socket.ReplyMetaData{ReplyMessageId: reply.id, ReplySourceType: 1, ReplySender: reply.sender}
		}
		response, err := client.ExecuteTasks(sendCtx, task)
		if err != nil {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "sticker send result is uncertain; check the conversation before retrying", http.StatusBadGateway)
			return
		}
		ack := lightspeedAck(response, otid)
		if response != nil {
			if err := persistTable(sendCtx, db, response, state.events); err != nil {
				log.Print("sticker send: sync table persistence failed")
			}
		}
		if ack.state == "sent" && ack.id != "" && reply != nil {
			_, _ = db.ExecContext(context.Background(), `UPDATE messages SET reply_to_id=?,reply_to_sender_id=?,reply_to_snippet=? WHERE id=? AND thread_id=?`, reply.id, strconv.FormatInt(reply.sender, 10), reply.body, ack.id, r.PathValue("threadID"))
		}
		if ack.state == "sent" && ack.id != "" {
			// Keep the sent sticker in the local catalog even if the echo batch
			// did not carry the sticker id field.
			_, _ = db.ExecContext(context.Background(), `UPDATE messages SET sticker_id=? WHERE id=? AND sticker_id=0`, stickerID, ack.id)
		}
		if ack.state == "sent" {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='sent' WHERE request_id=?`, command.ClientRequestID)
			if state.events != nil {
				state.events.Notify()
			}
		} else if ack.state == "uncertain" {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
		} else {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='failed' WHERE request_id=?`, command.ClientRequestID)
		}
		writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": ack.state, "messageID": ack.id, "offlineThreadingID": strconv.FormatInt(otid, 10)})
	})

	mux.HandleFunc("GET /v1/gifs", func(w http.ResponseWriter, r *http.Request) {
		items, err := queryGifCatalog(r.Context(), db)
		if err != nil {
			http.Error(w, "GIF catalog unavailable", http.StatusInternalServerError)
			return
		}
		writeJSON(w, items)
	})

	mux.HandleFunc("POST /v1/threads/{threadID}/gifs", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			ClientRequestID string `json:"clientRequestID"`
			AttachmentID    string `json:"attachmentID"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil || command.ClientRequestID == "" || command.AttachmentID == "" {
			http.Error(w, "clientRequestID and attachmentID are required", http.StatusBadRequest)
			return
		}
		var filename, mimeType string
		var width, height int64
		var serverMediaType string
		var giphyMediaURL string
		if id, isGiphy := strings.CutPrefix(command.AttachmentID, "giphy:"); isGiphy {
			item, ok := state.giphyItem(id)
			if !ok || !validGiphyID(id) {
				http.Error(w, "GIPHY result expired; search again", http.StatusNotFound)
				return
			}
			giphyMediaURL, filename, mimeType = item.mediaURL, "giphy-"+id+".gif", "image/gif"
			width, height = int64(item.Width), int64(item.Height)
		} else if err := db.QueryRowContext(r.Context(), `
			SELECT a.filename, a.mime_type, a.preview_width, a.preview_height, a.server_media_type
			FROM message_attachments a WHERE a.attachment_id = ?`, command.AttachmentID).Scan(&filename, &mimeType, &width, &height, &serverMediaType); err != nil {
			http.Error(w, "GIF attachment is not available", http.StatusNotFound)
			return
		}
		if mimeType != "image/gif" && serverMediaType != "gif" {
			http.Error(w, "attachment is not an animated GIF", http.StatusBadRequest)
			return
		}
		if filename == "" {
			filename = "gif-" + command.AttachmentID + ".gif"
		}
		state.mu.RLock()
		client, status := state.client, state.status
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		threadID, err := strconv.ParseInt(r.PathValue("threadID"), 10, 64)
		if err != nil || threadID <= 0 {
			http.Error(w, "threadID must be a Messenger thread ID", http.StatusBadRequest)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 5*time.Minute)
		defer cancel()
		var payload []byte
		var resolvedMIME string
		if giphyMediaURL != "" {
			payload, resolvedMIME, err = fetchGiphyMedia(ctx, giphyMediaURL)
			if err == nil && resolvedMIME != "image/gif" {
				err = errors.New("GIPHY rendition is not a GIF")
			}
		} else {
			payload, resolvedMIME, err = resolveAttachmentMediaBytes(ctx, state, command.AttachmentID)
		}
		if err != nil || len(payload) == 0 {
			http.Error(w, "GIF media could not be resolved; open it once in the conversation first", http.StatusBadGateway)
			return
		}
		if len(payload) > 50*1024*1024 {
			http.Error(w, "GIF is larger than 50 MB", http.StatusBadRequest)
			return
		}
		if resolvedMIME != "" {
			mimeType = resolvedMIME
		}
		payloadHash, err := outboxstore.FingerprintAttachment(r.PathValue("threadID"), filename, mimeType, payload)
		if err != nil {
			http.Error(w, "could not fingerprint send request", http.StatusInternalServerError)
			return
		}
		created, currentState, err := outboxstore.InsertRequest(ctx, db, command.ClientRequestID, r.PathValue("threadID"), filename, payloadHash)
		if errors.Is(err, outboxstore.ErrIdempotencyConflict) {
			http.Error(w, err.Error(), http.StatusConflict)
			return
		}
		if err != nil {
			http.Error(w, "outbox unavailable", http.StatusInternalServerError)
			return
		}
		if !created {
			writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": currentState})
			return
		}
		var isE2EE, isGroup bool
		isGroup, isE2EE, err = loadThreadRoutingFlags(ctx, db, r.PathValue("threadID"))
		if err != nil {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='failed' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "thread unavailable", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		waClient, selfUserID := state.waClient, state.userID
		state.mu.RUnlock()
		if isE2EE && waClient == nil {
			_, _ = db.ExecContext(ctx, `UPDATE outbox SET state='failed' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "Encrypted GIF send is unavailable for this session", http.StatusServiceUnavailable)
			return
		}
		if isE2EE && waClient != nil {
			_, _ = db.ExecContext(ctx, `UPDATE outbox SET state='sending' WHERE request_id=?`, command.ClientRequestID)
			_, _, sendErr := sendE2EEMediaMessage(ctx, db, state.events, waClient, selfUserID, r.PathValue("threadID"), isGroup, filename, mimeType, "image", payload, width, height)
			if sendErr != nil {
				_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
				http.Error(w, "encrypted GIF send failed: "+sendErr.Error(), http.StatusBadGateway)
				return
			}
			saveCtx, saveCancel := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
			defer saveCancel()
			if _, err := db.ExecContext(saveCtx, `UPDATE outbox SET state='sent' WHERE request_id=?`, command.ClientRequestID); err != nil {
				http.Error(w, "GIF sent but local send status could not be saved", http.StatusInternalServerError)
				return
			}
			writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": "sent"})
			return
		}
		upload, err := client.GetHTTP().SendMercuryUploadRequest(ctx, threadID, &httpclient.MercuryUploadMedia{Filename: filename, MimeType: mimeType, MediaData: payload})
		if err != nil || upload == nil || upload.Payload.RealMetadata == nil || upload.Payload.RealMetadata.GetFbId() == 0 {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='failed' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "Messenger GIF upload failed", http.StatusBadGateway)
			return
		}
		otid := methods.GenerateEpochID()
		_, _ = db.ExecContext(ctx, `UPDATE outbox SET state='sending' WHERE request_id=?`, command.ClientRequestID)
		response, err := client.ExecuteTasks(ctx, &socket.SendMessageTask{
			ThreadId:         threadID,
			Otid:             otid,
			Source:           table.MESSENGER_INBOX_IN_THREAD,
			SendType:         table.MEDIA,
			AttachmentFBIds:  []int64{upload.Payload.RealMetadata.GetFbId()},
			SyncGroup:        1,
			InitiatingSource: table.FACEBOOK_INBOX,
		})
		if err != nil {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "GIF send result is uncertain; check the conversation before retrying", http.StatusBadGateway)
			return
		}
		if err := persistTable(ctx, db, response, state.events); err != nil {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "GIF sent but local state could not be updated", http.StatusInternalServerError)
			return
		}
		fbIDStr := strconv.FormatInt(upload.Payload.RealMetadata.GetFbId(), 10)
		sentID, persistErr := ensureSentLightspeedMediaPersisted(ctx, db, state.events, response, r.PathValue("threadID"), selfUserID, otid, fbIDStr, filename, mimeType, "image", payload, width, height)
		if persistErr != nil {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
			writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": "uncertain"})
			return
		}
		saveCtx, saveCancel := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
		defer saveCancel()
		if _, err := db.ExecContext(saveCtx, `UPDATE outbox SET state='sent' WHERE request_id=?`, command.ClientRequestID); err != nil {
			http.Error(w, "GIF sent but local send status could not be saved", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]string{
			"clientRequestID": command.ClientRequestID,
			"state":           "sent",
			"messageID":       sentID,
			"attachmentID":    fbIDStr,
		})
	})
}

// queryStickerCatalog lists the distinct catalog stickers present in the
// synced history, newest first. Each entry keeps the most recent sticker
// attachment so the native picker can render its preview via /v1/media.
func queryStickerCatalog(ctx context.Context, db *sql.DB) ([]stickerCatalogItem, error) {
	rows, err := db.QueryContext(ctx, `
		SELECT ranked.sticker_id, ranked.attachment_id, ranked.mime_type, ranked.preview_width, ranked.preview_height, ranked.last_ts
		FROM (
			SELECT m.sticker_id AS sticker_id, a.attachment_id AS attachment_id, a.mime_type AS mime_type,
			       a.preview_width AS preview_width, a.preview_height AS preview_height, m.timestamp AS last_ts,
			       ROW_NUMBER() OVER (PARTITION BY m.sticker_id ORDER BY m.timestamp DESC) AS rn
			FROM messages m
			JOIN message_attachments a ON a.message_id = m.id
			WHERE m.sticker_id > 0 AND a.attachment_kind = 'sticker'
		) ranked
		WHERE ranked.rn = 1
		ORDER BY ranked.last_ts DESC
		LIMIT 200`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := make([]stickerCatalogItem, 0)
	for rows.Next() {
		var item stickerCatalogItem
		var stickerID int64
		if err := rows.Scan(&stickerID, &item.AttachmentID, &item.MimeType, &item.Width, &item.Height, &item.UpdatedAt); err != nil {
			return nil, err
		}
		item.StickerID = strconv.FormatInt(stickerID, 10)
		items = append(items, item)
	}
	return items, rows.Err()
}

// queryGifCatalog lists animated GIF attachments (by MIME type or the
// server-side gif media type marker) present in the synced history.
func queryGifCatalog(ctx context.Context, db *sql.DB) ([]gifCatalogItem, error) {
	rows, err := db.QueryContext(ctx, `
		SELECT a.attachment_id, a.filename, a.mime_type, a.preview_width, a.preview_height, a.file_size,
		       CASE WHEN a.local_data IS NOT NULL AND length(a.local_data) > 0 THEN 1 ELSE 0 END,
		       MAX(m.timestamp) AS latest_ts
		FROM message_attachments a
		JOIN messages m ON m.id = a.message_id
		WHERE a.mime_type = 'image/gif' OR a.server_media_type = 'gif'
		GROUP BY a.attachment_id
		ORDER BY latest_ts DESC
		LIMIT 200`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := make([]gifCatalogItem, 0)
	for rows.Next() {
		var item gifCatalogItem
		var hasLocal int
		if err := rows.Scan(&item.AttachmentID, &item.Filename, &item.MimeType, &item.Width, &item.Height, &item.FileSize, &hasLocal, &item.UpdatedAt); err != nil {
			return nil, err
		}
		item.HasLocalData = hasLocal != 0
		items = append(items, item)
	}
	return items, rows.Err()
}

// resolveAttachmentMediaBytes returns the original bytes for a persisted
// attachment, following the same resolution order as GET /v1/media/{id}:
// local payload, receiver-fetch stickers, encrypted direct-path download with
// re-signing fallback, then Lightspeed CDN URLs with expiry refresh.
func resolveAttachmentMediaBytes(ctx context.Context, state *messengerRuntime, attachmentID string) ([]byte, string, error) {
	db := state.db
	var playableURL, previewURL, mimeType, directPath, mediaType, objectID, serverMediaType string
	var mediaKey, fileSHA256, fileEncSHA256, localData []byte
	var isEncrypted int
	var urlExpiresAt int64
	err := db.QueryRowContext(ctx, `SELECT playable_url, preview_url, mime_type, direct_path, media_type, media_key, file_sha256, file_enc_sha256, is_encrypted, local_data, object_id, server_media_type, url_expires_at FROM message_attachments WHERE attachment_id=?`, attachmentID).
		Scan(&playableURL, &previewURL, &mimeType, &directPath, &mediaType, &mediaKey, &fileSHA256, &fileEncSHA256, &isEncrypted, &localData, &objectID, &serverMediaType, &urlExpiresAt)
	if err != nil {
		return nil, "", err
	}
	if len(localData) > 0 {
		return localData, mimeType, nil
	}
	if strings.HasPrefix(playableURL, "receiver-fetch://") {
		state.mu.RLock()
		client, status := state.client, state.status
		state.mu.RUnlock()
		if client == nil || status != "connected" {
			return nil, "", errors.New("Messenger is not connected")
		}
		rfMedia, err := client.FetchReceiverFetchMedia(ctx, strings.TrimPrefix(playableURL, "receiver-fetch://"))
		if err != nil || rfMedia == nil || rfMedia.URL == "" {
			return nil, "", errors.New("sticker download URL could not be resolved")
		}
		effectiveMIME := firstNonEmpty(rfMedia.MimeType, mimeType)
		_, _ = db.ExecContext(ctx, `UPDATE message_attachments SET playable_url=? WHERE attachment_id=?`, rfMedia.URL, attachmentID)
		return fetchMetaMedia(ctx, state, rfMedia.URL, effectiveMIME)
	}
	if isEncrypted != 0 && len(mediaKey) > 0 {
		waType := waMediaTypeFromString(firstNonEmpty(serverMediaType, mediaType, "file"))
		state.mu.RLock()
		waClient := state.waClient
		fbClient, status, userID := state.client, state.status, state.userID
		state.mu.RUnlock()
		if (waClient == nil || !waClient.IsConnected()) && fbClient != nil && status == "connected" && userID > 0 {
			state.historyMu.Lock()
			_, _ = getOrRegisterE2EEDevice(ctx, state, fbClient, userID)
			state.historyMu.Unlock()
			state.mu.RLock()
			waClient = state.waClient
			state.mu.RUnlock()
		}
		effectiveDirectPath := directPath
		if effectiveDirectPath == "" && strings.HasPrefix(playableURL, "/") {
			effectiveDirectPath = playableURL
		} else if effectiveDirectPath == "" && playableURL != "" {
			if parsed, parseErr := url.Parse(playableURL); parseErr == nil {
				effectiveDirectPath = parsed.RequestURI()
			}
		}
		if waClient != nil && effectiveDirectPath != "" {
			integral := &waMediaTransport.WAMediaTransport_Integral{
				DirectPath:    &effectiveDirectPath,
				MediaKey:      mediaKey,
				FileSHA256:    fileSHA256,
				FileEncSHA256: fileEncSHA256,
			}
			payload, err := waClient.DownloadFB(ctx, integral, waType)
			if err != nil && objectID != "" && (errors.Is(err, whatsmeow.ErrMediaDownloadFailedWith403) || errors.Is(err, whatsmeow.ErrMediaDownloadFailedWith404) || errors.Is(err, whatsmeow.ErrMediaDownloadFailedWith410)) {
				if resignedPath, refreshErr := refreshE2EEAttachmentDirectPath(ctx, state, attachmentID, "", objectID, firstNonEmpty(serverMediaType, mediaType, "file"), effectiveDirectPath); refreshErr == nil && resignedPath != "" {
					integral.DirectPath = &resignedPath
					payload, err = waClient.DownloadFB(ctx, integral, waType)
				}
			}
			if err == nil && len(payload) > 0 {
				return payload, mimeType, nil
			}
		}
		for _, candidate := range []string{playableURL, previewURL} {
			if !strings.HasPrefix(candidate, "https://") {
				continue
			}
			encryptedPayload, remoteMIME, err := fetchMetaMedia(ctx, state, candidate, mimeType)
			if err == nil && len(encryptedPayload) > 0 {
				if decrypted, decErr := messengermedia.DecryptWhatsAppMedia(encryptedPayload, mediaKey, fileSHA256, fileEncSHA256, waType); decErr == nil && len(decrypted) > 0 {
					return decrypted, firstNonEmpty(mimeType, remoteMIME), nil
				}
			}
		}
		return nil, "", errors.New("encrypted media could not be decrypted")
	}
	if isAttachmentURLExpired(urlExpiresAt, time.Now()) {
		if freshPlayable, freshPreview, refreshErr := refreshLightspeedAttachmentURL(ctx, state, attachmentID, playableURL, previewURL); refreshErr == nil {
			playableURL = firstNonEmpty(freshPlayable, playableURL)
			previewURL = firstNonEmpty(freshPreview, previewURL)
		}
	}
	var lastErr error
	for _, candidate := range []string{playableURL, previewURL} {
		if candidate == "" {
			continue
		}
		payload, remoteMIME, err := fetchMetaMedia(ctx, state, candidate, mimeType)
		if err == nil && len(payload) > 0 {
			return payload, firstNonEmpty(mimeType, remoteMIME), nil
		}
		lastErr = err
	}
	if lastErr == nil {
		lastErr = errors.New("media URL is unavailable")
	}
	return nil, "", lastErr
}
