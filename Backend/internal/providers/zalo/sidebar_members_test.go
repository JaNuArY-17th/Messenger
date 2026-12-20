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

type sidebarClient struct {
	zcago.API
	writes []string
}

func (*sidebarClient) GetOwnID() string { return "1" }
func (*sidebarClient) GetGroupInfo(context.Context, ...string) (*api.GetGroupInfoResponse, error) {
	return &api.GetGroupInfoResponse{GridInfoMap: map[string]api.GroupInfo{"9": {GroupInfo: model.GroupInfo{
		CreatorID: "1", TotalMember: 3, CurrentMembers: []model.UserSummary{{ID: "1", ZaloName: "Me"}, {ID: "2", ZaloName: "An", DName: "Alias"}},
	}}}}, nil
}
func (*sidebarClient) GetAliasList(context.Context, model.OffsetPaginationOptions) (*api.GetAliasListResponse, error) {
	return &api.GetAliasListResponse{Items: []api.GetAliasListItem{{UserID: "2", Alias: "Alias"}}}, nil
}
func (c *sidebarClient) UpdateAlias(_ context.Context, id, name string) (string, error) {
	c.writes = append(c.writes, id+"="+name)
	return "", nil
}
func (c *sidebarClient) RemoveAlias(_ context.Context, id string) (string, error) {
	c.writes = append(c.writes, id+"-")
	return "", nil
}

func TestSidebarMemberAliasScope(t *testing.T) {
	c := &sidebarClient{}
	s := &state{client: c}
	run := func(account, target, body string) *httptest.ResponseRecorder {
		method := "PUT"
		if target == "" {
			method = "GET"
		}
		r := httptest.NewRequest(method, "/", strings.NewReader(body))
		r.SetPathValue("id", "g-9")
		r.SetPathValue("contact", target)
		w := httptest.NewRecorder()
		s.members(w, r.WithContext(context.WithValue(r.Context(), httpapi.AccountIDKey{}, account)))
		return w
	}
	w := run("1", "", "")
	for _, key := range []string{`"name":"An"`, `"nickname":"Alias"`, `"partial":true`, `"canEditNickname":true`} {
		if !strings.Contains(w.Body.String(), key) {
			t.Fatalf("missing %s in %s", key, w.Body.String())
		}
	}
	for _, tc := range []struct {
		account, id, body string
		status            int
	}{
		{"3", "2", `{"alias":"A"}`, 401}, {"1", "1", `{"alias":"A"}`, 400}, {"1", "8", `{"alias":"A"}`, 400},
		{"1", "2", `{}`, 400}, {"1", "2", `{"alias":" Test "}`, 200}, {"1", "2", `{"alias":""}`, 200},
	} {
		if got := run(tc.account, tc.id, tc.body).Code; got != tc.status {
			t.Fatalf("%+v status=%d", tc, got)
		}
	}
	if strings.Join(c.writes, ",") != "2=Test,2-" {
		t.Fatal(c.writes)
	}
}
