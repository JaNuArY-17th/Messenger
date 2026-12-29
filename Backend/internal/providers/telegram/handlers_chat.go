package telegram

import (
	"bytes"
	"io"
	"mime"
	"net/http"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func (s *runtimeState) handleInbox(w http.ResponseWriter, r *http.Request) {
	client := s.requireClient(w)
	if client == nil {
		return
	}
	folderID := parseIntQuery(r, "folderId", 0)
	if folderID < 0 {
		http.Error(w, "folderId must be >= 0", http.StatusBadRequest)
		return
	}
	limit := parseIntQuery(r, "limit", 50)
	if limit <= 0 || limit > 200 {
		limit = 50
	}
	cursor := r.URL.Query().Get("cursor")
	resp, err := client.GetInbox(r.Context(), folderID, limit, cursor)
	if err != nil {
		s.handleClientError(w, err)
		return
	}
	acct := s.account()
	for _, t := range resp.Threads {
		_ = upsertThread(s.db, acct, t)
	}
	if len(resp.Folders) > 0 {
		_ = upsertFolders(s.db, acct, resp.Folders)
	}
	if resp.Threads == nil {
		resp.Threads = []Thread{}
	}
	if resp.Folders == nil {
		resp.Folders = []Folder{}
	}
	resp.Revision = s.revision.Load()
	httpapi.WriteJSON(w, resp)
}

func (s *runtimeState) handleSearch(w http.ResponseWriter, r *http.Request) {
	query := strings.TrimSpace(r.URL.Query().Get("q"))
	if query == "" {
		httpapi.WriteJSON(w, SearchResponse{Threads: []Thread{}, Messages: []Message{}})
		return
	}
	limit := parseIntQuery(r, "limit", 30)
	if limit <= 0 || limit > 100 {
		limit = 30
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	resp, err := client.Search(r.Context(), query, limit)
	if err != nil {
		writeClientError(w, err)
		return
	}
	if resp.Threads == nil {
		resp.Threads = []Thread{}
	}
	if resp.Messages == nil {
		resp.Messages = []Message{}
	}
	httpapi.WriteJSON(w, resp)
}

func (s *runtimeState) handleResolve(w http.ResponseWriter, r *http.Request) {
	username := strings.TrimPrefix(strings.TrimSpace(r.URL.Query().Get("username")), "@")
	if username == "" {
		http.Error(w, "username is required", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	thread, err := client.ResolveUsername(r.Context(), username)
	if err != nil {
		writeClientError(w, err)
		return
	}
	_ = upsertThread(s.db, s.account(), thread)
	httpapi.WriteJSON(w, thread)
}

func (s *runtimeState) handleGetMessages(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	topicID := parseInt64Query(r, "topicId")
	limit := parseIntQuery(r, "limit", 50)
	if limit <= 0 || limit > 100 {
		limit = 50
	}
	beforeID := parseInt64Query(r, "beforeId")
	afterID := parseInt64Query(r, "afterId")
	client := s.requireClient(w)
	if client == nil {
		return
	}
	resp, err := client.GetMessages(r.Context(), threadID, topicID, limit, beforeID, afterID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	acct := s.account()
	for _, m := range resp.Messages {
		_ = upsertMessage(s.db, acct, m)
	}
	if resp.Messages == nil {
		resp.Messages = []Message{}
	}
	httpapi.WriteJSON(w, resp)
}

func (s *runtimeState) handleSendMessage(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	var req SendMessageRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if strings.TrimSpace(req.Text) == "" {
		http.Error(w, "text is required", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	msg, err := client.SendMessage(r.Context(), threadID, req)
	if err != nil {
		s.handleClientError(w, err)
		return
	}
	if req.ScheduleDate > 0 {
		_ = upsertScheduled(s.db, s.account(), threadID, []ScheduledMessage{{
			ID:           msg.ID,
			ThreadID:     threadID,
			Text:         msg.Text,
			ScheduleDate: req.ScheduleDate,
			TopicID:      req.TopicID,
		}})
	} else {
		_ = upsertMessage(s.db, s.account(), msg)
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, msg)
}

func (s *runtimeState) handleSendMedia(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	if err := r.ParseMultipartForm(maxMediaDownloadBytes); err != nil {
		http.Error(w, "invalid multipart upload", http.StatusBadRequest)
		return
	}
	file, header, err := r.FormFile("file")
	if err != nil {
		http.Error(w, "file is required", http.StatusBadRequest)
		return
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, maxMediaDownloadBytes+1))
	if err != nil {
		http.Error(w, "failed to read upload", http.StatusBadRequest)
		return
	}
	if int64(len(data)) > maxMediaDownloadBytes {
		http.Error(w, "upload exceeds maximum allowed size", http.StatusRequestEntityTooLarge)
		return
	}
	kind := strings.TrimSpace(r.FormValue("kind"))
	if kind == "" {
		kind = "document"
	}
	mimeType := header.Header.Get("Content-Type")
	if mimeType == "" {
		mimeType = http.DetectContentType(data)
	}
	replyToID, _ := strconv.ParseInt(r.FormValue("replyToId"), 10, 64)
	topicID, _ := strconv.ParseInt(r.FormValue("topicId"), 10, 64)
	silent, _ := strconv.ParseBool(r.FormValue("silent"))
	spoiler, _ := strconv.ParseBool(r.FormValue("spoiler"))
	client := s.requireClient(w)
	if client == nil {
		return
	}
	msg, err := client.SendMedia(r.Context(), threadID, SendMediaRequest{
		Kind:      kind,
		FileName:  filepath.Base(header.Filename),
		MimeType:  mimeType,
		Data:      data,
		Caption:   r.FormValue("caption"),
		ReplyToID: replyToID,
		TopicID:   topicID,
		Silent:    silent,
		Spoiler:   spoiler,
	})
	if err != nil {
		s.handleClientError(w, err)
		return
	}
	_ = upsertMessage(s.db, s.account(), msg)
	s.revision.Add(1)
	httpapi.WriteJSON(w, msg)
}

func (s *runtimeState) handleEditMessage(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	msgID, ok := parseInt64Path(w, r, "msgId")
	if !ok {
		return
	}
	var req EditMessageRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if strings.TrimSpace(req.Text) == "" {
		http.Error(w, "text is required", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	msg, err := client.EditMessage(r.Context(), threadID, msgID, req)
	if err != nil {
		s.handleClientError(w, err)
		return
	}
	_ = upsertMessage(s.db, s.account(), msg)
	s.revision.Add(1)
	httpapi.WriteJSON(w, msg)
}

func (s *runtimeState) handleDeleteMessage(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	msgID, ok := parseInt64Path(w, r, "msgId")
	if !ok {
		return
	}
	revoke := true
	if raw := r.URL.Query().Get("revoke"); raw != "" {
		if parsed, err := strconv.ParseBool(raw); err == nil {
			revoke = parsed
		}
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.DeleteMessage(r.Context(), threadID, msgID, revoke); err != nil {
		writeClientError(w, err)
		return
	}
	_ = deleteMessageRecord(s.db, s.account(), threadID, msgID)
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{"deleted": true, "id": msgID})
}

func (s *runtimeState) handleReactMessage(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	msgID, ok := parseInt64Path(w, r, "msgId")
	if !ok {
		return
	}
	var req ReactRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.ReactMessage(r.Context(), threadID, msgID, req); err != nil {
		writeClientError(w, err)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{"ok": true})
}

func (s *runtimeState) handlePinMessage(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	msgID, ok := parseInt64Path(w, r, "msgId")
	if !ok {
		return
	}
	var req PinMessageRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.PinMessage(r.Context(), threadID, msgID, req); err != nil {
		writeClientError(w, err)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{"ok": true, "pinned": !req.Unpin})
}

func (s *runtimeState) handleForwardMessages(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	var req ForwardRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if req.FromThreadID == "" || len(req.MessageIDs) == 0 {
		http.Error(w, "fromThreadId and messageIds are required", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	msgs, err := client.ForwardMessages(r.Context(), threadID, req)
	if err != nil {
		writeClientError(w, err)
		return
	}
	if msgs == nil {
		msgs = []Message{}
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{"messages": msgs})
}

func (s *runtimeState) handleMarkRead(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	var req ReadRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.MarkRead(r.Context(), threadID, req); err != nil {
		writeClientError(w, err)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{"ok": true})
}

func (s *runtimeState) handleTyping(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	var req TypingRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.SendTyping(r.Context(), threadID, req); err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, map[string]any{"ok": true})
}

func isSafeInlineMIME(mimeType string) bool {
	mt := strings.ToLower(strings.TrimSpace(strings.Split(mimeType, ";")[0]))
	switch mt {
	case "image/jpeg", "image/png", "image/webp", "image/gif",
		"video/mp4", "video/webm", "video/quicktime",
		"audio/ogg", "audio/mpeg", "audio/mp4", "audio/aac", "audio/wav",
		"application/x-tgsticker":
		return true
	default:
		return false
	}
}

func (s *runtimeState) handleDownloadMedia(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	msgID, ok := parseInt64Path(w, r, "msgId")
	if !ok {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	dl, err := client.DownloadMedia(r.Context(), threadID, msgID)
	if err != nil {
		s.handleClientError(w, err)
		return
	}
	if dl.MimeType == "" {
		dl.MimeType = "application/octet-stream"
	}
	w.Header().Set("Content-Type", dl.MimeType)
	w.Header().Set("X-Content-Type-Options", "nosniff")
	disposition := "inline"
	if !isSafeInlineMIME(dl.MimeType) || dl.FileName != "" {
		disposition = "attachment"
	}
	params := map[string]string{}
	if dl.FileName != "" {
		params["filename"] = filepath.Base(dl.FileName)
	}
	if cd := mime.FormatMediaType(disposition, params); cd != "" {
		w.Header().Set("Content-Disposition", cd)
	}
	http.ServeContent(w, r, filepath.Base(dl.FileName), time.Time{}, bytes.NewReader(dl.Data))
}

func (s *runtimeState) handleDownloadAvatar(w http.ResponseWriter, r *http.Request) {
	peerID := strings.TrimSpace(r.PathValue("peerId"))
	if peerID == "" {
		http.Error(w, "invalid peerId", http.StatusBadRequest)
		return
	}
	photoID := parseInt64Query(r, "v")
	cacheKey := ""
	if photoID != 0 {
		cacheKey = peerID + ":" + strconv.FormatInt(photoID, 10)
		if cached, ok := s.cachedAvatar(cacheKey); ok {
			writeAvatarResponse(w, cached)
			return
		}
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	dl, err := client.DownloadAvatar(r.Context(), peerID, photoID)
	if err != nil {
		s.handleClientError(w, err)
		return
	}
	if len(dl.Data) == 0 {
		http.Error(w, "avatar not found", http.StatusNotFound)
		return
	}
	if cacheKey != "" {
		s.storeAvatar(cacheKey, dl)
	}
	writeAvatarResponse(w, dl)
}

func writeAvatarResponse(w http.ResponseWriter, dl MediaDownload) {
	mimeType := strings.TrimSpace(dl.MimeType)
	if mimeType == "" || !strings.HasPrefix(strings.ToLower(mimeType), "image/") {
		mimeType = "image/jpeg"
	}
	w.Header().Set("Content-Type", mimeType)
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Cache-Control", "private, max-age=3600")
	w.Header().Set("Content-Length", strconv.Itoa(len(dl.Data)))
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(dl.Data)
}

func (s *runtimeState) handleMuteThread(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	var req MuteRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.SetMuted(r.Context(), threadID, req.Muted); err != nil {
		writeClientError(w, err)
		return
	}
	if s.db != nil {
		_, _ = s.db.ExecContext(r.Context(), `UPDATE telegram_threads SET is_muted=? WHERE account_id=? AND thread_id=?`, boolToInt(req.Muted), s.account(), threadID)
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{"ok": true, "muted": req.Muted})
}

func (s *runtimeState) handlePinThread(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	var req PinThreadRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.SetPinned(r.Context(), threadID, req.Pinned); err != nil {
		writeClientError(w, err)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{"ok": true, "pinned": req.Pinned})
}

func (s *runtimeState) handleArchiveThread(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	var req ArchiveRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.SetArchived(r.Context(), threadID, req.Archived); err != nil {
		writeClientError(w, err)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{"ok": true, "archived": req.Archived})
}

func (s *runtimeState) handleGetMembers(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	client := s.requireClient(w)
	if client == nil {
		return
	}
	members, err := client.GetMembers(r.Context(), threadID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	if members == nil {
		members = []Member{}
	}
	httpapi.WriteJSON(w, map[string]any{"members": members})
}

func (s *runtimeState) handleGetStickers(w http.ResponseWriter, r *http.Request) {
	client := s.requireClient(w)
	if client == nil {
		return
	}
	packs, err := client.GetStickerPacks(r.Context())
	if err != nil {
		writeClientError(w, err)
		return
	}
	if packs == nil {
		packs = []StickerPack{}
	}
	httpapi.WriteJSON(w, map[string]any{"packs": packs})
}
