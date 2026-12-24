package zalo

import "testing"

func TestDirectoryLists(t *testing.T) {
	blocked, ok := parseDirectoryItems([]byte(`{"blockedUids":{"123":1},"profiles":[{"userId":"123","displayName":"An"},{"uid":456,"zaloName":"B"}],"ids":["789"]}`), false)
	if !ok || len(blocked) != 3 || blocked[0].Name != "An" || blocked[1].ID != "456" {
		t.Fatalf("blocked: %#v, %v", blocked, ok)
	}
	groups, ok := parseDirectoryItems([]byte(`{"invitations":[{"groupId":123456789012345678,"groupName":"Nhóm","groupAvatar":"https://example.com/a"}],"hasMore":true}`), true)
	if !ok || len(groups) != 1 || groups[0].ID != "123456789012345678" || groups[0].Name != "Nhóm" {
		t.Fatalf("groups: %#v, %v", groups, ok)
	}
	if items, ok := parseDirectoryItems([]byte(`{"invitations":[],"total":0}`), true); !ok || len(items) != 0 {
		t.Fatalf("empty: %#v, %v", items, ok)
	}
	if _, ok := parseDirectoryItems([]byte(`{"unknown":[{"other":"value"}]}`), true); ok {
		t.Fatal("unknown response should not be treated as empty")
	}
}
