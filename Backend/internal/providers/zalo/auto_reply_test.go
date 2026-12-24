package zalo

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http/httptest"
	"testing"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func TestKeywordReplyGuardsAndAccountCooldown(t *testing.T) {
	s := openTestZaloState(t)
	settings := keywordSettings{Enabled: true, CooldownMinutes: 5, Rules: []autoReplyKeywordRule{
		{ID: "one", Keyword: " Báo giá ", MatchMode: "contains", ReplyText: "Xin chào", Enabled: true, Scope: "direct"},
		{ID: "two", Keyword: "hello", MatchMode: "exact", ReplyText: "Hi", Enabled: true, Scope: "all"},
	}}
	save := func(account string, v keywordSettings) int {
		raw, _ := json.Marshal(v)
		r := httptest.NewRequest("PUT", "/", bytes.NewReader(raw))
		r = r.WithContext(context.WithValue(r.Context(), httpapi.AccountIDKey{}, account))
		w := httptest.NewRecorder()
		s.saveKeywordReplies(w, r)
		return w.Code
	}
	if code := save("a", settings); code != 200 {
		t.Fatalf("save %d", code)
	}
	ctx := context.Background()
	now := time.Now().UnixMilli()
	if got := s.reserveKeywordReply(ctx, "a", "u-1", false, "Cho BÁO GIÁ nhé", now); got != "Xin chào" {
		t.Fatalf("match %q", got)
	}
	if got := s.reserveKeywordReply(ctx, "a", "u-1", false, "báo giá", now+299999); got != "" {
		t.Fatal("cooldown bypass")
	}
	if got := s.reserveKeywordReply(ctx, "a", "u-1", false, "báo giá", now+300000); got == "" {
		t.Fatal("cooldown expired")
	}
	if got := s.reserveKeywordReply(ctx, "a", "g-1", true, "hello", now); got != "" {
		t.Fatal("groups disabled")
	}
	if got := s.reserveKeywordReply(ctx, "b", "u-1", false, "hello", now); got != "" {
		t.Fatal("account leak")
	}
	settings.IncludeGroups = true
	if code := save("b", settings); code != 200 {
		t.Fatal(code)
	}
	if got := s.reserveKeywordReply(ctx, "b", "u-1", false, "hello", now); got != "Hi" {
		t.Fatal("independent cooldown")
	}
	if got := s.reserveKeywordReply(ctx, "b", "g-1", true, "hello", now); got != "Hi" {
		t.Fatal("group enabled")
	}
	if got := s.reserveKeywordReply(ctx, "b", "g-2", true, "hello again", now); got != "" {
		t.Fatal("exact match")
	}
	settings.Enabled = false
	if code := save("a", settings); code != 200 {
		t.Fatal(code)
	}
	if got := s.reserveKeywordReply(ctx, "a", "u-2", false, "hello", now); got != "" {
		t.Fatal("disabled")
	}
	settings.Rules[1].ID = "one"
	if code := save("a", settings); code != 400 {
		t.Fatalf("duplicate %d", code)
	}
}

func TestBusinessReplyValidation(t *testing.T) {
	v := businessReply{Content: "Hello", StartTime: 1, EndTime: 2, Scope: 2, UIDs: []string{"123"}}
	if !validBusinessReply(v) {
		t.Fatal("valid")
	}
	v.UIDs = nil
	if validBusinessReply(v) {
		t.Fatal("missing recipients")
	}
	v.Scope = 0
	v.EndTime = 1
	if validBusinessReply(v) {
		t.Fatal("invalid interval")
	}
	for _, id := range []string{"null", "\"\"", "../x", "-1"} {
		if validBusinessID(json.RawMessage(id)) {
			t.Fatalf("invalid id %q", id)
		}
	}
}
