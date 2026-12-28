//go:build sqlite_fts5

package messenger

import (
	"context"
	"database/sql"
	"fmt"
	"testing"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/securehistory"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
)

func BenchmarkHistoryPage(b *testing.B) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		b.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	if err := schema.EnsureBaseSchema(db); err != nil {
		b.Fatal(err)
	}
	if err := schema.MigrateDatabaseSchema(b.Context(), db); err != nil {
		b.Fatal(err)
	}
	if _, err := db.Exec("INSERT INTO backend_meta(key,value) VALUES('messenger_user_id','200'); INSERT INTO threads(id,title,is_e2ee) VALUES('9001','Test',1)"); err != nil {
		b.Fatal(err)
	}
	page := make([]*securehistory.DecryptedMessage, 100)
	for i := range page {
		page[i] = makeTestBackupTextMessage(b, fmt.Sprint(i+1000), fmt.Sprint(300+i%5), int64(1700000000000+i), "fixture")
	}
	b.ReportAllocs()
	for b.Loop() {
		if err := persistEncryptedHistoryPage(b.Context(), db, 200, "9001", page, &securehistory.Device{}, "cursor", encryptedBackfillCursor{}, nil); err != nil {
			b.Fatal(err)
		}
	}
	var n int
	if err := db.QueryRow("SELECT COUNT(*) FROM messages").Scan(&n); err != nil || n != 100 {
		b.Fatalf("messages=%d err=%v", n, err)
	}
}

func BenchmarkMediaLocks(b *testing.B) {
	keys := make([]string, 10000)
	for i := range keys {
		keys[i] = fmt.Sprint("ls:", i)
	}
	b.ReportAllocs()
	for b.Loop() {
		s := new(messengerRuntime)
		for _, k := range keys {
			l := s.mediaLockForKey(k)
			if err := l.acquire(b.Context()); err != nil {
				b.Fatal(err)
			}
			l.release()
		}
	}
}

func TestMediaRefreshLockBound(t *testing.T) {
	s := new(messengerRuntime)
	keys := make(map[*mediaRefreshLock]string)
	for i := range 257 {
		key := fmt.Sprint("ls:", i)
		lock := s.mediaLockForKey(key)
		prior, collision := keys[lock]
		if !collision {
			keys[lock] = key
			continue
		}
		if err := s.mediaLockForKey(prior).acquire(t.Context()); err != nil {
			t.Fatal(err)
		}
		ctx, cancel := context.WithTimeout(t.Context(), 20*time.Millisecond)
		defer cancel()
		result := make(chan error, 1)
		go func() { result <- lock.acquire(ctx) }()
		select {
		case err := <-result:
			if err != context.DeadlineExceeded {
				t.Fatalf("waiter returned %v", err)
			}
		case <-time.After(2 * time.Second):
			lock.release()
			t.Fatal("canceled waiter blocked behind refresh")
		}
		lock.release()
		if err := lock.acquire(t.Context()); err != nil {
			t.Fatal(err)
		}
		lock.release()
		return
	}
	t.Fatal("more than 256 refresh locks")
}
