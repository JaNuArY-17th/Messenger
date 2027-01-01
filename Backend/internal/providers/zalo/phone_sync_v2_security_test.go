package zalo

import (
	"context"
	"encoding/binary"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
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

func TestSyncV2RegistryAccountIsolationAndCleanup(t *testing.T) {
	reg := newSyncV2Registry()
	dir1 := filepath.Join(t.TempDir(), "s1")
	dir2 := filepath.Join(t.TempDir(), "s2")
	_ = os.MkdirAll(dir1, 0700)
	_ = os.MkdirAll(dir2, 0700)

	reg.register("acc-1", "sync-1", dir1, 0, nil, nil)
	reg.register("acc-2", "sync-2", dir2, 0, nil, nil)

	if _, _, ok := reg.resolveSyncID("acc-2", "sync-1"); ok {
		t.Fatal("expected cross-account syncID resolution to fail")
	}
	if _, _, ok := reg.resolveSyncID("acc-1", "missing"); ok {
		t.Fatal("expected unknown explicit syncID not to fall back")
	}
	if id, _, ok := reg.resolveSyncID("acc-1", ""); !ok || id != "sync-1" {
		t.Fatalf("expected same-account fallback to sync-1, got ok=%v id=%q", ok, id)
	}
	if st1 := reg.states("acc-1"); len(st1) != 1 || st1[0].SyncID != "sync-1" {
		t.Fatalf("unexpected states for acc-1: %+v", st1)
	}

	// Per-account ownGlobalID isolation
	reg.toStoredRows("111", false, "g-p1", []syncV2ProtoMsg{{SenderID: "g-me-1", GlobalID: "1", Timestamp: 10, Content: "hi", MsgType: 1}}, nil, "acc-1", "Me1")
	gRows := reg.toStoredRows("222", true, "g-grp", []syncV2ProtoMsg{{SenderID: "g-me-1", GlobalID: "2", Timestamp: 11, Content: "x", MsgType: 1}}, nil, "acc-2", "Me2")
	if gRows[0].Outgoing {
		t.Fatal("expected acc-2 not to inherit acc-1 ownGlobalID")
	}

	reg.finishAccount("acc-1")
	if _, err := os.Stat(dir1); !os.IsNotExist(err) {
		t.Fatalf("expected dir1 removed on finishAccount, err=%v", err)
	}
	if _, err := os.Stat(dir2); err != nil {
		t.Fatalf("expected dir2 preserved, err=%v", err)
	}
}

func TestSyncV2ProtoSkipsFixedWireTypesAndIndexesFTSAndThreads(t *testing.T) {
	var msg []byte
	msg = binary.AppendUvarint(msg, (1<<3)|2)
	msg = binary.AppendUvarint(msg, 4)
	msg = append(msg, []byte("g-p1")...)
	msg = binary.AppendUvarint(msg, (5<<3)|0)
	msg = binary.AppendUvarint(msg, 1700000000000)
	msg = binary.AppendUvarint(msg, (6<<3)|2)
	msg = binary.AppendUvarint(msg, 4)
	msg = append(msg, []byte("m-f1")...)
	msg = binary.AppendUvarint(msg, (7<<3)|2)
	msg = binary.AppendUvarint(msg, 11)
	msg = append(msg, []byte("hello world")...)

	var part []byte
	part = binary.AppendUvarint(part, (1<<3)|2)
	part = binary.AppendUvarint(part, 11)
	part = append(part, []byte("oneone/g-p1")...)
	part = binary.AppendUvarint(part, (9<<3)|1) // fixed64
	part = append(part, make([]byte, 8)...)
	part = binary.AppendUvarint(part, (10<<3)|5) // fixed32
	part = append(part, make([]byte, 4)...)
	part = binary.AppendUvarint(part, (2<<3)|2)
	part = binary.AppendUvarint(part, uint64(len(msg)))
	part = append(part, msg...)

	var chunk []byte
	chunk = binary.AppendUvarint(chunk, (8<<3)|1) // fixed64
	chunk = append(chunk, make([]byte, 8)...)
	chunk = binary.AppendUvarint(chunk, (9<<3)|5) // fixed32
	chunk = append(chunk, make([]byte, 4)...)
	chunk = binary.AppendUvarint(chunk, (2<<3)|2)
	chunk = binary.AppendUvarint(chunk, uint64(len(part)))
	chunk = append(chunk, part...)

	parts, ok := parseSyncV2Chunk(chunk)
	if !ok || len(parts) != 1 || len(parts[0].Messages) != 1 {
		t.Fatalf("expected fixed32/fixed64 fields skipped, got ok=%v parts=%+v", ok, parts)
	}

	s := openTestZaloState(t)
	reg := newSyncV2Registry()
	rows := reg.toStoredRows("111", false, "g-p1", parts[0].Messages, nil, "999", "Me")
	n, err := s.storeSyncV2Rows(context.Background(), "999", rows)
	if err != nil || n != 1 {
		t.Fatalf("expected 1 imported row, got n=%d err=%v", n, err)
	}
	var ftsCount, threadCount int
	if err := s.db.QueryRow("SELECT count(*) FROM zalo_messages_fts WHERE account='999' AND zalo_messages_fts MATCH 'hello'").Scan(&ftsCount); err != nil || ftsCount != 1 {
		t.Fatalf("expected FTS match for plain-text sync v2 message, count=%d err=%v", ftsCount, err)
	}
	if err := s.db.QueryRow("SELECT count(*) FROM zalo_threads WHERE account='999' AND id='u-111' AND snippet='hello world'").Scan(&threadCount); err != nil || threadCount != 1 {
		t.Fatalf("expected zalo_threads upserted, count=%d err=%v", threadCount, err)
	}
}
