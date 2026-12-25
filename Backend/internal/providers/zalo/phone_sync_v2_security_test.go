package zalo

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func TestParseSyncV2RejectsNegativeSignedVarintLength(t *testing.T) {
	// Field 1, wire type 2 (tag=0x0a), length varint = 0x8000000000000000 (bit 63 set).
	malformed := []byte{0x0a, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x01}
	if _, ok := parseSyncV2Message(malformed); ok {
		t.Fatal("expected parseSyncV2Message to reject overflowing length")
	}
	if _, ok := parseSyncV2Partition(malformed); ok {
		t.Fatal("expected parseSyncV2Partition to reject overflowing length")
	}
	chunkMalformed := append([]byte{0x12}, malformed[1:]...)
	if _, ok := parseSyncV2Chunk(chunkMalformed); ok {
		t.Fatal("expected parseSyncV2Chunk to reject overflowing length")
	}
}

func TestSyncV2StartRejectsPathTraversalAccount(t *testing.T) {
	db := openZaloTestDB(t)
	s := &state{db: db, ctx: context.Background()}
	req := httptest.NewRequest(http.MethodPost, "/v1/zalo/phone-sync/v2/start", nil)
	req = req.WithContext(context.WithValue(req.Context(), httpapi.AccountIDKey{}, "../../etc"))
	rec := httptest.NewRecorder()
	s.syncV2StartHandler(rec, req)
	if rec.Code == http.StatusOK {
		t.Fatalf("expected non-200 for traversal account ID, got %d", rec.Code)
	}
}
