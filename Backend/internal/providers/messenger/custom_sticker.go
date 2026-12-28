package messenger

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log"
	messengermedia "messenger-native/backend/internal/providers/messenger/media"
	outboxstore "messenger-native/backend/internal/providers/messenger/storage/outbox"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/httpclient"
	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

// registerCustomStickerRoute handles user-created transparent PNG stickers:
//   - On E2EE threads (whatsmeow), PNG is converted losslessly to WebP and sent
//     as a native ConsumerApplication_StickerMessage.
//   - On Lightspeed threads, Meta only allows catalog StickerIDs on table.STICKER,
//     so the transparent PNG is sent via Mercury media upload.
func registerCustomStickerRoute(mux *http.ServeMux, state *messengerRuntime) {
	db := state.db

	mux.HandleFunc("POST /v1/threads/{threadID}/custom-sticker", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			ClientRequestID  string `json:"clientRequestID"`
			StagingPath      string `json:"stagingPath"`
			Filename         string `json:"filename"`
			ReplyToMessageID string `json:"replyToMessageID"`
			Width            int64  `json:"width"`
			Height           int64  `json:"height"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 32*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil || command.ClientRequestID == "" || command.StagingPath == "" {
			http.Error(w, "clientRequestID and stagingPath are required", http.StatusBadRequest)
			return
		}
		threadIDStr := r.PathValue("threadID")
		threadID, err := strconv.ParseInt(threadIDStr, 10, 64)
		if err != nil || threadID <= 0 {
			http.Error(w, "invalid threadID", http.StatusBadRequest)
			return
		}
		if command.Filename == "" {
			command.Filename = "sticker.png"
		}
		if filepath.Base(command.Filename) != command.Filename || strings.ContainsRune(command.Filename, 0) || strings.ContainsAny(command.Filename, "\r\n\"") {
			http.Error(w, "invalid filename", http.StatusBadRequest)
			return
		}

		stagingCanonical, err := filepath.EvalSymlinks(state.stagingRoot)
		if err != nil {
			http.Error(w, "file staging is unavailable", http.StatusInternalServerError)
			return
		}
		fileCanonical, err := filepath.EvalSymlinks(command.StagingPath)
		if err != nil {
			http.Error(w, "staged file is unavailable", http.StatusNotFound)
			return
		}
		rel, err := filepath.Rel(stagingCanonical, fileCanonical)
		if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
			http.Error(w, "staged file is outside the app directory", http.StatusForbidden)
			return
		}
		file, err := os.Open(fileCanonical)
		if err != nil {
			http.Error(w, "staged file is unavailable", http.StatusNotFound)
			return
		}
		defer file.Close()
		info, err := file.Stat()
		if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > 10*1024*1024 {
			http.Error(w, "custom sticker must be a regular file smaller than 10 MB", http.StatusBadRequest)
			return
		}
		payload, err := io.ReadAll(io.LimitReader(file, 10*1024*1024+1))
		if err != nil || len(payload) == 0 || len(payload) > 10*1024*1024 {
			http.Error(w, "could not read custom sticker", http.StatusBadRequest)
			return
		}

		imgW, imgH := messengermedia.DetectImageDimensions(payload)
		if imgW <= 0 {
			imgW = command.Width
		}
		if imgH <= 0 {
			imgH = command.Height
		}

		isGroup, isE2EE, err := loadThreadRoutingFlags(r.Context(), db, threadIDStr)
		if err != nil {
			http.Error(w, "thread unavailable", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status := state.client, state.status
		waClient, selfUserID, owner := state.waClient, state.userID, state.waClientUserID
		state.mu.RUnlock()
		if selfUserID <= 0 || (isE2EE && (waClient == nil || owner != selfUserID || !waClient.IsConnected() || !waClient.IsLoggedIn())) ||
			(!isE2EE && (client == nil || status != "connected")) {
			http.Error(w, "Messenger is not connected for this conversation", http.StatusServiceUnavailable)
			return
		}

		var reply *mediaReply
		if command.ReplyToMessageID != "" {
			reply = &mediaReply{id: command.ReplyToMessageID}
			if err := db.QueryRowContext(r.Context(), `SELECT sender_id,body FROM messages WHERE id=? AND thread_id=?`, reply.id, threadIDStr).Scan(&reply.sender, &reply.body); err != nil || reply.sender <= 0 {
				http.Error(w, "Reply target unavailable", http.StatusConflict)
				return
			}
		}

		payloadHash, err := outboxstore.FingerprintAttachment(threadIDStr, command.Filename, "image/png", payload)
		if err != nil {
			http.Error(w, "could not fingerprint custom sticker request", http.StatusInternalServerError)
			return
		}
		created, currentState, err := outboxstore.InsertRequest(r.Context(), db, command.ClientRequestID, threadIDStr, "custom-sticker:"+command.Filename, payloadHash)
		if errors.Is(err, outboxstore.ErrIdempotencyConflict) {
			http.Error(w, err.Error(), http.StatusConflict)
			return
		}
		if err != nil {
			http.Error(w, "outbox unavailable", http.StatusInternalServerError)
			return
		}
		if !created {
			var id string
			_ = db.QueryRowContext(r.Context(), `SELECT message_id FROM outbox WHERE request_id=?`, command.ClientRequestID).Scan(&id)
			writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": currentState, "messageID": id})
			return
		}
		if _, err := db.ExecContext(r.Context(), `UPDATE outbox SET state='sending' WHERE request_id=?`, command.ClientRequestID); err != nil {
			http.Error(w, "failed to prepare custom sticker send", http.StatusInternalServerError)
			return
		}

		ctx, cancel := context.WithTimeout(r.Context(), 2*time.Minute)
		defer cancel()

		if isE2EE {
			webpBytes, webpW, webpH, convErr := messengermedia.ConvertToStickerWebP(payload)
			if convErr != nil {
				_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='failed' WHERE request_id=?`, command.ClientRequestID)
				http.Error(w, "could not encode sticker as WebP: "+convErr.Error(), http.StatusUnprocessableEntity)
				return
			}
			if webpW > 0 && webpH > 0 {
				imgW, imgH = webpW, webpH
			}
			sentMsgID, attID, sendErr := sendE2EEMediaMessage(ctx, db, state.events, waClient, selfUserID, threadIDStr, isGroup, "sticker.webp", "image/webp", "sticker", webpBytes, imgW, imgH, reply)
			state.mu.RLock()
			sameAccount := state.userID == selfUserID
			state.mu.RUnlock()
			if !sameAccount {
				http.Error(w, "account changed", http.StatusConflict)
				return
			}
			if sendErr != nil {
				log.Print("custom sticker send: transport=e2ee outcome=uncertain")
				_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
				writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": "uncertain"})
				return
			}
			saveCtx, saveCancel := context.WithTimeout(context.WithoutCancel(r.Context()), 5*time.Second)
			defer saveCancel()
			_, _ = db.ExecContext(saveCtx, `UPDATE outbox SET state='sent',message_id=? WHERE request_id=?`, sentMsgID, command.ClientRequestID)
			writeJSON(w, map[string]string{
				"clientRequestID": command.ClientRequestID,
				"state":           "sent",
				"messageID":       sentMsgID,
				"attachmentID":    attID,
			})
			return
		}

		// Lightspeed fallback: send transparent PNG via Mercury media upload.
		if err := client.WaitUntilCanSendMessages(ctx, 15*time.Second); err != nil {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='failed' WHERE request_id=?`, command.ClientRequestID)
			writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": "failed"})
			return
		}
		uploadMime := "image/png"
		if messengermedia.IsWebP(payload) {
			uploadMime = "image/webp"
		}
		upload, err := client.GetHTTP().SendMercuryUploadRequest(ctx, threadID, &httpclient.MercuryUploadMedia{
			Filename:  command.Filename,
			MimeType:  uploadMime,
			MediaData: payload,
		})
		if err != nil || upload == nil || upload.Payload.RealMetadata == nil || upload.Payload.RealMetadata.GetFbId() == 0 {
			log.Print("custom sticker send: transport=lightspeed stage=upload outcome=failed")
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='failed' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "Messenger custom sticker upload failed", http.StatusBadGateway)
			return
		}
		otid := methods.GenerateEpochID()
		task := &socket.SendMessageTask{
			ThreadId:         threadID,
			Otid:             otid,
			Source:           table.MESSENGER_INBOX_IN_THREAD,
			SendType:         table.MEDIA,
			AttachmentFBIds:  []int64{upload.Payload.RealMetadata.GetFbId()},
			SyncGroup:        1,
			InitiatingSource: table.FACEBOOK_INBOX,
		}
		if reply != nil {
			task.ReplyMetaData = &socket.ReplyMetaData{ReplyMessageId: reply.id, ReplySourceType: 1, ReplySender: reply.sender}
		}
		response, err := client.ExecuteTasks(ctx, task)
		state.mu.RLock()
		sameAccount := state.userID == selfUserID
		state.mu.RUnlock()
		if !sameAccount {
			http.Error(w, "account changed", http.StatusConflict)
			return
		}
		if err != nil {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
			writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": "uncertain"})
			return
		}
		ack := lightspeedAck(response, otid)
		if response != nil {
			if err := persistTable(ctx, db, response, state.events); err != nil {
				log.Print("custom sticker send: sync table persistence failed")
			}
		}
		saveCtx, saveCancel := context.WithTimeout(context.WithoutCancel(r.Context()), 5*time.Second)
		defer saveCancel()
		_, _ = db.ExecContext(saveCtx, `UPDATE outbox SET state=?,message_id=? WHERE request_id=?`, ack.state, ack.id, command.ClientRequestID)
		if ack.state == "sent" && state.events != nil {
			state.events.Notify()
		}
		writeJSON(w, map[string]string{
			"clientRequestID":    command.ClientRequestID,
			"state":              ack.state,
			"messageID":          ack.id,
			"offlineThreadingID": strconv.FormatInt(otid, 10),
		})
	})
}
