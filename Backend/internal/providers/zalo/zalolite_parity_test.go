package zalo

import (
	"archive/tar"
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"database/sql"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/amrakk/zcago/model"
	_ "github.com/mutecomm/go-sqlcipher/v4"
)

func openTestZaloState(t *testing.T) *state {
	t.Helper()
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	db.SetMaxOpenConns(1)
	if err := initSchema(db); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	return &state{db: db, ctx: context.Background()}
}

func TestReactionNormalizationAndZeroDeduplication(t *testing.T) {
	icon, emoji, ok := normalizeReactionEmoji("😡")
	if !ok || icon != model.ReactionAngry || emoji != "😡" {
		t.Fatalf("expected angry mapping, got %v %q %v", icon, emoji, ok)
	}
	icon, emoji, ok = normalizeReactionEmoji("😂")
	if !ok || icon != model.ReactionHaha || emoji != "😂" {
		t.Fatalf("expected haha mapping, got %v %q %v", icon, emoji, ok)
	}

	// Self reaction stored under both "0" and UIN must count once (zalolite re-notes/75).
	agg := aggregateReactions("12345", []reactionRow{
		{ReactorID: "0", Icon: string(model.ReactionHeart)},
		{ReactorID: "12345", Icon: string(model.ReactionHeart)},
		{ReactorID: "99999", Icon: string(model.ReactionHeart)},
	})
	if len(agg) != 1 || agg[0].Count != 2 || !agg[0].Me {
		t.Fatalf("expected deduplicated heart count=2 me=true, got %+v", agg)
	}
}

func TestRecallKeepsMessageInPlace(t *testing.T) {
	s := openTestZaloState(t)
	_, err := s.db.Exec("INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES('acc','u-1','m1','acc','Me','hello',1000,1,0)")
	if err != nil {
		t.Fatal(err)
	}
	_, _ = s.db.Exec("INSERT INTO zalo_message_media VALUES('acc','u-1','m1','[{\"id\":\"m1\",\"kind\":\"image\",\"url\":\"https://f1.zadn.vn/a.jpg\"}]')")

	if err := s.markMessageRecalled(context.Background(), "acc", "u-1", "m1"); err != nil {
		t.Fatal(err)
	}
	var body string
	var recalled bool
	if err := s.db.QueryRow("SELECT body, recalled FROM zalo_messages WHERE account='acc' AND thread='u-1' AND id='m1'").Scan(&body, &recalled); err != nil {
		t.Fatalf("recalled message must stay in place: %v", err)
	}
	if !recalled || body != recalledMessageText {
		t.Fatalf("unexpected recalled row: body=%q recalled=%v", body, recalled)
	}
	var mediaCount int
	_ = s.db.QueryRow("SELECT count(*) FROM zalo_message_media WHERE account='acc' AND thread='u-1' AND message='m1'").Scan(&mediaCount)
	if mediaCount != 0 {
		t.Fatalf("expected media cleared on recall, got %d", mediaCount)
	}
}

func TestTypingTTLExpiry(t *testing.T) {
	s := openTestZaloState(t)
	s.recordTyping("u-42", "42")
	got := s.activeTyping("u-42")
	if len(got) != 1 || got[0] != "42" {
		t.Fatalf("expected active typing [42], got %v", got)
	}
	s.mu.Lock()
	s.typing["u-42"]["42"] = time.Now().Add(-time.Second)
	s.mu.Unlock()
	if len(s.activeTyping("u-42")) != 0 {
		t.Fatal("expected expired typing entry to be cleared")
	}
}

func TestEmoticonCodesDisplayOnly(t *testing.T) {
	if got := displayEmoticons("/-strong"); got != "👍" {
		t.Fatalf("expected 👍, got %q", got)
	}
	if got := displayEmoticons(":>"); got != "😄" {
		t.Fatalf("expected 😄, got %q", got)
	}
	if got := displayEmoticons("Hello /-heart world"); got != "Hello ❤️ world" {
		t.Fatalf("expected inline heart emoji, got %q", got)
	}
	// Quick faces embedded in prose should remain untouched.
	if got := displayEmoticons("ratio a:>b"); got != "ratio a:>b" {
		t.Fatalf("expected prose unchanged, got %q", got)
	}
}

func TestDisplayEmoticonsWithMentionsAdjustsOffsets(t *testing.T) {
	// "Hello /-strong @An ơi" -> "Hello 👍 @An ơi"
	// "/-strong" is 8 UTF-16 units; "👍" is 2 UTF-16 units (delta = -6).
	// "@An" moves from UTF-16 offset 15 to 9.
	body, mentions := displayEmoticonsWithMentions("Hello /-strong @An ơi", []textMention{
		{UserID: "99", Offset: 15, Length: 3, Type: "person"},
	})
	if body != "Hello 👍 @An ơi" {
		t.Fatalf("unexpected body %q", body)
	}
	if len(mentions) != 1 || mentions[0].Offset != 9 || mentions[0].Length != 3 {
		t.Fatalf("unexpected adjusted mentions: %+v", mentions)
	}

	// Standalone emoticon clears mentions.
	body2, mentions2 := displayEmoticonsWithMentions(":>", []textMention{
		{UserID: "99", Offset: 0, Length: 2, Type: "person"},
	})
	if body2 != "😄" || len(mentions2) != 0 {
		t.Fatalf("expected standalone emoticon without mentions, got %q %+v", body2, mentions2)
	}
}

func TestGroupNoticeDetection(t *testing.T) {
	if !isGroupNotice("An đã rời khỏi nhóm", "123", "An") {
		t.Fatal("expected leave notice detected")
	}
	if !isGroupNotice("Bình ghim 1 tin nhắn", "0", "") {
		t.Fatal("expected sender 0 notice detected")
	}
	if isGroupNotice("Hôm nay đi ăn gì?", "123", "An") {
		t.Fatal("normal chat must not be classified as system notice")
	}
}

func TestPhoneLookupValidation(t *testing.T) {
	for _, valid := range []string{"0912345678", "0912 345 678", "84912345678", "+84 912 345 678"} {
		if !isValidZaloPhone(valid) {
			t.Fatalf("expected valid phone: %q", valid)
		}
	}
	for _, invalid := range []string{"09123", "1234567890", "84912345"} {
		if isValidZaloPhone(invalid) {
			t.Fatalf("expected invalid partial phone: %q", invalid)
		}
	}
}

func TestZlZipStreamingDecryptV2AndIdempotent(t *testing.T) {
	s := openTestZaloState(t)
	keyStr := "12345:test-dkey-secret-value"
	var tarBuf bytes.Buffer
	tw := tar.NewWriter(&tarBuf)
	content := []byte(`{"userId":100,"fromUid":100,"toUid":200,"msgId":9007199254740993,"sendDttm":1700000000000,"message":"hello backup"}` + "\n" +
		`{"userId":"g555","fromUid":"0","toUid":"g555","msgId":"m-2","sendDttm":"1700000001000","message":"group hi"}` + "\n")
	if err := tw.WriteHeader(&tar.Header{Name: "12345/ZaloDownloads/database/12345_zmessage.zdb", Mode: 0600, Size: int64(len(content))}); err != nil {
		t.Fatal(err)
	}
	if _, err := tw.Write(content); err != nil {
		t.Fatal(err)
	}
	_ = tw.Close()

	plain := tarBuf.Bytes()
	if rem := len(plain) % aes.BlockSize; rem != 0 {
		plain = append(plain, make([]byte, aes.BlockSize-rem)...)
	}
	digest := sha256.Sum256([]byte(keyStr))
	block, err := aes.NewCipher(digest[:])
	if err != nil {
		t.Fatal(err)
	}
	iv := []byte("zie" + keyStr[:13])
	enc := make([]byte, len(plain))
	cipher.NewCBCEncrypter(block, iv).CryptBlocks(enc, plain)

	tmp := filepath.Join(t.TempDir(), "backup.zl.zip")
	if err := os.WriteFile(tmp, enc, 0600); err != nil {
		t.Fatal(err)
	}

	if _, _, err := s.importZlZipBackup(tmp, "wrong-key-value-12345", "200"); err == nil {
		t.Fatal("expected wrong key to fail checksum validation")
	}
	imported, skipped, err := s.importZlZipBackup(tmp, keyStr, "200")
	if err != nil || imported != 2 || skipped != 0 {
		t.Fatalf("first import unexpected result: imported=%d skipped=%d err=%v", imported, skipped, err)
	}
	// Re-importing the same archive must be idempotent.
	imported2, skipped2, err := s.importZlZipBackup(tmp, keyStr, "200")
	if err != nil || imported2 != 0 || skipped2 != 2 {
		t.Fatalf("second import must skip duplicates: imported=%d skipped=%d err=%v", imported2, skipped2, err)
	}
}
