package telegram

import (
	"errors"
	"net/http"
	"strings"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func (s *runtimeState) handleSavedMessages(w http.ResponseWriter, r *http.Request) {
	client := s.requireClient(w)
	if client == nil {
		return
	}
	thread, err := client.GetSavedMessages(r.Context())
	if err != nil {
		writeClientError(w, err)
		return
	}
	_ = upsertThread(s.db, s.account(), thread)
	httpapi.WriteJSON(w, thread)
}

func (s *runtimeState) handleFolders(w http.ResponseWriter, r *http.Request) {
	client := s.requireClient(w)
	if client == nil {
		return
	}
	folders, err := client.GetFolders(r.Context())
	if err != nil {
		writeClientError(w, err)
		return
	}
	if folders == nil {
		folders = []Folder{}
	}
	_ = upsertFolders(s.db, s.account(), folders)
	httpapi.WriteJSON(w, map[string]any{"folders": folders})
}

func (s *runtimeState) handleGetTopics(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	client := s.requireClient(w)
	if client == nil {
		return
	}
	topics, err := client.GetTopics(r.Context(), threadID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	if topics == nil {
		topics = []ForumTopic{}
	}
	_ = upsertTopics(s.db, s.account(), threadID, topics)
	httpapi.WriteJSON(w, map[string]any{"topics": topics})
}

func (s *runtimeState) handleCreateTopic(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	var req CreateTopicRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	req.Title = strings.TrimSpace(req.Title)
	if req.Title == "" {
		http.Error(w, "title is required", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	topic, err := client.CreateTopic(r.Context(), threadID, req)
	if err != nil {
		writeClientError(w, err)
		return
	}
	_ = upsertTopics(s.db, s.account(), threadID, []ForumTopic{topic})
	s.revision.Add(1)
	httpapi.WriteJSON(w, topic)
}

func (s *runtimeState) handleCloseTopic(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	topicID, ok := parseInt64Path(w, r, "topicId")
	if !ok {
		return
	}
	var req CloseTopicRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.SetTopicClosed(r.Context(), threadID, topicID, req.Closed); err != nil {
		writeClientError(w, err)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{"ok": true, "closed": req.Closed})
}

func (s *runtimeState) handleGetScheduled(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	client := s.requireClient(w)
	if client == nil {
		return
	}
	items, err := client.GetScheduledMessages(r.Context(), threadID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	if items == nil {
		items = []ScheduledMessage{}
	}
	_ = upsertScheduled(s.db, s.account(), threadID, items)
	httpapi.WriteJSON(w, map[string]any{"messages": items})
}

func (s *runtimeState) handleDeleteScheduled(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	msgID, ok := parseInt64Path(w, r, "msgId")
	if !ok {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.DeleteScheduledMessage(r.Context(), threadID, msgID); err != nil {
		writeClientError(w, err)
		return
	}
	_ = deleteScheduledRecord(s.db, s.account(), threadID, msgID)
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{"deleted": true, "id": msgID})
}

func (s *runtimeState) handleSendScheduledNow(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	msgID, ok := parseInt64Path(w, r, "msgId")
	if !ok {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	msg, err := client.SendScheduledNow(r.Context(), threadID, msgID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	_ = deleteScheduledRecord(s.db, s.account(), threadID, msgID)
	_ = upsertMessage(s.db, s.account(), msg)
	s.revision.Add(1)
	httpapi.WriteJSON(w, msg)
}

func (s *runtimeState) handleSetTTL(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	var req TTLRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if req.Seconds < 0 {
		http.Error(w, "seconds must be >= 0", http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	if err := client.SetTTL(r.Context(), threadID, req.Seconds); err != nil {
		writeClientError(w, err)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]any{"ok": true, "seconds": req.Seconds})
}

func validateCreatePollRequest(req CreatePollRequest) error {
	if strings.TrimSpace(req.Question) == "" {
		return errors.New("question is required")
	}
	if len(req.Options) < 2 || len(req.Options) > 10 {
		return errors.New("polls must have between 2 and 10 options")
	}
	for _, opt := range req.Options {
		if strings.TrimSpace(opt) == "" {
			return errors.New("poll options must not be empty")
		}
	}
	if req.CorrectOptionIndex != nil {
		if *req.CorrectOptionIndex < 0 || *req.CorrectOptionIndex >= len(req.Options) {
			return errors.New("correctOptionIndex out of range")
		}
	}
	return nil
}

func (s *runtimeState) handleCreatePoll(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	var req CreatePollRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	req.Question = strings.TrimSpace(req.Question)
	if err := validateCreatePollRequest(req); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	msg, err := client.CreatePoll(r.Context(), threadID, req)
	if err != nil {
		s.handleClientError(w, err)
		return
	}
	_ = upsertMessage(s.db, s.account(), msg)
	s.revision.Add(1)
	httpapi.WriteJSON(w, msg)
}

func (s *runtimeState) handlePollVote(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	msgID, ok := parseInt64Path(w, r, "msgId")
	if !ok {
		return
	}
	var req PollVoteRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if len(req.OptionIndices) == 0 {
		http.Error(w, "optionIndices is required", http.StatusBadRequest)
		return
	}
	for _, idx := range req.OptionIndices {
		if idx < 0 {
			http.Error(w, "optionIndices must be >= 0", http.StatusBadRequest)
			return
		}
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	poll, err := client.VotePoll(r.Context(), threadID, msgID, req.OptionIndices)
	if err != nil {
		s.handleClientError(w, err)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, poll)
}

func (s *runtimeState) handleGetComments(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	msgID, ok := parseInt64Path(w, r, "msgId")
	if !ok {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	comments, err := client.GetComments(r.Context(), threadID, msgID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	if comments == nil {
		comments = []Message{}
	}
	httpapi.WriteJSON(w, map[string]any{"messages": comments})
}

func (s *runtimeState) handleGetBotCommands(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	client := s.requireClient(w)
	if client == nil {
		return
	}
	cmds, err := client.GetBotCommands(r.Context(), threadID)
	if err != nil {
		writeClientError(w, err)
		return
	}
	if cmds == nil {
		cmds = []BotCommand{}
	}
	httpapi.WriteJSON(w, map[string]any{"commands": cmds})
}

func (s *runtimeState) handleInvokeCallback(w http.ResponseWriter, r *http.Request) {
	threadID := r.PathValue("id")
	msgID, ok := parseInt64Path(w, r, "msgId")
	if !ok {
		return
	}
	var req CallbackRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	client := s.requireClient(w)
	if client == nil {
		return
	}
	resp, err := client.InvokeCallback(r.Context(), threadID, msgID, req.Data)
	if err != nil {
		writeClientError(w, err)
		return
	}
	httpapi.WriteJSON(w, resp)
}
