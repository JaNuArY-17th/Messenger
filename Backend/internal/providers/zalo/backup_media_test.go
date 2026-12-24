package zalo

import (
	"archive/tar"
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestBackupMediaImportLinksAndIsolates(t *testing.T) {
	s := openTestZaloState(t)
	s.importMediaRoot = filepath.Join(t.TempDir(), "ImportedMedia")
	const key = "12345:test-dkey-secret-value"
	var plain bytes.Buffer
	tw := tar.NewWriter(&plain)
	entries := []struct{ name, body string }{
		{"200/ZaloDownloads/resource/100/picture/1700000000000_100_a.jpg", "image bytes"},
		{"200/ZaloDownloads/resource/g555/video/1700000001000_555_a.mp4", "video bytes"},
		{"200/ZaloDownloads/resource/100/../picture/escape.jpg", "bad"},
		{"200/ZaloDownloads/resource/100/file/explicit", "file bytes"},
		{"200/ZaloDownloads/database/200_zmessage.zdb", "{\"userId\":\"100\",\"fromUid\":\"100\",\"msgId\":\"a\",\"msgType\":2,\"sendDttm\":1700000000100,\"message\":\"photo\"}\n" +
			"{\"userId\":\"g555\",\"fromUid\":\"0\",\"msgId\":\"b\",\"msgType\":18,\"sendDttm\":1700000001100,\"message\":\"video\"}\n" +
			"{\"userId\":\"100\",\"fromUid\":\"100\",\"msgId\":\"c\",\"msgType\":19,\"localPath\":\"C:/ZaloDownloads/resource/100/file/explicit\",\"sendDttm\":1700000002000,\"message\":\"[Tập tin] report.pdf\"}\n"},
	}
	for _, entry := range entries {
		if err := tw.WriteHeader(&tar.Header{Name: entry.name, Mode: 0600, Size: int64(len(entry.body))}); err != nil {
			t.Fatal(err)
		}
		if _, err := tw.Write([]byte(entry.body)); err != nil {
			t.Fatal(err)
		}
	}
	if err := tw.Close(); err != nil {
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
	for i := 0; i < 2; i++ {
		var linked int
		imported, skipped, err := s.importZlZipBackupMedia(archive, key, "200", &linked)
		if err != nil || linked != 3 || (i == 0 && imported != 3) || (i == 1 && (imported != 0 || skipped != 3)) {
			t.Fatalf("round %d: imported=%d skipped=%d linked=%d err=%v", i, imported, skipped, linked, err)
		}
	}
	rows, err := s.db.Query("SELECT message,attachments FROM zalo_message_media WHERE account='200'")
	if err != nil {
		t.Fatal(err)
	}
	count := 0
	for rows.Next() {
		var id, raw string
		if err := rows.Scan(&id, &raw); err != nil {
			t.Fatal(err)
		}
		var media []attachment
		if json.Unmarshal([]byte(raw), &media) != nil || len(media) != 1 || !strings.HasPrefix(media[0].URL, "file:") {
			t.Fatalf("invalid media: %s", raw)
		}
		if id == "c" && (!strings.HasSuffix(media[0].URL, ".pdf") || media[0].Title != "report.pdf") {
			t.Fatalf("file name not restored: %s", raw)
		}
		count++
	}
	rows.Close()
	if count != 3 {
		t.Fatalf("linked %d", count)
	}
	other := newBackupMediaImport(s.importMediaRoot, "other")
	if strings.Contains(other.root, filepath.Base(newBackupMediaImport(s.importMediaRoot, "200").root)) {
		t.Fatal("account roots overlap")
	}
}

func TestBackupMediaRejectsUnsafeAndAmbiguous(t *testing.T) {
	for _, name := range []string{"/ZaloDownloads/resource/1/picture/x", "x/ZaloDownloads/resource/1/../picture/x", "x/ZaloDownloads/resource/1/file/.hidden", "x/ZaloDownloads/file/hash", "x/ZaloDownloads/resource/1/file/a/b", "x/ZaloDownloads/resource/1/file/a\\b"} {
		if _, ok := backupMediaRelative(name); ok {
			t.Errorf("accepted %q", name)
		}
	}
	m := &backupMediaImport{
		files: []backupMediaFile{{relative: "resource/100/picture/1700000000000_x.jpg", location: "/file"}},
		rows: []backupMediaRow{
			{thread: "u-100", id: "a", kind: "image", timestamp: 1700000000100},
			{thread: "u-100", id: "b", kind: "image", timestamp: 1699999999900},
		},
	}
	if len(m.links()) != 0 {
		t.Fatal("ambiguous timestamp must not be linked")
	}
	m.rows = []backupMediaRow{{thread: "u-999", id: "x", kind: "image", local: "resource/100/picture/1700000000000_x.jpg"}}
	if len(m.links()) != 0 {
		t.Fatal("cross-thread explicit path linked")
	}
}
