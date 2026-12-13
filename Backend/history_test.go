package main

import (
	"context"
	"database/sql"
	"path/filepath"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/securehistory"
	"go.mau.fi/whatsmeow/proto/waAdv"
	"go.mau.fi/whatsmeow/store/sqlstore"
	waTypes "go.mau.fi/whatsmeow/types"
	_ "modernc.org/sqlite"
)

func TestExpectedEncryptedHistoryMessageCountExcludesOnlyKnownMetadata(t *testing.T) {
	messages := []*securehistory.ArchiveMessage{
		nil,
		{ID: "visibility", Protobufs: &securehistory.ArchiveProtobufs{Tags: []string{"EB_VISIBILITY_METADATA"}}},
		{ID: "text"},
		{ID: "attachment", Protobufs: &securehistory.ArchiveProtobufs{Tags: []string{"ATTACHMENT"}}},
	}
	if got := expectedEncryptedHistoryMessageCount(messages); got != 2 {
		t.Fatalf("expected message count = %d, want 2", got)
	}
}

func TestEncryptedHistoryNextCursorRejectsMissingRange(t *testing.T) {
	if _, _, err := encryptedHistoryNextCursor(nil, 100); err == nil {
		t.Fatal("nil range was accepted")
	}
	if _, _, err := encryptedHistoryNextCursor(&securehistory.MessageRangeInfo{}, 100); err == nil {
		t.Fatal("range without hasMoreBefore was accepted")
	}
}

func TestEncryptedHistoryNextCursorRequiresBackwardProgress(t *testing.T) {
	more := true
	for _, next := range []int64{-1, 100, 101} {
		if _, _, err := encryptedHistoryNextCursor(&securehistory.MessageRangeInfo{Before: next, HasMoreBefore: &more}, 100); err == nil {
			t.Fatalf("cursor %d was accepted", next)
		}
	}
}

func TestEncryptedHistoryNextCursorReportsCompletion(t *testing.T) {
	more := true
	next, complete, err := encryptedHistoryNextCursor(&securehistory.MessageRangeInfo{Before: 50, HasMoreBefore: &more}, 100)
	if err != nil || next != 50 || complete {
		t.Fatalf("more page = (%d, %t, %v), want (50, false, nil)", next, complete, err)
	}

	more = false
	next, complete, err = encryptedHistoryNextCursor(&securehistory.MessageRangeInfo{Before: 0, HasMoreBefore: &more}, 50)
	if err != nil || next != 0 || !complete {
		t.Fatalf("last page = (%d, %t, %v), want (0, true, nil)", next, complete, err)
	}

	// Final/empty page may keep Before == current before when HasMoreBefore is false.
	next, complete, err = encryptedHistoryNextCursor(&securehistory.MessageRangeInfo{Before: 50, HasMoreBefore: &more}, 50)
	if err != nil || next != 50 || !complete {
		t.Fatalf("empty final page = (%d, %t, %v), want (50, true, nil)", next, complete, err)
	}
}

func TestPersistEncryptedHistoryPageRejectsAccountSwitch(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec(`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '200')`); err != nil {
		t.Fatal(err)
	}

	err = persistEncryptedHistoryPage(context.Background(), db, 100, "thread", nil, &securehistory.Device{}, "cursor", encryptedBackfillCursor{Before: 1}, nil)
	if err == nil {
		t.Fatal("backfill page from a previous account was persisted")
	}
	var cursorCount int
	if err := db.QueryRow(`SELECT COUNT(*) FROM backend_meta WHERE key='cursor'`).Scan(&cursorCount); err != nil {
		t.Fatal(err)
	}
	if cursorCount != 0 {
		t.Fatalf("stored cursor rows = %d, want 0", cursorCount)
	}
}

func TestWhatsmeowDeviceSaveWithSQLCipher(t *testing.T) {
	dbPath := filepath.Join(t.TempDir(), "test.sqlite")
	key := make([]byte, databaseKeySize)
	for i := range key {
		key[i] = byte(i + 1)
	}
	db, err := sql.Open("sqlite3", encryptedDatabaseDSN(dbPath, key))
	if err != nil {
		t.Fatalf("open sqlcipher db: %v", err)
	}
	defer db.Close()
	waStore := sqlstore.NewWithDB(db, "sqlite3", nil)
	if err := waStore.Upgrade(context.Background()); err != nil {
		t.Fatalf("upgrade waStore: %v", err)
	}
	dev := waStore.NewDevice()
	dev.ID = &waTypes.JID{User: "12345", Device: 1, Server: waTypes.MessengerServer}
	dev.Account = &waAdv.ADVSignedDeviceIdentity{
		Details:             []byte{},
		AccountSignatureKey: make([]byte, 32),
		AccountSignature:    make([]byte, 64),
		DeviceSignature:     make([]byte, 64),
	}
	if err := dev.Save(context.Background()); err != nil {
		t.Fatalf("save whatsmeow device: %v", err)
	}
	loaded, err := waStore.GetDevice(context.Background(), *dev.ID)
	if err != nil || loaded == nil {
		t.Fatalf("reload whatsmeow device: loaded=%v err=%v", loaded, err)
	}
}
