package instagram

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode/utf16"

	"messenger-native/backend/internal/infrastructure/httpapi"

	"go.mau.fi/mautrix-meta/pkg/instameow/slidetypes"
	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
)

const messageHistoryPageSize = 50

func (s *runtimeState) messages(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !validID(id) {
		http.Error(w, "Invalid thread", 400)
		return
	}
	client, accountID, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	mapSlidePage := func(list *slidetypes.SlideMessages) instagramPageResult {
		out := instagramPageResult{messages: []message{}}
		if list == nil {
			return out
		}
		out.nextCursor = list.PageInfo.EndCursor
		out.hasMore = list.PageInfo.HasNextPage
		for _, edge := range list.Edges {
			if edge.Node == nil || edge.Node.MessageID == "" {
				continue
			}
			if isReactionActionLog(edge.Node) {
				out.ignoredIDs = append(out.ignoredIDs, edge.Node.MessageID)
				continue
			}
			out.messages = append(out.messages, mapMessage(edge.Node, id, client.GetOwnFBID()))
		}
		// Some responses contain only the reply ID. Resolve it from this page
		// when the original is available.
		byID := make(map[string]message, len(out.messages))
		for _, m := range out.messages {
			byID[m.ID] = m
		}
		for i := range out.messages {
			q := out.messages[i].ReplyTo
			if q == nil || q.Attachment != nil {
				continue
			}
			original, ok := byID[q.TargetID]
			if !ok || original.ID == out.messages[i].ID {
				continue
			}
			if q.SenderName == "" {
				q.SenderName = original.SenderName
			}
			if q.Snippet == "" {
				q.Snippet = original.Body
			}
			for _, a := range original.Attachments {
				if a.Kind == "link" {
					q.Snippet = a.URL
					break
				}
				if (a.Kind == "image" || a.Kind == "sticker") && a.URL != "" {
					copy := a
					q.Attachment = &copy
					break
				}
			}
		}
		return out
	}
	fetchCursorPage := func(fetchCursor string) func(context.Context) (instagramPageResult, error) {
		return func(ctx context.Context) (instagramPageResult, error) {
			c := fetchCursor
			resp, err := client.PaginateMessages(ctx, &slidetypes.PaginateMessagesRequest{
				AfterCursor:             &c,
				ThreadID:                id,
				FirstN:                  messageHistoryPageSize,
				InitialMessagePageCount: messageHistoryPageSize,
			})
			if err != nil || resp == nil || resp.ThreadInfo.AsIGDirectThread == nil {
				if err == nil {
					err = context.Canceled
				}
				return instagramPageResult{}, err
			}
			return mapSlidePage(resp.ThreadInfo.AsIGDirectThread.Messages), nil
		}
	}

	var page instagramPageResult
	reqCursor := r.URL.Query().Get("cursor")
	if reqCursor != "" {
		res, err := s.historyCache.GetOrFetch(r.Context(), accountID, id, reqCursor, fetchCursorPage(reqCursor))
		if err != nil {
			fail(w)
			return
		}
		page = res
		s.bgWG.Add(1)
		go func(p instagramPageResult) {
			defer s.bgWG.Done()
			saveCtx, cancel := context.WithTimeout(s.sessionCtx(), 10*time.Second)
			defer cancel()
			saveInstagramPage(saveCtx, s.db, accountID, id, p, false)
		}(page)
	} else {
		forceRefresh := r.URL.Query().Get("refresh") == "1"
		if !forceRefresh {
			if cached, ok := loadInstagramCachedInitialPage(r.Context(), s.db, accountID, id, messageHistoryPageSize); ok {
				page = cached
				// Refresh latest messages in the background so opening a cached thread is instant (<2ms).
				s.bgWG.Add(1)
				go func() {
					defer s.bgWG.Done()
					bgCtx, cancel := context.WithTimeout(s.sessionCtx(), 20*time.Second)
					defer cancel()
					resp, err := client.GetThread(bgCtx, slidetypes.MakeGetThreadInfoRequest(id))
					if err != nil || resp == nil || resp.ThreadInfo.AsIGDirectThread == nil {
						return
					}
					s.mu.RLock()
					sameClient := s.client == client
					s.mu.RUnlock()
					if !sameClient {
						return
					}
					s.rememberThreadIDForClient(client, id, resp.ThreadInfo.AsIGDirectThread.ThreadID)
					fresh := mapSlidePage(resp.ThreadInfo.AsIGDirectThread.SlideMessages)
					saveInstagramPage(bgCtx, s.db, accountID, id, fresh, true)
					if fresh.hasMore && fresh.nextCursor != "" {
						s.historyCache.PrefetchNext(s.sessionCtx(), accountID, id, fresh.nextCursor, fetchCursorPage(fresh.nextCursor))
					}
					s.revision.Add(1)
				}()
			}
		}
		if len(page.messages) == 0 {
			resp, err := client.GetThread(r.Context(), slidetypes.MakeGetThreadInfoRequest(id))
			if err != nil || resp == nil || resp.ThreadInfo.AsIGDirectThread == nil {
				fail(w)
				return
			}
			s.rememberThreadIDForClient(client, id, resp.ThreadInfo.AsIGDirectThread.ThreadID)
			page = mapSlidePage(resp.ThreadInfo.AsIGDirectThread.SlideMessages)
			s.bgWG.Add(1)
			go func(p instagramPageResult) {
				defer s.bgWG.Done()
				saveCtx, cancel := context.WithTimeout(s.sessionCtx(), 10*time.Second)
				defer cancel()
				saveInstagramPage(saveCtx, s.db, accountID, id, p, true)
			}(page)
		}
	}
	if page.hasMore && page.nextCursor != "" {
		s.historyCache.PrefetchNext(s.sessionCtx(), accountID, id, page.nextCursor, fetchCursorPage(page.nextCursor))
	}
	httpapi.WriteJSON(w, map[string]any{"messages": page.messages, "nextCursor": page.nextCursor, "hasMore": page.hasMore})
}

func (s *runtimeState) send(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var input struct {
		RequestID   string        `json:"requestID"`
		Body        string        `json:"body"`
		ReplyTo     string        `json:"replyTo"`
		ForwardFrom string        `json:"forwardFrom"`
		ForwardOwn  bool          `json:"forwardOwn"`
		Mentions    []textMention `json:"mentions,omitempty"`
	}
	if !decode(w, r, &input) {
		return
	}
	if !validSendID(id) || input.RequestID == "" || len(input.RequestID) > 128 || strings.TrimSpace(input.Body) == "" || len(input.ReplyTo) > 256 || (input.ForwardFrom != "" && !validID(input.ForwardFrom)) {
		http.Error(w, "Invalid message", 400)
		return
	}
	client, account, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	var forwardLongID string
	if input.ForwardFrom != "" {
		forwardLongID = s.longThreadID(input.ForwardFrom)
		if forwardLongID == "" {
			info, err := client.GetThread(r.Context(), slidetypes.MakeGetThreadInfoRequest(input.ForwardFrom))
			if err != nil || info == nil || info.ThreadInfo.AsIGDirectThread == nil {
				fail(w)
				return
			}
			forwardLongID = info.ThreadInfo.AsIGDirectThread.ThreadID
			s.rememberThreadID(input.ForwardFrom, forwardLongID)
		}
		if forwardLongID == "" {
			http.Error(w, "Source thread unavailable", 409)
			return
		}
	}
	fingerprint := input.Body + "\x00" + input.ReplyTo
	if len(input.Mentions) > 0 {
		if encoded, err := json.Marshal(input.Mentions); err == nil {
			fingerprint += "\x00" + string(encoded)
		}
	}
	if input.ForwardFrom != "" {
		fingerprint += "\x00" + forwardLongID + "\x00" + strconv.FormatBool(input.ForwardOwn)
	}
	// Reserve the request before sending. An interrupted request is never sent again automatically.
	reservation, conflict, err := s.reserveInstagramSend(r.Context(), account, input.RequestID, id, fingerprint)
	if err != nil {
		fail(w)
		return
	}
	if conflict {
		http.Error(w, "Request ID conflict", 409)
		return
	}
	if !reservation.Created {
		httpapi.WriteJSON(w, map[string]string{"state": reservation.State, "messageID": reservation.MessageID})
		return
	}
	otid := strconv.FormatInt(methods.GenerateEpochID(), 10)
	sendBody, socketMentions := prepareInstagramMentions(input.Body, id, input.Mentions)
	req := &slidetypes.SendTextRequest{OfflineThreadingID: otid, Text: slidetypes.SensitiveString{Value: sendBody}}
	if len(socketMentions) > 0 {
		req.Mentions, req.MentionedUserIDs, req.Commands = slidetypes.SocketMentionsToInput(socketMentions)
	}
	if strings.HasPrefix(id, "new-") {
		userID, _ := strconv.ParseInt(strings.TrimPrefix(id, "new-"), 10, 64)
		user, err := client.GetUserForNewDM(r.Context(), userID)
		if err != nil || user == nil || user.Data == nil || user.Data.ID == "" {
			_, _ = s.db.ExecContext(context.Background(), "DELETE FROM instagram_sends WHERE account=? AND request_id=?", account, input.RequestID)
			fail(w)
			return
		}
		req.RecipientIGIDs = []string{user.Data.ID}
	} else {
		req.IGThreadIGID = &id
	}
	if input.ReplyTo != "" {
		req.ReplyToMessageID = &input.ReplyTo
	}
	if forwardLongID != "" {
		req.ForwardedFromThreadID = &forwardLongID
		req.IsForwardedFromOwnMessage = &input.ForwardOwn
	}
	response, err := client.SendMessage(r.Context(), req)
	state, messageID := "uncertain", ""
	if err == nil && response != nil && response.Message.MessageID != "" {
		state = "sent"
		messageID = response.Message.MessageID
	}
	_, saveErr := s.db.ExecContext(context.Background(), "UPDATE instagram_sends SET state=?,message_id=? WHERE account=? AND request_id=?", state, messageID, account, input.RequestID)
	if saveErr != nil && !errors.Is(saveErr, context.Canceled) {
		http.Error(w, "Send confirmation could not be saved", 502)
		return
	}
	s.revision.Add(1)
	result := map[string]string{"state": state, "messageID": messageID}
	if state == "sent" && strings.HasPrefix(id, "new-") {
		userID, _ := strconv.ParseInt(strings.TrimPrefix(id, "new-"), 10, 64)
		if ids, err := client.FetchThreadID(r.Context(), userID); err == nil && ids != nil && ids.ShortID != "" {
			result["threadID"] = ids.ShortID
		}
	}
	httpapi.WriteJSON(w, result)
}

func prepareInstagramMentions(body, threadID string, mentions []textMention) (string, socket.Mentions) {
	if len(mentions) == 0 {
		return body, nil
	}
	ordered := slices.Clone(mentions)
	slices.SortStableFunc(ordered, func(a, b textMention) int {
		return a.Offset - b.Offset
	})
	u16 := utf16.Encode([]rune(body))
	parsedThreadID, _ := strconv.ParseInt(threadID, 10, 64)
	shift := 0
	var out socket.Mentions
	for _, m := range ordered {
		if m.Length <= 0 || m.Offset < 0 {
			continue
		}
		off := m.Offset + shift
		if off >= len(u16) {
			continue
		}
		length := m.Length
		if off+length > len(u16) {
			length = len(u16) - off
		}
		if length <= 0 {
			continue
		}
		if m.Type == "everyone" {
			if parsedThreadID <= 0 {
				continue
			}
			if u16[off] == '@' {
				u16 = slices.Concat(u16[:off+1], []uint16{0x200d}, u16[off+1:])
				shift++
				out = append(out, socket.Mention{
					ID:     parsedThreadID,
					Offset: off,
					Length: length + 1,
					Type:   socket.MentionTypeThread,
				})
			} else {
				out = append(out, socket.Mention{
					ID:     parsedThreadID,
					Offset: off,
					Length: length,
					Type:   socket.MentionTypeThread,
				})
			}
			continue
		}
		uid, err := strconv.ParseInt(m.UserID, 10, 64)
		if err != nil || uid <= 0 {
			continue
		}
		out = append(out, socket.Mention{
			ID:     uid,
			Offset: off,
			Length: length,
			Type:   socket.MentionTypePerson,
		})
	}
	if shift > 0 {
		body = string(utf16.Decode(u16))
	}
	return body, out
}
