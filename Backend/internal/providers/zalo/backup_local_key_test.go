package zalo

import (
	"bytes"
	"testing"
)

func TestExtractBackupCredentialMatchesAccountOnly(t *testing.T) {
	val := append([]byte{1}, []byte(`{"value":{"userId":"user-1","uin":"fake-key-000000000000000000000000"}}`)...)
	key, ok := extractBackupCredential([]byte("_file://0_sync_cross_state_backup"), val, "user-1")
	if !ok || key != "fake-key-000000000000000000000000" {
		t.Fatalf("expected key match, got %q ok=%v", key, ok)
	}
	if _, ok := extractBackupCredential([]byte("_file://0_sync_cross_state_backup"), val, "user-2"); ok {
		t.Fatal("must reject mismatched account")
	}
	if _, ok := extractBackupCredential([]byte("other-private-state"), val, "user-1"); ok {
		t.Fatal("must reject unrelated key")
	}
}

func TestDecodeSnappyRaw(t *testing.T) {
	got, ok := decodeSnappyRaw([]byte{3, 8, 'a', 'b', 'c'})
	if !ok || !bytes.Equal(got, []byte("abc")) {
		t.Fatalf("expected abc, got %q ok=%v", got, ok)
	}
	got, ok = decodeSnappyRaw([]byte{6, 8, 'a', 'b', 'c', 10, 3, 0})
	if !ok || !bytes.Equal(got, []byte("abcabc")) {
		t.Fatalf("expected abcabc, got %q ok=%v", got, ok)
	}
	if _, ok := decodeSnappyRaw([]byte{100, 1, 0}); ok {
		t.Fatal("expected malformed snappy rejected")
	}
}
