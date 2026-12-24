package zalo

import (
	"context"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/amrakk/zcago"
	"github.com/amrakk/zcago/api"
	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

type moderationClient struct {
	zcago.API
	admin   bool
	deleted bool
}

func (*moderationClient) GetOwnID() string { return "1" }
func (c *moderationClient) GetGroupInfo(context.Context, ...string) (*api.GetGroupInfoResponse, error) {
	admin := "2"
	if c.admin {
		admin = "1_device"
	}
	return &api.GetGroupInfoResponse{GridInfoMap: map[string]api.GroupInfo{
		"9": {GroupInfo: model.GroupInfo{AdminIDs: []string{admin}}},
	}}, nil
}
func (c *moderationClient) DeleteMessage(_ context.Context, dest api.DeleteMessageDestination, onlyMe bool) (*api.DeleteMessageResponse, error) {
	c.deleted = !onlyMe && dest.Type == model.ThreadTypeGroup && dest.Data.UIDFrom == "2"
	return &api.DeleteMessageResponse{}, nil
}

func TestGroupModerationRequiresCurrentAdmin(t *testing.T) {
	s := testState(t)
	client := &moderationClient{}
	s.client = client
	body := "hello"
	msg := model.TMessage{MsgID: "7", CliMsgID: "8", UIDFrom: "2", IDTo: "9", TS: "1700000000000", Content: model.Content{String: &body}}
	if _, err := s.saveMessage("1", model.NewGroupMessage("1", model.TGroupMessage{TMessage: msg}), true, true); err != nil {
		t.Fatal(err)
	}
	request := func() *httptest.ResponseRecorder {
		r := httptest.NewRequest("POST", "/", strings.NewReader(`{"messageID":"7"}`))
		r.SetPathValue("id", "g-9")
		w := httptest.NewRecorder()
		s.moderation(w, r.WithContext(context.WithValue(r.Context(), httpapi.AccountIDKey{}, "1")))
		return w
	}
	if w := request(); w.Code != 403 || client.deleted {
		t.Fatalf("unauthorized: %d", w.Code)
	}
	client.admin = true
	if w := request(); w.Code != 200 || !client.deleted {
		t.Fatalf("admin: %d %s", w.Code, w.Body.String())
	}
}
