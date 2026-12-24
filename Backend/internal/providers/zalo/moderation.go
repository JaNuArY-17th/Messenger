package zalo

import (
	"net/http"
	"strings"

	"github.com/amrakk/zcago"
	"github.com/amrakk/zcago/api"
	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

func groupModerator(ctx *http.Request, client zcago.API, group, account string) bool {
	info, err := client.GetGroupInfo(ctx.Context(), group)
	if err != nil || info == nil {
		return false
	}
	g, ok := info.GridInfoMap[group]
	if !ok {
		return false
	}
	normalize := func(id string) string { return strings.SplitN(strings.TrimSpace(id), "_", 2)[0] }
	if account == "" {
		return false
	}
	if normalize(g.CreatorID) == account {
		return true
	}
	for _, id := range g.AdminIDs {
		if normalize(id) == account {
			return true
		}
	}
	return false
}

func (s *state) moderation(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	group, kind, ok := parseThread(key)
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	client := s.client
	s.mu.RUnlock()
	if !ok || kind != model.ThreadTypeGroup || client == nil || client.GetOwnID() != account {
		http.Error(w, "Invalid group session", 403)
		return
	}
	if r.Method == http.MethodGet {
		httpapi.WriteJSON(w, map[string]bool{"allowed": groupModerator(r, client, group, account)})
		return
	}
	var in struct {
		MessageID string `json:"messageID"`
	}
	if !decode(w, r, &in) {
		return
	}
	if in.MessageID == "" || len(in.MessageID) > 128 {
		http.Error(w, "Invalid message", 400)
		return
	}
	if !groupModerator(r, client, group, account) {
		http.Error(w, "Moderator permission required", 403)
		return
	}
	ref, err := s.messageWireRef(r.Context(), account, key, in.MessageID)
	if err != nil || ref.UIDFrom == "" || ref.UIDFrom == account || ref.UIDFrom == "0" {
		http.Error(w, "Message metadata unavailable", 409)
		return
	}
	cli := ref.CliMsgID
	if cli == "" {
		cli = ref.MsgID
	}
	dest := api.DeleteMessageDestination{ThreadID: group, Type: model.ThreadTypeGroup,
		Data: api.DeleteMessageData{MsgID: ref.MsgID, CliMsgID: cli, UIDFrom: ref.UIDFrom}}
	if _, err = client.DeleteMessage(r.Context(), dest, false); err != nil {
		http.Error(w, "Group deletion failed", 502)
		return
	}
	if err = s.markMessageRecalled(r.Context(), account, key, in.MessageID); err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	httpapi.WriteJSON(w, map[string]string{"state": "deleted"})
}
