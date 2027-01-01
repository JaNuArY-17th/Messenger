package zalo

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func TestRecallTargetsPreserves64BitPrecision(t *testing.T) {
	raw := `{"globalMsgId":9007199254740993,"cliMsgId":9007199254740995}`
	got := recallTargets(raw, nil)
	if len(got) != 2 || got[0] != "9007199254740993" || got[1] != "9007199254740995" {
		t.Fatalf("lost 64-bit precision: %v", got)
	}
}

func TestQuickMediaStagingInsideDataDirPassesSafeUpload(t *testing.T) {
	dir := t.TempDir()
	s := &state{dataDir: dir}
	// Minimal valid PNG header + IHDR
	png := append([]byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}, make([]byte, 32)...)
	path, err := stageQuickImageInDir(s.stagingDir(), bytes.NewReader(png), maxZaloPhotoBytes)
	if err != nil {
		t.Fatalf("stageQuickImageInDir: %v", err)
	}
	defer os.Remove(path)
	if _, _, err := s.resolveSafeUploadFile(path, maxZaloPhotoBytes); err != nil {
		t.Fatalf("resolveSafeUploadFile rejected staged quick image %s: %v", path, err)
	}
}

func TestHydrateStrangerFlagsBatch(t *testing.T) {
	s := openTestZaloState(t)
	db := s.db
	if _, err := db.Exec(`INSERT INTO zalo_friend_sync(account, completed) VALUES('acc1', 1)`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO zalo_friend_ids(account, user_id) VALUES('acc1', '100')`); err != nil {
		t.Fatal(err)
	}
	threads := []thread{
		{ID: "u-100", IsGroup: false},
		{ID: "u-200", IsGroup: false},
		{ID: "g-300", IsGroup: true},
	}
	if err := hydrateStrangerFlags(db, "acc1", threads); err != nil {
		t.Fatal(err)
	}
	if threads[0].IsStranger == nil || *threads[0].IsStranger {
		t.Fatalf("expected u-100 not stranger, got %v", threads[0].IsStranger)
	}
	if threads[1].IsStranger == nil || !*threads[1].IsStranger {
		t.Fatalf("expected u-200 stranger, got %v", threads[1].IsStranger)
	}
	if threads[2].IsStranger != nil {
		t.Fatalf("expected group thread IsStranger nil, got %v", threads[2].IsStranger)
	}
}

func TestPutCategoryUsesPathIDAndRejectsMismatch(t *testing.T) {
	s := openTestZaloState(t)
	db := s.db
	if err := s.bootstrapCategories("acc1"); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO zalo_categories(account,id,name,color,position) VALUES('acc1','cat-1','Old','#FF0000',1)`); err != nil {
		t.Fatal(err)
	}

	req := httptest.NewRequest(http.MethodPut, "/v1/zalo/categories/cat-1", strings.NewReader(`{"name":"Updated","color":"#00FF00","position":2}`))
	req.SetPathValue("id", "cat-1")
	req = req.WithContext(context.WithValue(req.Context(), httpapi.AccountIDKey{}, "acc1"))
	rec := httptest.NewRecorder()
	s.saveCategory(rec, req)
	if rec.Code != 200 {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	var out zaloCategory
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil || out.ID != "cat-1" || out.Name != "Updated" {
		t.Fatalf("unexpected category response: %+v err=%v", out, err)
	}

	// Mismatched body ID must be rejected
	reqBad := httptest.NewRequest(http.MethodPut, "/v1/zalo/categories/cat-1", strings.NewReader(`{"id":"cat-2","name":"X","color":"#00FF00","position":2}`))
	reqBad.SetPathValue("id", "cat-1")
	reqBad = reqBad.WithContext(context.WithValue(reqBad.Context(), httpapi.AccountIDKey{}, "acc1"))
	recBad := httptest.NewRecorder()
	s.saveCategory(recBad, reqBad)
	if recBad.Code != 400 {
		t.Fatalf("expected 400 on ID mismatch, got %d", recBad.Code)
	}
}

func TestKeywordRuleValidationAndLegacyFilter(t *testing.T) {
	s := openTestZaloState(t)
	db := s.db

	// Invalid ID rejected by saveKeywordRule
	req := httptest.NewRequest(http.MethodPost, "/v1/zalo/keyword-rules", strings.NewReader(`{"id":"bad id!","pattern":"hi","replyText":"hello"}`))
	req = req.WithContext(context.WithValue(req.Context(), httpapi.AccountIDKey{}, "acc1"))
	rec := httptest.NewRecorder()
	s.saveKeywordRule(rec, req)
	if rec.Code != 400 {
		t.Fatalf("expected 400 for invalid rule ID, got %d", rec.Code)
	}

	// Legacy invalid row in DB must not disable valid rules in reserveKeywordReply
	settingsRaw, _ := json.Marshal(keywordSettings{Enabled: true, IncludeGroups: true, CooldownMinutes: 5})
	if _, err := db.Exec(`INSERT INTO zalo_keyword_settings(account, settings) VALUES('acc1', ?)`, string(settingsRaw)); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO zalo_keyword_rules(account,id,pattern,match_mode,reply_text,scope,enabled) VALUES('acc1','bad id!','x','contains','y','all',1)`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO zalo_keyword_rules(account,id,pattern,match_mode,reply_text,scope,enabled) VALUES('acc1','good-1','hello','contains','world','all',1)`); err != nil {
		t.Fatal(err)
	}
	reply := s.reserveKeywordReply(context.Background(), "acc1", "u-1", false, "hello there", 1000000)
	if reply != "world" {
		t.Fatalf("expected valid rule to fire despite legacy invalid row, got %q", reply)
	}
}
