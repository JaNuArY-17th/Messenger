package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"log"
	messengermedia "messenger-native/backend/internal/providers/messenger/media"
	outboxstore "messenger-native/backend/internal/providers/messenger/storage/outbox"
	syncdata "messenger-native/backend/internal/providers/messenger/syncdata"
	"mime"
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

func registerTextSendRoute(mux *http.ServeMux, state *messengerRuntime, db *sql.DB) {
	mux.HandleFunc("POST /v1/messages", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			ClientRequestID  string        `json:"clientRequestID"`
			ThreadID         string        `json:"threadID"`
			Body             string        `json:"body"`
			ReplyToMessageID string        `json:"replyToMessageID,omitempty"`
			Mentions         []textMention `json:"mentions,omitempty"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 64*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil || command.ClientRequestID == "" || command.ThreadID == "" || command.Body == "" {
			http.Error(w, "clientRequestID, threadID, and body are required", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client := state.client
		connectionState := state.status
		waClient, self, owner := state.waClient, state.userID, state.waClientUserID
		state.mu.RUnlock()
		var encrypted, group bool
		if err := db.QueryRowContext(r.Context(), `SELECT is_e2ee OR EXISTS (SELECT 1 FROM hybrid_thread_mappings hm WHERE hm.wa_thread_jid=threads.id),is_group FROM threads WHERE id=?`, command.ThreadID).Scan(&encrypted, &group); err != nil || self <= 0 {
			http.Error(w, "thread unavailable", http.StatusBadRequest)
			return
		}
		mentionsJSON := serializeMentions(command.Mentions)
		payloadHash, err := outboxstore.FingerprintPayload(outboxstore.PayloadFingerprint{
			Kind:             "text",
			ThreadID:         command.ThreadID,
			Body:             command.Body,
			ReplyToMessageID: command.ReplyToMessageID,
			MentionsJSON:     mentionsJSON,
		})
		if err != nil {
			http.Error(w, "could not fingerprint send request", http.StatusInternalServerError)
			return
		}
		created, currentState, err := outboxstore.InsertRequest(r.Context(), db, command.ClientRequestID, command.ThreadID, command.Body, payloadHash)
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
			w.WriteHeader(http.StatusOK)
			writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": currentState, "messageID": id})
			return
		}
		threadID, err := strconv.ParseInt(command.ThreadID, 10, 64)
		if err != nil || threadID <= 0 {
			_, _ = db.ExecContext(r.Context(), `UPDATE outbox SET state='failed' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "threadID must be a Messenger thread ID", http.StatusBadRequest)
			return
		}
		if _, err := db.ExecContext(r.Context(), `UPDATE outbox SET state='sending' WHERE request_id=?`, command.ClientRequestID); err != nil {
			http.Error(w, "failed to prepare send request", http.StatusInternalServerError)
			return
		}
		otid := methods.GenerateEpochID()
		sendCtx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		send := textSend{request: command.ClientRequestID, thread: threadID, self: self, body: command.Body, replyID: command.ReplyToMessageID, mentions: command.Mentions, mentionsJSON: mentionsJSON, otid: otid}
		ack := sendAck{state: "failed"}
		defer func() {
			ctx, done := context.WithTimeout(context.Background(), 5*time.Second)
			defer done()
			state.mu.RLock()
			sameAccount := state.userID == self
			state.mu.RUnlock()
			if !sameAccount {
				http.Error(w, "account changed", http.StatusConflict)
				return
			}
			if err := send.save(ctx, db, ack); err != nil {
				_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
				ack = sendAck{state: "uncertain"}
			}
			if ack.state == "sent" && state.events != nil {
				state.events.Notify()
			}
			writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": ack.state, "messageID": ack.id, "offlineThreadingID": strconv.FormatInt(otid, 10)})
		}()
		if send.replyID != "" {
			if err := db.QueryRowContext(sendCtx, `SELECT sender_id,body FROM messages WHERE id=? AND thread_id=?`, send.replyID, command.ThreadID).Scan(&send.replySender, &send.replyBody); err != nil || send.replySender <= 0 {
				return
			}
		}
		if encrypted {
			if owner == self {
				ack = send.sendEncrypted(sendCtx, waClient, group)
			}
			return
		}
		task := &socket.SendMessageTask{
			ThreadId:         threadID,
			Otid:             otid,
			Source:           table.MESSENGER_INBOX_IN_THREAD,
			SendType:         table.TEXT,
			SyncGroup:        1,
			Text:             command.Body,
			MentionData:      buildLightspeedMentions(threadID, command.Mentions).ToData(),
			InitiatingSource: table.FACEBOOK_INBOX,
		}
		if send.replyID != "" {
			task.ReplyMetaData = &socket.ReplyMetaData{ReplyMessageId: send.replyID, ReplySourceType: 1, ReplySender: send.replySender}
		}
		if client == nil || connectionState != "connected" {
			return
		}
		if err := client.WaitUntilCanSendMessages(sendCtx, 15*time.Second); err != nil {
			return
		}
		ack.state = "uncertain"
		response, err := client.ExecuteTasks(sendCtx, task)
		if err != nil {
			return
		}
		ack = lightspeedAck(response, otid)
		if response != nil {
			if err := persistTable(sendCtx, db, response, state.events); err != nil {
				log.Print("text send: sync table persistence failed")
			}
		}
	})
}

func registerMediaSendRoute(mux *http.ServeMux, state *messengerRuntime, db *sql.DB) {
	mux.HandleFunc("POST /v1/messages/media", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			ClientRequestID string `json:"clientRequestID"`
			ThreadID        string `json:"threadID"`
			StagingPath     string `json:"stagingPath"`
			Filename        string `json:"filename"`
			MimeType        string `json:"mimeType"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 32*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil || command.ClientRequestID == "" || command.ThreadID == "" || command.StagingPath == "" || command.Filename == "" || command.MimeType == "" {
			http.Error(w, "clientRequestID, threadID, staged file, filename, and mimeType are required", http.StatusBadRequest)
			return
		}
		if filepath.Base(command.Filename) != command.Filename || strings.ContainsRune(command.Filename, 0) || strings.ContainsAny(command.Filename, "\r\n\"") {
			http.Error(w, "invalid filename", http.StatusBadRequest)
			return
		}
		mediaType, _, err := mime.ParseMediaType(command.MimeType)
		if err != nil {
			http.Error(w, "invalid mimeType", http.StatusBadRequest)
			return
		}
		command.MimeType = mediaType
		threadID, err := strconv.ParseInt(command.ThreadID, 10, 64)
		if err != nil || threadID <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		isGroup, isE2EE, err := loadThreadRoutingFlags(r.Context(), db, command.ThreadID)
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
		relativePath, err := filepath.Rel(stagingCanonical, fileCanonical)
		if err != nil || relativePath == ".." || strings.HasPrefix(relativePath, ".."+string(filepath.Separator)) {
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
		if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > 50*1024*1024 {
			http.Error(w, "attachment must be a regular file smaller than 50 MB", http.StatusBadRequest)
			return
		}
		payload, err := io.ReadAll(io.LimitReader(file, 50*1024*1024+1))
		if err != nil || len(payload) == 0 || len(payload) > 50*1024*1024 {
			http.Error(w, "could not read attachment", http.StatusBadRequest)
			return
		}
		payloadHash, err := outboxstore.FingerprintAttachment(command.ThreadID, command.Filename, command.MimeType, payload)
		if err != nil {
			http.Error(w, "could not fingerprint attachment request", http.StatusInternalServerError)
			return
		}
		created, currentState, err := outboxstore.InsertRequest(r.Context(), db, command.ClientRequestID, command.ThreadID, command.Filename, payloadHash)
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
		ctx, cancel := context.WithTimeout(r.Context(), 5*time.Minute)
		defer cancel()
		attKind := syncdata.InferAttachmentKind(command.MimeType, "file")
		imgW, imgH := messengermedia.DetectImageDimensions(payload)

		if isE2EE {
			if _, err := db.ExecContext(ctx, `UPDATE outbox SET state='sending' WHERE request_id=?`, command.ClientRequestID); err != nil {
				http.Error(w, "could not prepare attachment send", http.StatusInternalServerError)
				return
			}
			sentMsgID, attID, sendErr := sendE2EEMediaMessage(ctx, db, state.events, waClient, selfUserID, command.ThreadID, isGroup, command.Filename, command.MimeType, attKind, payload, imgW, imgH)
			state.mu.RLock()
			sameAccount := state.userID == selfUserID
			state.mu.RUnlock()
			if !sameAccount {
				http.Error(w, "account changed", http.StatusConflict)
				return
			}
			if sendErr != nil {
				log.Print("media send: transport=e2ee outcome=uncertain")
				_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
				writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": "uncertain"})
				return
			}
			if _, err := db.ExecContext(context.Background(), `UPDATE outbox SET state='sent',message_id=? WHERE request_id=?`, sentMsgID, command.ClientRequestID); err != nil {
				http.Error(w, "attachment sent but local send status could not be saved", http.StatusInternalServerError)
				return
			}
			writeJSON(w, map[string]string{
				"clientRequestID": command.ClientRequestID,
				"state":           "sent",
				"messageID":       sentMsgID,
				"attachmentID":    attID,
			})
			return
		}

		if err := client.WaitUntilCanSendMessages(ctx, 15*time.Second); err != nil {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='failed' WHERE request_id=?`, command.ClientRequestID)
			writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": "failed"})
			return
		}
		upload, err := client.GetHTTP().SendMercuryUploadRequest(ctx, threadID, &httpclient.MercuryUploadMedia{Filename: command.Filename, MimeType: command.MimeType, MediaData: payload})
		if err != nil || upload == nil || upload.Payload.RealMetadata == nil || upload.Payload.RealMetadata.GetFbId() == 0 {
			log.Print("media send: transport=lightspeed stage=upload outcome=failed")
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='failed' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "Messenger attachment upload failed", http.StatusBadGateway)
			return
		}
		otid := methods.GenerateEpochID()
		if _, err := db.ExecContext(ctx, `UPDATE outbox SET state='sending' WHERE request_id=?`, command.ClientRequestID); err != nil {
			http.Error(w, "could not prepare attachment send", http.StatusInternalServerError)
			return
		}
		response, err := client.ExecuteTasks(ctx, &socket.SendMessageTask{ThreadId: threadID, Otid: otid, Source: table.MESSENGER_INBOX_IN_THREAD, SendType: table.MEDIA, AttachmentFBIds: []int64{upload.Payload.RealMetadata.GetFbId()}, SyncGroup: 1, InitiatingSource: table.FACEBOOK_INBOX})
		state.mu.RLock()
		sameAccount := state.userID == selfUserID
		state.mu.RUnlock()
		if !sameAccount {
			http.Error(w, "account changed", http.StatusConflict)
			return
		}
		if err != nil {
			log.Print("media send: transport=lightspeed outcome=uncertain")
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "attachment send result is uncertain; check the conversation before retrying", http.StatusBadGateway)
			return
		}
		if err := persistTable(ctx, db, response, state.events); err != nil {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "attachment sent but local state could not be updated", http.StatusInternalServerError)
			return
		}
		fbIDStr := strconv.FormatInt(upload.Payload.RealMetadata.GetFbId(), 10)
		ack := lightspeedAck(response, otid)
		if ack.state != "sent" {
			log.Printf("media send: transport=lightspeed outcome=%s", ack.state)
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state=? WHERE request_id=?`, ack.state, command.ClientRequestID)
			writeJSON(w, map[string]string{"clientRequestID": command.ClientRequestID, "state": ack.state})
			return
		}
		sentMsgID, err := ensureSentLightspeedMediaPersisted(ctx, db, state.events, response, command.ThreadID, selfUserID, otid, fbIDStr, command.Filename, command.MimeType, attKind, payload, imgW, imgH)
		if err != nil {
			_, _ = db.ExecContext(context.Background(), `UPDATE outbox SET state='uncertain' WHERE request_id=?`, command.ClientRequestID)
			http.Error(w, "attachment acknowledged but local storage could not be updated", http.StatusInternalServerError)
			return
		}
		if _, err := db.ExecContext(context.Background(), `UPDATE outbox SET state='sent',message_id=? WHERE request_id=?`, sentMsgID, command.ClientRequestID); err != nil {
			http.Error(w, "attachment sent but local send status could not be saved", http.StatusInternalServerError)
			return
		}
		writeJSON(w, map[string]string{
			"clientRequestID":    command.ClientRequestID,
			"state":              "sent",
			"offlineThreadingID": strconv.FormatInt(otid, 10),
			"messageID":          sentMsgID,
			"attachmentID":       fbIDStr,
		})
	})
}
