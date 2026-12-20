package instagram

import (
	"net/http"
	"regexp"
	"slices"
	"strconv"
	"strings"

	"messenger-native/backend/internal/infrastructure/httpapi"

	"go.mau.fi/mautrix-meta/pkg/instameow/slidetypes"
)

var instagramUsername = regexp.MustCompile(`^[A-Za-z0-9._]{1,30}$`)

func (s *runtimeState) directUser(w http.ResponseWriter, r *http.Request) (*slidetypes.User, bool) {
	id := r.PathValue("id")
	if !validID(id) {
		http.Error(w, "Invalid thread", 400)
		return nil, false
	}
	client, account, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return nil, false
	}
	info, err := client.GetThread(r.Context(), slidetypes.MakeGetThreadInfoRequest(id))
	if err != nil || info == nil || info.ThreadInfo.AsIGDirectThread == nil || info.ThreadInfo.AsIGDirectThread.IsGroup {
		http.Error(w, "Direct conversation required", 400)
		return nil, false
	}
	var peer *slidetypes.User
	for _, user := range info.ThreadInfo.AsIGDirectThread.Users {
		if user == nil || strconv.FormatInt(user.InteropMessagingUserFBID, 10) == account {
			continue
		}
		if peer != nil {
			http.Error(w, "Ambiguous recipient", 400)
			return nil, false
		}
		peer = user
	}
	if peer == nil || peer.ID == "" {
		http.Error(w, "Recipient unavailable", 404)
		return nil, false
	}
	return peer, true
}

func (s *runtimeState) block(w http.ResponseWriter, r *http.Request) {
	var input struct {
		Blocked bool `json:"blocked"`
	}
	if !decode(w, r, &input) {
		return
	}
	peer, ok := s.directUser(w, r)
	if !ok {
		return
	}
	client, _, _, _, _ := s.snapshot()
	if err := client.SetUserBlocked(r.Context(), peer.ID, input.Blocked); err != nil {
		fail(w)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]bool{"blocked": input.Blocked})
}

func (s *runtimeState) profile(w http.ResponseWriter, r *http.Request) {
	peer, ok := s.directUser(w, r)
	if !ok {
		return
	}
	if !instagramUsername.MatchString(peer.Username) {
		http.Error(w, "Profile unavailable", 404)
		return
	}
	httpapi.WriteJSON(w, map[string]string{"url": "https://www.instagram.com/" + peer.Username + "/"})
}

type participant struct {
	ContactID string `json:"contactID"`
	Name      string `json:"name"`
	Nickname  string `json:"nickname"`
	AvatarURL string `json:"avatarURL"`
	IsAdmin   *bool  `json:"isAdmin"`
	IsSelf    bool   `json:"isSelf"`
}

func mapParticipants(t *slidetypes.ThreadInfo, account string) []participant {
	result := []participant{}
	seen := map[string]bool{}
	nicknames := map[int64]string{}
	for _, n := range t.Nicknames {
		if n.EIMUID > 0 {
			nicknames[n.EIMUID] = n.Nickname
		}
	}
	users := append(append([]*slidetypes.User{}, t.Users...), t.Viewer)
	for _, u := range users {
		if u == nil || u.ID == "" || seen[u.ID] {
			continue
		}
		seen[u.ID] = true
		name := u.FullName
		if name == "" {
			name = u.Username
		}
		var admin *bool
		if t.AdminUserIDs != nil {
			value := slices.Contains(t.AdminUserIDs, u.ID)
			admin = &value
		}
		result = append(result, participant{ContactID: u.ID, Nickname: nicknames[u.InteropMessagingUserFBID], Name: name, AvatarURL: u.ProfilePicURL,
			IsAdmin: admin, IsSelf: strconv.FormatInt(u.InteropMessagingUserFBID, 10) == account})
	}
	return result
}

func (s *runtimeState) members(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !validID(id) {
		http.Error(w, "Invalid thread", 400)
		return
	}
	client, account, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	resp, err := client.GetThread(r.Context(), slidetypes.MakeGetThreadInfoRequest(id))
	if err != nil || resp == nil || resp.ThreadInfo.AsIGDirectThread == nil {
		fail(w)
		return
	}
	httpapi.WriteJSON(w, mapParticipants(resp.ThreadInfo.AsIGDirectThread, account))
}

func (s *runtimeState) manageGroup(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var input struct {
		Action string `json:"action"`
		Target string `json:"target"`
	}
	if !decode(w, r, &input) {
		return
	}
	if !validID(id) {
		http.Error(w, "Invalid thread", 400)
		return
	}
	client, _, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	var err error
	switch input.Action {
	case "rename":
		name := strings.TrimSpace(input.Target)
		if name == "" || len(name) > 255 {
			http.Error(w, "Invalid name", 400)
			return
		}
		err = client.EditGroupTitle(r.Context(), id, name)
	case "add":
		fbid, parseErr := strconv.ParseInt(input.Target, 10, 64)
		if parseErr != nil || fbid <= 0 {
			http.Error(w, "Invalid user", 400)
			return
		}
		user, lookupErr := client.GetUserForNewDM(r.Context(), fbid)
		if lookupErr != nil || user == nil || user.Data == nil || user.Data.ID == "" {
			fail(w)
			return
		}
		_, err = client.AddMembers(r.Context(), slidetypes.MakeAddMembersRequest(id, user.Data.ID))
	case "remove", "promote", "demote":
		if !validID(input.Target) {
			http.Error(w, "Invalid user", 400)
			return
		}
		switch input.Action {
		case "remove":
			_, err = client.RemoveMember(r.Context(), &slidetypes.RemoveMemberRequest{ThreadID: id, UserIGID: input.Target})
		case "promote":
			_, err = client.AddAdmins(r.Context(), &slidetypes.ModifyAdminsRequest{ThreadID: id, UserIGIDs: []string{input.Target}})
		case "demote":
			_, err = client.RemoveAdmins(r.Context(), &slidetypes.ModifyAdminsRequest{ThreadID: id, UserIGIDs: []string{input.Target}})
		}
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

func (s *runtimeState) deleteThread(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !validID(id) {
		http.Error(w, "Invalid thread", 400)
		return
	}
	client, _, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	info, err := client.GetThread(r.Context(), slidetypes.MakeGetThreadInfoRequest(id))
	if err != nil || info == nil || info.ThreadInfo.AsIGDirectThread == nil {
		fail(w)
		return
	}
	group := info.ThreadInfo.AsIGDirectThread.IsGroup
	if group {
		if _, err = client.LeaveGroup(r.Context(), &slidetypes.LeaveThreadRequest{ThreadID: id}); err != nil {
			fail(w)
			return
		}
	}
	if _, err = client.DeleteThread(r.Context(), &slidetypes.DeleteThreadRequest{ThreadID: id}); err != nil {
		if group {
			http.Error(w, "You left the group, but chat deletion could not be confirmed.", 409)
		} else {
			fail(w)
		}
		s.revision.Add(1)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "deleted"})
}
