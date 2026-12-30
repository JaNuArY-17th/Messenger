package zalo

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func TestPublicRequestRejectsLogout(t *testing.T) {
	req := httptest.NewRequest(http.MethodPost, "/v1/logout", nil)
	if publicRequest(req) {
		t.Fatal("expected POST /v1/logout to require account authentication")
	}
}

func TestResolveSafeUploadFile(t *testing.T) {
	base := t.TempDir()
	dataDir := filepath.Join(base, "zalo")
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		t.Fatal(err)
	}
	s := &state{dataDir: dataDir}

	allowed := filepath.Join(dataDir, "sticker.png")
	if err := os.WriteFile(allowed, []byte("pngdata"), 0o600); err != nil {
		t.Fatal(err)
	}
	if got, _, err := s.resolveSafeUploadFile(allowed, 1024); err != nil || got == "" {
		t.Fatalf("expected allowed file to pass, got err=%v", err)
	}

	outside := filepath.Join(base, "secret.txt")
	if err := os.WriteFile(outside, []byte("secret"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, _, err := s.resolveSafeUploadFile(outside, 1024); err == nil {
		t.Fatal("expected file outside dataDir to be rejected")
	}

	symlink := filepath.Join(dataDir, "link.png")
	if err := os.Symlink(outside, symlink); err != nil {
		t.Fatal(err)
	}
	if _, _, err := s.resolveSafeUploadFile(symlink, 1024); err == nil {
		t.Fatal("expected symlink to be rejected")
	}
}

func TestResolveSafeUserFile(t *testing.T) {
	base := t.TempDir()
	dataDir := filepath.Join(base, "zalo")
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		t.Fatal(err)
	}
	s := &state{dataDir: dataDir}

	backup := filepath.Join(dataDir, "backup.zip")
	if err := os.WriteFile(backup, []byte("zipdata"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, _, err := s.resolveSafeUserFile(backup, []string{".zip"}, true); err != nil {
		t.Fatalf("expected valid backup zip to pass, got %v", err)
	}
	if _, _, err := s.resolveSafeUserFile(backup, []string{".db"}, true); err == nil {
		t.Fatal("expected mismatched extension to be rejected")
	}

	home, err := os.UserHomeDir()
	if err == nil && home != "" {
		sshKey := filepath.Join(home, ".ssh", "id_rsa.json")
		if _, _, err := s.resolveSafeUserFile(sshKey, []string{".json"}, false); err == nil {
			t.Fatal("expected sensitive ~/.ssh path to be rejected")
		}
	}
}
