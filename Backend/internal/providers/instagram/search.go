package instagram

import (
	"errors"
	"go.mau.fi/mautrix-meta/pkg/instameow"
	"go.mau.fi/mautrix-meta/pkg/instameow/slidetypes"
	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"messenger-native/backend/internal/infrastructure/httpapi"
	"net/http"
	"strconv"
	"strings"
)

func (s *runtimeState) search(w http.ResponseWriter, r *http.Request) {
	query := strings.TrimSpace(r.URL.Query().Get("q"))
	if len(query) < 2 || len(query) > 200 {
		httpapi.WriteJSON(w, []any{})
		return
	}
	client, _, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	response, err := client.SearchUsers(r.Context(), query)
	if err != nil || response == nil {
		fail(w)
		return
	}
	result := []map[string]string{}
	for _, user := range response.Data.Results {
		if user == nil || user.InteropMessagingUserFBID <= 0 {
			continue
		}
		name := user.FullName
		if name == "" {
			name = user.Username
		}
		result = append(result, map[string]string{"userID": strconv.FormatInt(user.InteropMessagingUserFBID, 10), "title": name, "avatarURL": user.ProfilePicURL})
	}
	httpapi.WriteJSON(w, result)
}
func (s *runtimeState) resolve(w http.ResponseWriter, r *http.Request) {
	userID, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || userID <= 0 {
		http.Error(w, "Invalid user", 400)
		return
	}
	client, _, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	ids, err := client.FetchThreadID(r.Context(), userID)
	if errors.Is(err, instameow.ErrThreadNotFound) {
		user, err := client.GetUserForNewDM(r.Context(), userID)
		if err != nil || user == nil || user.Data == nil || user.Data.ID == "" {
			fail(w)
			return
		}
		httpapi.WriteJSON(w, map[string]string{"threadID": "new-" + strconv.FormatInt(userID, 10)})
		return
	}
	if err != nil || ids == nil || ids.ShortID == "" {
		fail(w)
		return
	}
	s.mu.Lock()
	if s.threadIDs == nil {
		s.threadIDs = make(map[string]string)
	}
	s.threadIDs[ids.ShortID] = ids.LongID
	s.mu.Unlock()
	httpapi.WriteJSON(w, map[string]string{"threadID": ids.ShortID})
}

func (s *runtimeState) createGroup(w http.ResponseWriter, r *http.Request) {
	var input struct {
		UserIDs []string `json:"userIDs"`
	}
	if !decode(w, r, &input) {
		return
	}
	if len(input.UserIDs) < 2 || len(input.UserIDs) > 50 {
		http.Error(w, "Select at least two people", 400)
		return
	}
	seen := map[string]bool{}
	for _, id := range input.UserIDs {
		n, err := strconv.ParseInt(id, 10, 64)
		if err != nil || n <= 0 || seen[id] {
			http.Error(w, "Invalid participant", 400)
			return
		}
		seen[id] = true
	}
	client, _, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	resp, err := client.CreateGroup(r.Context(), &slidetypes.CreateGroupRequest{RecipientFBIDs: input.UserIDs, OfflineThreadingID: strconv.FormatInt(methods.GenerateEpochID(), 10)})
	if err != nil || resp == nil || resp.Data.ID == "" {
		fail(w)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"threadID": resp.Data.ID})
}
