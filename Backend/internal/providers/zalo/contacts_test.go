package zalo

import "testing"

func TestReceivedFriendRequestsExcludeSuggestions(t *testing.T) {
	raw := []byte(`{"recommItems":[{"dataInfo":{"userId":"1","recommType":1}},{"dataInfo":{"userId":123456789012345678,"recommType":2,"displayName":"A","recommTime":10}},{"dataInfo":{"uid":"3","recommType":2,"recommTime":20}},{"dataInfo":{"recommType":2}}]}`)
	rows, ok := receivedFriendRequests(raw)
	if !ok || len(rows) != 2 || rows[0]["userId"] != "3" || rows[1]["userId"] != "123456789012345678" {
		t.Fatalf("unexpected rows: %#v, %v", rows, ok)
	}
	if rows, ok := receivedFriendRequests([]byte(`{"recommItems":[]}`)); !ok || len(rows) != 0 {
		t.Fatalf("empty list: %#v, %v", rows, ok)
	}
	if _, ok := receivedFriendRequests([]byte(`{"other":[]}`)); ok {
		t.Fatal("unknown response must be reported as partial")
	}
}
