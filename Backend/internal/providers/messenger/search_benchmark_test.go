//go:build sqlite_fts5

package messenger

import (
	"context"
	"database/sql"
	"fmt"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"net/http"
	"net/http/httptest"
	"testing"
)

func BenchmarkThreadSearchCachedMessages(b *testing.B) {
	for _, messageCount := range []int{10_000, 100_000} {
		b.Run(fmt.Sprintf("messages_%d", messageCount), func(b *testing.B) {
			db, err := sql.Open("sqlite3", ":memory:")
			if err != nil {
				b.Fatal(err)
			}
			defer db.Close()
			db.SetMaxOpenConns(1)
			if _, err := db.Exec(`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, snippet TEXT, updated_at INTEGER); CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, body TEXT NOT NULL DEFAULT '', timestamp INTEGER NOT NULL, outgoing INTEGER NOT NULL DEFAULT 0)`); err != nil {
				b.Fatal(err)
			}
			tx, err := db.Begin()
			if err != nil {
				b.Fatal(err)
			}
			for thread := 0; thread < 1_000; thread++ {
				if _, err := tx.Exec(`INSERT INTO threads (id, title, snippet, updated_at) VALUES (?, ?, '', ?)`, fmt.Sprintf("t%04d", thread), fmt.Sprintf("Contact %04d", thread), thread); err != nil {
					_ = tx.Rollback()
					b.Fatal(err)
				}
			}
			for message := 0; message < messageCount; message++ {
				body := "ordinary cached message"
				if message%100 == 0 {
					body = "needle in a cached conversation"
				}
				if _, err := tx.Exec(`INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing) VALUES (?, ?, 'user', ?, ?, 0)`, fmt.Sprintf("m%06d", message), fmt.Sprintf("t%04d", message%1_000), body, message); err != nil {
					_ = tx.Rollback()
					b.Fatal(err)
				}
			}
			if err := tx.Commit(); err != nil {
				b.Fatal(err)
			}
			if err := schema.EnsureMessageSearch(context.Background(), db); err != nil {
				b.Fatal(err)
			}
			mux := http.NewServeMux()
			registerThreadSearchRoute(mux, db)
			for _, search := range []struct {
				name           string
				query          string
				legacyLikeScan bool
			}{
				{name: "fts_prefix", query: "needle"},
				{name: "legacy_like_scan", query: "eedl", legacyLikeScan: true},
			} {
				b.Run(search.name, func(b *testing.B) {
					b.ReportAllocs()
					b.ResetTimer()
					for i := 0; i < b.N; i++ {
						if search.legacyLikeScan {
							rows, err := db.Query(`SELECT DISTINCT t.id, t.title, t.snippet FROM threads t LEFT JOIN messages m ON m.thread_id=t.id WHERE t.title LIKE ? COLLATE NOCASE OR t.snippet LIKE ? COLLATE NOCASE OR m.body LIKE ? COLLATE NOCASE ORDER BY t.updated_at DESC LIMIT 30`, "%"+search.query+"%", "%"+search.query+"%", "%"+search.query+"%")
							if err != nil {
								b.Fatal(err)
							}
							for rows.Next() {
								var id, title, snippet string
								if err := rows.Scan(&id, &title, &snippet); err != nil {
									_ = rows.Close()
									b.Fatal(err)
								}
							}
							if err := rows.Err(); err != nil {
								_ = rows.Close()
								b.Fatal(err)
							}
							_ = rows.Close()
							continue
						}
						request := httptest.NewRequest("GET", "/v1/search/threads?q="+search.query, nil)
						response := httptest.NewRecorder()
						mux.ServeHTTP(response, request)
						if response.Code != 200 {
							b.Fatalf("search returned HTTP %d", response.Code)
						}
					}
				})
			}
		})
	}
}
