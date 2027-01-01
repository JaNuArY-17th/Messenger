package zalo

import (
	"archive/tar"
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func TestBackupJobCompletesAndPublishesThreads(t *testing.T) {
	s := openTestZaloState(t)
	const key = "12345:test-dkey-secret-value"
	var plain bytes.Buffer
	tarWriter := tar.NewWriter(&plain)
	row := []byte("{\"userId\":\"100\",\"fromUid\":\"100\",\"msgId\":\"a\",\"sendDttm\":1700000000000,\"message\":\"hello\"}\n")
	if err := tarWriter.WriteHeader(&tar.Header{Name: "200/ZaloDownloads/database/200_zmessage.zdb", Mode: 0600, Size: int64(len(row))}); err != nil {
		t.Fatal(err)
	}
	if _, err := tarWriter.Write(row); err != nil {
		t.Fatal(err)
	}
	if err := tarWriter.Close(); err != nil {
		t.Fatal(err)
	}
	digest := sha256.Sum256([]byte(key))
	block, err := aes.NewCipher(digest[:])
	if err != nil {
		t.Fatal(err)
	}
	encrypted := make([]byte, plain.Len())
	cipher.NewCBCEncrypter(block, []byte("zie"+key[:13])).CryptBlocks(encrypted, plain.Bytes())
	archive := filepath.Join(t.TempDir(), "backup.zl.zip")
	if err := os.WriteFile(archive, encrypted, 0600); err != nil {
		t.Fatal(err)
	}
	body, _ := json.Marshal(map[string]string{"path": archive, "key": key})
	request := func(handler http.HandlerFunc, data []byte, id string) *httptest.ResponseRecorder {
		r := httptest.NewRequest("POST", "/", bytes.NewReader(data))
		r = r.WithContext(context.WithValue(r.Context(), httpapi.AccountIDKey{}, "200"))
		r.SetPathValue("id", id)
		w := httptest.NewRecorder()
		handler(w, r)
		return w
	}
	start := request(s.startBackupImport, body, "")
	var job backupJobResult
	if start.Code != 200 || json.Unmarshal(start.Body.Bytes(), &job) != nil {
		t.Fatalf("start: %s", start.Body)
	}
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		result := request(s.backupImportStatus, nil, job.ID)
		if err := json.Unmarshal(result.Body.Bytes(), &job); err != nil {
			t.Fatal(err)
		}
		if job.State == "completed" {
			var count int
			if err := s.db.QueryRow("SELECT count(*) FROM zalo_threads WHERE account='200' AND id='u-100'").Scan(&count); err != nil || count != 1 || job.Imported != 1 {
				t.Fatalf("published threads=%d imported=%d err=%v", count, job.Imported, err)
			}
			return
		}
		if job.State != "running" {
			t.Fatalf("unexpected job: %+v", job)
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("job did not finish")
}

func TestBackupJobAccountScopeAndCancellation(t *testing.T) {
	s := openTestZaloState(t)
	archive := filepath.Join(t.TempDir(), "backup.zl.zip")
	if err := os.WriteFile(archive, make([]byte, 1024), 0600); err != nil {
		t.Fatal(err)
	}
	request := func(account, method, id string, handler http.HandlerFunc, body []byte) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, "/", bytes.NewReader(body))
		r = r.WithContext(context.WithValue(r.Context(), httpapi.AccountIDKey{}, account))
		r.SetPathValue("id", id)
		w := httptest.NewRecorder()
		handler(w, r)
		return w
	}
	body, _ := json.Marshal(map[string]string{"path": archive, "key": "12345:test-key-value"})
	s.importMu.Lock()
	start := request("200", "POST", "", s.startBackupImport, body)
	if start.Code != 200 {
		s.importMu.Unlock()
		t.Fatalf("start: %d %s", start.Code, start.Body)
	}
	var job backupJobResult
	if err := json.Unmarshal(start.Body.Bytes(), &job); err != nil || job.ID == "" {
		s.importMu.Unlock()
		t.Fatal("invalid job")
	}
	if got := request("other", "GET", job.ID, s.backupImportStatus, nil); got.Code != 404 {
		s.importMu.Unlock()
		t.Fatal("cross-account status exposed")
	}
	if got := request("other", "POST", job.ID, s.cancelBackupImport, nil); got.Code != 404 {
		s.importMu.Unlock()
		t.Fatal("cross-account cancel allowed")
	}
	if got := request("200", "POST", "", s.startBackupImport, body); got.Code != 409 {
		s.importMu.Unlock()
		t.Fatal("concurrent import accepted")
	}
	if got := request("200", "POST", job.ID, s.cancelBackupImport, nil); got.Code != 200 {
		s.importMu.Unlock()
		t.Fatal("cancel failed")
	}
	s.importMu.Unlock()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		result := request("200", "GET", job.ID, s.backupImportStatus, nil)
		if err := json.Unmarshal(result.Body.Bytes(), &job); err != nil {
			t.Fatal(err)
		}
		if job.State == "canceled" {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("job did not cancel: %s", job.State)
}

func TestBackupProgressReaderStopsOnCancel(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	progress := &backupImportProgress{}
	reader := &backupProgressReader{ctx: ctx, reader: bytes.NewReader([]byte("abc")), progress: progress}
	buf := make([]byte, 2)
	if n, err := reader.Read(buf); n != 2 || err != nil || progress.bytes.Load() != 2 {
		t.Fatal("progress not recorded")
	}
	cancel()
	if _, err := reader.Read(buf); err != context.Canceled {
		t.Fatalf("expected cancellation, got %v", err)
	}
}

func TestBackupJobsScopedPerAccount(t *testing.T) {
	s := openTestZaloState(t)
	archive := filepath.Join(t.TempDir(), "backup.zl.zip")
	if err := os.WriteFile(archive, make([]byte, 1024), 0600); err != nil {
		t.Fatal(err)
	}
	request := func(account, method, id string, handler http.HandlerFunc, body []byte) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, "/", bytes.NewReader(body))
		r = r.WithContext(context.WithValue(r.Context(), httpapi.AccountIDKey{}, account))
		r.SetPathValue("id", id)
		w := httptest.NewRecorder()
		handler(w, r)
		return w
	}
	body, _ := json.Marshal(map[string]string{"path": archive, "key": "12345:test-key-value"})
	w1 := request("acc-1", "POST", "", s.startBackupImport, body)
	w2 := request("acc-2", "POST", "", s.startBackupImport, body)
	if w1.Code != 200 || w2.Code != 200 {
		t.Fatalf("expected independent account jobs, got %d and %d", w1.Code, w2.Code)
	}
	var j1, j2 backupJobResult
	_ = json.Unmarshal(w1.Body.Bytes(), &j1)
	_ = json.Unmarshal(w2.Body.Bytes(), &j2)
	if s1 := request("acc-1", "GET", j1.ID, s.backupImportStatus, nil); s1.Code != 200 {
		t.Fatalf("expected acc-1 job status 200, got %d", s1.Code)
	}
	if s2 := request("acc-2", "GET", j2.ID, s.backupImportStatus, nil); s2.Code != 200 {
		t.Fatalf("expected acc-2 job status 200, got %d", s2.Code)
	}
	_ = request("acc-1", "POST", j1.ID, s.cancelBackupImport, nil)
	_ = request("acc-2", "POST", j2.ID, s.cancelBackupImport, nil)
}
