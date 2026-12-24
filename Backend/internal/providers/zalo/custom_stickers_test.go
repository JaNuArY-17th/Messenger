package zalo

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http/httptest"
	"testing"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func TestCustomStickerPacksValidationAndIsolation(t *testing.T) {
	s := openTestZaloState(t)
	call := func(account string, packs []customStickerPack) int {
		raw, _ := json.Marshal(packs)
		r := httptest.NewRequest("PUT", "/", bytes.NewReader(raw))
		r = r.WithContext(context.WithValue(r.Context(), httpapi.AccountIDKey{}, account))
		w := httptest.NewRecorder()
		s.saveCustomPacks(w, r)
		return w.Code
	}
	valid := []customStickerPack{{CategoryID: 123, Name: " Pack ", StickerIDs: []int{10, 20}}}
	if code := call("a", valid); code != 200 {
		t.Fatal(code)
	}
	a, err := s.customPacks("a")
	if err != nil || len(a) != 1 || a[0].Name != "Pack" || a[0].StickerType != 7 {
		t.Fatalf("%v %v", a, err)
	}
	b, err := s.customPacks("b")
	if err != nil || len(b) != 0 {
		t.Fatalf("%v %v", b, err)
	}
	bad := []customStickerPack{{CategoryID: 123, Name: "Pack", StickerIDs: []int{10, 10}}}
	if code := call("a", bad); code != 400 {
		t.Fatalf("duplicate %d", code)
	}
	bad[0].StickerIDs = []int{0}
	if code := call("a", bad); code != 400 {
		t.Fatalf("invalid %d", code)
	}
	a, _ = s.customPacks("a")
	if len(a) != 1 || len(a[0].StickerIDs) != 2 {
		t.Fatal("invalid save changed data")
	}
}
