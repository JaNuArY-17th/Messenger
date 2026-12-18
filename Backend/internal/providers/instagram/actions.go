package instagram

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"

	"go.mau.fi/mautrix-meta/pkg/instameow/slidetypes"
	"go.mau.fi/mautrix-meta/pkg/messagix/httpclient"
	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
)

func (s *runtimeState) action(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var input struct {
		Action    string `json:"action"`
		MessageID string `json:"messageID"`
		Text      string `json:"text"`
	}
	if !decode(w, r, &input) {
		return
	}
	if !validID(id) || input.MessageID == "" || len(input.MessageID) > 256 {
		http.Error(w, "Invalid message", 400)
		return
	}
	client, _, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	var err error
	switch input.Action {
	case "react", "unreact":
		if input.Text == "" || len(input.Text) > 64 {
			http.Error(w, "Invalid reaction", 400)
			return
		}
		status := slidetypes.ReactionStatusCreated
		if input.Action == "unreact" {
			status = slidetypes.ReactionStatusDeleted
		}
		_, err = client.SendReaction(r.Context(), &slidetypes.CreateReactionRequest{Input: slidetypes.ReactionInput{
			Emoji: input.Text, MessageID: input.MessageID, ReactionStatus: status, ThreadID: id}})
	case "edit":
		if strings.TrimSpace(input.Text) == "" {
			http.Error(w, "Empty message", 400)
			return
		}
		_, err = client.EditMessage(r.Context(), &slidetypes.EditMessageRequest{ThreadID: id, TargetMessageID: input.MessageID,
			Body: slidetypes.SensitiveString{Value: input.Text}, OfflineThreadingID: strconv.FormatInt(methods.GenerateEpochID(), 10)})
	case "unsend":
		longID := s.longThreadID(id)
		if longID == "" {
			info, lookupErr := client.GetThread(r.Context(), slidetypes.MakeGetThreadInfoRequest(id))
			if lookupErr != nil || info == nil || info.ThreadInfo.AsIGDirectThread == nil {
				fail(w)
				return
			}
			longID = info.ThreadInfo.AsIGDirectThread.ThreadID
			s.rememberThreadID(id, longID)
		}
		if longID == "" {
			http.Error(w, "Thread mapping unavailable", 409)
			return
		}
		_, err = client.UnsendMessage(r.Context(), &slidetypes.UnsendMessageRequest{MessageID: input.MessageID, SendData: slidetypes.SendData{ThreadID: longID}})
	default:
		http.Error(w, "Unknown action", 400)
		return
	}
	if err != nil {
		fail(w)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "done"})
}

// Media is uploaded through the Instagram web client before the message is sent.
func (s *runtimeState) sendMedia(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var input struct {
		RequestID string `json:"requestID"`
		Filename  string `json:"filename"`
		MIME      string `json:"mime"`
		ReplyTo   string `json:"replyTo"`
		Data      []byte `json:"data"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 28<<20)
	if err := json.NewDecoder(r.Body).Decode(&input); err != nil {
		http.Error(w, "Invalid media", 400)
		return
	}
	if !validID(id) || input.RequestID == "" || len(input.RequestID) > 128 || len(input.ReplyTo) > 256 || len(input.Data) == 0 || len(input.Data) > 20<<20 ||
		!(strings.HasPrefix(input.MIME, "image/") || strings.HasPrefix(input.MIME, "video/") || strings.HasPrefix(input.MIME, "audio/")) {
		http.Error(w, "Unsupported media", 400)
		return
	}
	client, account, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	longID := s.longThreadID(id)
	if longID == "" {
		info, err := client.GetThread(r.Context(), slidetypes.MakeGetThreadInfoRequest(id))
		if err != nil || info == nil || info.ThreadInfo.AsIGDirectThread == nil {
			fail(w)
			return
		}
		longID = info.ThreadInfo.AsIGDirectThread.ThreadID
		s.rememberThreadID(id, longID)
	}
	if longID == "" {
		http.Error(w, "Thread mapping unavailable", 409)
		return
	}
	fingerprint := fmt.Sprintf("media:%x", sha256.Sum256(input.Data))
	if input.ReplyTo != "" {
		fingerprint += "\x00" + input.ReplyTo
	}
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
	upload, err := client.GetHTTP().SendInstagramRUploadRequest(r.Context(), &httpclient.MercuryUploadMedia{Filename: input.Filename, MimeType: input.MIME, MediaData: input.Data})
	if err == nil && upload > 0 {
		request := &slidetypes.SendMediaRequest{AttachmentFBID: strconv.FormatInt(upload, 10),
			ThreadID: longID, OfflineThreadingID: strconv.FormatInt(methods.GenerateEpochID(), 10)}
		if input.ReplyTo != "" {
			request.ReplyToMessageID = &input.ReplyTo
		}
		response, sendErr := client.SendMedia(r.Context(), request)
		if sendErr == nil && response != nil && response.Message.MessageID != "" {
			state = "sent"
			messageID = response.Message.MessageID
		}
	} else {
		state = "upload_failed"
	}
	if _, err := s.db.ExecContext(context.Background(), "UPDATE instagram_sends SET state=?,message_id=? WHERE account=? AND request_id=?", state, messageID, account, input.RequestID); err != nil {
		fail(w)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": state})
}

// Forward an existing attachment using the SDK's media forwarding fields.
func (s *runtimeState) forwardMedia(w http.ResponseWriter, r *http.Request) {
	target := r.PathValue("id")
	var input struct {
		RequestID  string `json:"requestID"`
		Source     string `json:"source"`
		Attachment string `json:"attachment"`
		Own        bool   `json:"own"`
	}
	if !decode(w, r, &input) {
		return
	}
	attachment, parseErr := strconv.ParseInt(input.Attachment, 10, 64)
	if !validID(target) || !validID(input.Source) || target == input.Source || parseErr != nil || attachment <= 0 || input.RequestID == "" || len(input.RequestID) > 128 {
		http.Error(w, "Invalid forwarding request", 400)
		return
	}
	client, account, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	resolveLongID := func(id string) string {
		if longID := s.longThreadID(id); longID != "" {
			return longID
		}
		info, err := client.GetThread(r.Context(), slidetypes.MakeGetThreadInfoRequest(id))
		if err != nil || info == nil || info.ThreadInfo.AsIGDirectThread == nil {
			return ""
		}
		longID := info.ThreadInfo.AsIGDirectThread.ThreadID
		s.rememberThreadID(id, longID)
		return longID
	}
	sourceLong, targetLong := resolveLongID(input.Source), resolveLongID(target)
	if sourceLong == "" || targetLong == "" {
		fail(w)
		return
	}
	fingerprint := fmt.Sprintf("media:forward:%s:%s:%t", input.Attachment, sourceLong, input.Own)
	result, err := s.db.ExecContext(r.Context(), "INSERT OR IGNORE INTO instagram_sends(account,request_id,thread_id,body,state,created_at) VALUES(?,?,?,?, 'pending',?)", account, input.RequestID, target, fingerprint, time.Now().UnixMilli())
	if err != nil {
		fail(w)
		return
	}
	count, _ := result.RowsAffected()
	if count == 0 {
		var threadID, body, state string
		err = s.db.QueryRowContext(r.Context(), "SELECT thread_id,body,state FROM instagram_sends WHERE account=? AND request_id=?", account, input.RequestID).Scan(&threadID, &body, &state)
		if err != nil || threadID != target || body != fingerprint {
			http.Error(w, "Request ID conflict", 409)
			return
		}
		httpapi.WriteJSON(w, map[string]string{"state": state})
		return
	}
	response, sendErr := client.SendMedia(r.Context(), &slidetypes.SendMediaRequest{
		AttachmentFBID: input.Attachment, ThreadID: targetLong,
		OfflineThreadingID:    strconv.FormatInt(methods.GenerateEpochID(), 10),
		ForwardedFromThreadID: &sourceLong, IsForwardedFromOwnMessage: &input.Own,
	})
	state, messageID := "uncertain", ""
	if sendErr == nil && response != nil && response.Message.MessageID != "" {
		state, messageID = "sent", response.Message.MessageID
	}
	if _, err = s.db.ExecContext(context.Background(), "UPDATE instagram_sends SET state=?,message_id=? WHERE account=? AND request_id=?", state, messageID, account, input.RequestID); err != nil {
		fail(w)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": state})
}
