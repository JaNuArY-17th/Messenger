package zalo

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha512"
	"database/sql"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"golang.org/x/crypto/pbkdf2"
)

func encodeLegacyPCTest(text, key string) string {
	k := []rune(key)
	var out []rune
	i := 0
	for _, r := range text {
		out = append(out, r^k[i%len(k)])
		i++
	}
	return string(out)
}
func TestLegacyZaloPCEncryptedImport(t *testing.T) {
	root := t.TempDir()
	dir := filepath.Join(root, "Database", "_production", "42", "Core", "Message")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, "g123.db")
	dsn := strings.Replace(strings.Replace(legacyPCCipherDSN(path, legacyPCDefaultKey), "mode=ro", "mode=rwc", 1), "immutable=1", "immutable=0", 1)
	db, err := sql.Open("sqlite3", dsn)
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec(`CREATE TABLE message(msgId TEXT,cliMsgId TEXT,fromUid TEXT,dName TEXT,msgType INTEGER,sendDttm INTEGER,message TEXT)`)
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := json.Marshal(encodeLegacyPCTest("Xin chào", legacyPCDefaultKey))
	_, err = db.Exec("INSERT INTO message VALUES(?,?,?,?,?,?,?)", "m1", "", "7", "An", 1, 1700000000000, string(raw))
	if err != nil {
		t.Fatal(err)
	}
	photo, _ := json.Marshal(encodeLegacyPCTest(`{"oriUrl":"https://photo.zdn.vn/a.jpg","thumbUrl":"https://photo.zdn.vn/t.jpg"}`, legacyPCDefaultKey))
	_, err = db.Exec("INSERT INTO message VALUES(?,?,?,?,?,?,?)", "m2", "", "0", "Tôi", 2, 1700000001000, string(photo))
	if err != nil {
		t.Fatal(err)
	}
	db.Close()
	indexPath := filepath.Join(root, "Database", "_production", "42", "Core", "Index.db")
	index, err := sql.Open("sqlite3", strings.Replace(strings.Replace(legacyPCCipherDSN(indexPath, legacyPCDefaultKey), "mode=ro", "mode=rwc", 1), "immutable=1", "immutable=0", 1))
	if err != nil {
		t.Fatal(err)
	}
	if _, err = index.Exec("CREATE TABLE [group](userId TEXT,displayName TEXT); INSERT INTO [group] VALUES('123','Nhóm thử')"); err != nil {
		t.Fatal(err)
	}
	index.Close()
	header, err := os.ReadFile(path)
	if err != nil || bytes.HasPrefix(header, []byte("SQLite format 3")) {
		t.Fatal("fixture must be encrypted")
	}
	// Verify the page layout against the SQLCipher v4 format used by Zalolite.
	derived := pbkdf2.Key([]byte(legacyPCDefaultKey), header[:16], 256000, 32, sha512.New)
	block, err := aes.NewCipher(derived)
	if err != nil {
		t.Fatal(err)
	}
	page := append([]byte(nil), header[16:4096-80]...)
	cipher.NewCBCDecrypter(block, header[4096-80:4096-80+16]).CryptBlocks(page, page)
	if page[0] != 0x10 || page[1] != 0x00 {
		t.Fatal("fixture differs from Zalolite SQLCipher v4 layout")
	}
	paths, total, err := legacyPCSources(root, "42")
	if err != nil || len(paths) != 1 || total <= 0 {
		t.Fatalf("sources %v %d %v", paths, total, err)
	}
	if _, _, err = legacyPCSources(dir, "99"); err == nil {
		t.Fatal("wrong account directory accepted")
	}
	s := openTestZaloState(t)
	names := legacyPCNames(context.Background(), path, legacyPCDefaultKey)
	if names["g-123"] != "Nhóm thử" {
		t.Fatalf("names %v", names)
	}
	if _, _, err = s.importLegacyPC(context.Background(), path, "wrong-key", "42", nil); err == nil {
		t.Fatal("wrong key accepted")
	}
	n, skip, err := s.importLegacyPC(context.Background(), path, legacyPCDefaultKey, "42", names)
	if err != nil || n != 2 || skip != 0 {
		t.Fatalf("import %d %d %v", n, skip, err)
	}
	var body string
	var outgoing bool
	if err = s.db.QueryRow("SELECT body,outgoing FROM zalo_messages WHERE account='42' AND thread='g-123' AND id='m1'").Scan(&body, &outgoing); err != nil || body != "Xin chào" || outgoing {
		t.Fatalf("message %q %v %v", body, outgoing, err)
	}
	var media string
	if err = s.db.QueryRow("SELECT attachments FROM zalo_message_media WHERE account='42' AND thread='g-123' AND message='m2'").Scan(&media); err != nil || !strings.Contains(media, "image") {
		t.Fatalf("media %s %v", media, err)
	}
	var title string
	if err = s.db.QueryRow("SELECT title FROM zalo_threads WHERE account='42' AND id='g-123'").Scan(&title); err != nil || title != "Nhóm thử" {
		t.Fatalf("title %q %v", title, err)
	}
	n, skip, err = s.importLegacyPC(context.Background(), path, legacyPCDefaultKey, "42", names)
	if err != nil || n != 0 || skip != 2 {
		t.Fatalf("repeat %d %d %v", n, skip, err)
	}
}
