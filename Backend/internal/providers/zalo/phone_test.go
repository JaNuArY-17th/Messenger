package zalo

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"database/sql"
	"encoding/binary"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	"github.com/amrakk/zcago/listener"
)

func TestConversationSnapshots(t *testing.T) {
	body, key := encryptedPreload(t, map[string]any{"conversations": []any{
		map[string]any{"conv_id": "g-123", "last_msgs": []any{map[string]any{"msgId": 1234567890123456789, "uidFrom": "7", "ts": 1700000000000, "content": "group"}}},
		map[string]any{"conv_id": "u-456", "last_msgs": `[{"msgId":"2","uidFrom":"456","ts":"1700000000000","content":"direct"}]`},
	}})
	result, err := decodePreloadDetailed(body, key)
	if err != nil || len(result.Messages) != 2 || !result.Messages[0].Group || result.Messages[0].Message.IDTo != "123" || result.Messages[0].Message.MsgID != "1234567890123456789" || result.Messages[1].Group {
		t.Fatalf("snapshot decode: %+v %v", result, err)
	}
}

func TestPhoneEventsRequireMatchingRequest(t *testing.T) {
	s := testState(t)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	job := &phoneSync{ctx: ctx, cancel: cancel, account: "42", public: "test-key"}
	s.phone = job
	s.phoneResult = phoneStatus{State: "awaiting_confirmation"}
	s.handlePhoneEvent("42", listener.SyncEvent{Action: "user_confirm", Data: json.RawMessage(`{"public_key":"other","user_action":1}`)})
	if s.phoneResult.State != "awaiting_confirmation" {
		t.Fatal("accepted unrelated event")
	}
	s.handlePhoneEvent("42", listener.SyncEvent{Action: "user_confirm", Data: json.RawMessage(`{"public_key":"test-key","user_action":1}`)})
	if s.phoneResult.State != "transferring" {
		t.Fatal("confirmation not received")
	}
	s.handlePhoneEvent("42", listener.SyncEvent{Action: "user_confirm", Data: json.RawMessage(`{"public_key":"test-key","user_action":0}`)})
	if s.phoneResult.State != "declined" || s.phone != nil || ctx.Err() == nil {
		t.Fatal("decline did not cancel")
	}

	ctx2, cancel2 := context.WithCancel(context.Background())
	defer cancel2()
	job2 := &phoneSync{ctx: ctx2, cancel: cancel2, account: "42", public: "test-key-2"}
	s.phone = job2
	s.phoneResult = phoneStatus{State: "transferring"}
	s.handlePhoneEvent("42", listener.SyncEvent{Action: "transfer_error", Data: json.RawMessage(`{"public_key":"test-key-2","error_code":102}`)})
	if s.phoneResult.State != "failed" || s.phoneResult.Detail != "transfer_error:error_code=102" {
		t.Fatalf("expected transfer_error:error_code=102 detail, got %+v", s.phoneResult)
	}

	s.handlePhoneEvent("42", listener.SyncEvent{Action: "transfer_after_login", Data: json.RawMessage(`{"temp_key":"tk-xyz"}`)})
	if s.mobileTempKey != "tk-xyz" {
		t.Fatalf("expected mobileTempKey tk-xyz, got %q", s.mobileTempKey)
	}
}

func TestDecryptZDBChunksAndHeader(t *testing.T) {
	dir := t.TempDir()
	plain := make([]byte, 65536+32)
	copy(plain, "ZDB4.0")
	binary.BigEndian.PutUint32(plain[14:18], 1)
	var header bytes.Buffer
	header.Write(plain[:18])
	binary.Write(&header, binary.BigEndian, uint32(8))
	header.WriteString("test.db\x00")
	binary.Write(&header, binary.BigEndian, uint32(20))
	copy(plain, header.Bytes())
	key := []byte("0123456789abcdef0123456789abcdef")
	block, _ := aes.NewCipher(key)
	encrypted := make([]byte, len(plain))
	for start := 0; start < len(plain); start += 65536 {
		end := min(start+65536, len(plain))
		cipher.NewCBCEncrypter(block, make([]byte, 16)).CryptBlocks(encrypted[start:end], plain[start:end])
	}
	input := filepath.Join(dir, "enc")
	output := filepath.Join(dir, "plain")
	if err := os.WriteFile(input, append([]byte{1, 2, 3, 4}, encrypted...), 0600); err != nil {
		t.Fatal(err)
	}
	if err := decryptPhoneBackup(input, output, key); err != nil {
		t.Fatal(err)
	}
	got, _ := os.ReadFile(output)
	if !bytes.Equal(got, plain) {
		t.Fatal("decryption mismatch")
	}
	f, _ := os.Open(output)
	defer f.Close()
	entries, err := readZDBHeader(f)
	if err != nil || len(entries) != 1 || entries[0].name != "test.db" || entries[0].size != 20 {
		t.Fatalf("%v %v", entries, err)
	}
}

func TestImportPhoneThreadAndDeduplicate(t *testing.T) {
	s := testState(t)
	path := filepath.Join(t.TempDir(), "thread.db")
	db, err := sql.Open("sqlite3", path)
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec(`CREATE TABLE messages(msgId TEXT,uidFrom TEXT,ts INTEGER,content TEXT);
 INSERT INTO messages VALUES('1','0',1700000000000,'outgoing'),('2','123',1700000001000,'incoming');`)
	db.Close()
	if err != nil {
		t.Fatal(err)
	}
	job := &phoneSync{ctx: context.Background(), account: "42"}
	n, skipped, err := s.importPhoneThread(job, path, "u-123")
	if err != nil || n != 2 || skipped != 0 {
		t.Fatalf("import %d %d %v", n, skipped, err)
	}
	n, skipped, err = s.importPhoneThread(job, path, "u-123")
	if err != nil || n != 0 || skipped != 0 {
		t.Fatalf("dedup %d %d %v", n, skipped, err)
	}
	var outgoing bool
	if err = s.db.QueryRow("SELECT outgoing FROM zalo_messages WHERE account='42' AND thread='u-123' AND id='1'").Scan(&outgoing); err != nil || !outgoing {
		t.Fatalf("outgoing=%v %v", outgoing, err)
	}
}

func TestPhoneBackupFallbackMapsUnseenThread(t *testing.T) {
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "3_100_999.db")
	db, err := sql.Open("sqlite3", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec(`CREATE TABLE messages(msgId TEXT, uidFrom TEXT, idTo TEXT, ts INTEGER, content TEXT);
	INSERT INTO messages VALUES('m1','888','42',1700000000000,'stranger chat');`)
	db.Close()
	if err != nil {
		t.Fatal(err)
	}
	key, ok := inferThreadKeyFromBackupDB(context.Background(), dbPath, "42", "3_100_999.db")
	if !ok || key != "u-888" {
		t.Fatalf("expected inferred u-888, got %q ok=%v", key, ok)
	}

	grpPath := filepath.Join(dir, "4_100_777.db")
	gdb, err := sql.Open("sqlite3", grpPath)
	if err != nil {
		t.Fatal(err)
	}
	_, err = gdb.Exec(`CREATE TABLE messages(msgId TEXT, uidFrom TEXT, idTo TEXT, ts INTEGER, content TEXT);
	INSERT INTO messages VALUES('m2','42','g555',1700000000000,'group chat');`)
	gdb.Close()
	if err != nil {
		t.Fatal(err)
	}
	gkey, gok := inferThreadKeyFromBackupDB(context.Background(), grpPath, "42", "4_100_777.db")
	if !gok || gkey != "g-555" {
		t.Fatalf("expected inferred g-555, got %q ok=%v", gkey, gok)
	}
}
