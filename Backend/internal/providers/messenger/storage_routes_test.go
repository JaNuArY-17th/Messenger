package messenger

import (
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestMediaStorageStatsAndClear(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer db.Close()

	schema := `
	CREATE TABLE message_attachments (
		attachment_id TEXT PRIMARY KEY,
		message_id TEXT NOT NULL,
		attachment_kind TEXT NOT NULL DEFAULT '',
		playable_url TEXT NOT NULL DEFAULT '',
		direct_path TEXT NOT NULL DEFAULT '',
		is_encrypted INTEGER NOT NULL DEFAULT 0,
		local_data BLOB
	);
	INSERT INTO message_attachments VALUES ('v_ls', 'm1', 'video', 'https://cdn.example/v.mp4', '', 0, X'01020304');
	INSERT INTO message_attachments VALUES ('v_e2ee', 'm2', 'video', '', '/v/t62/enc', 1, X'0506070809');
	INSERT INTO message_attachments VALUES ('v_orphan', 'm3', 'video', '', '', 0, X'0A0B');
	INSERT INTO message_attachments VALUES ('img_keep', 'm4', 'image', 'https://cdn.example/i.jpg', '', 0, X'0C0D0E');
	`
	if _, err := db.Exec(schema); err != nil {
		t.Fatalf("seed db: %v", err)
	}

	mux := http.NewServeMux()
	registerMediaStorageRoutes(mux, db)

	// 1. Check initial stats (only v_ls + v_e2ee = 2 rows, 4 + 5 = 9 bytes)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest("GET", "/v1/media/storage-stats", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("stats status=%d body=%s", rec.Code, rec.Body.String())
	}
	var stats map[string]int64
	if err := json.Unmarshal(rec.Body.Bytes(), &stats); err != nil {
		t.Fatalf("decode stats: %v", err)
	}
	if stats["dbVideoBlobCount"] != 2 || stats["dbVideoBlobBytes"] != 9 {
		t.Fatalf("unexpected stats: %+v", stats)
	}

	// 2. Clear video blobs
	rec = httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest("POST", "/v1/media/storage-clear", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("clear status=%d body=%s", rec.Code, rec.Body.String())
	}
	var cleared map[string]int64
	if err := json.Unmarshal(rec.Body.Bytes(), &cleared); err != nil {
		t.Fatalf("decode clear: %v", err)
	}
	if cleared["clearedCount"] != 2 || cleared["freedBytes"] != 9 {
		t.Fatalf("unexpected clear result: %+v", cleared)
	}

	// 3. Verify orphan video & image local_data were preserved
	var orphanLen, imgLen, clearedLen int64
	_ = db.QueryRow(`SELECT COALESCE(length(local_data), 0) FROM message_attachments WHERE attachment_id='v_orphan'`).Scan(&orphanLen)
	_ = db.QueryRow(`SELECT COALESCE(length(local_data), 0) FROM message_attachments WHERE attachment_id='img_keep'`).Scan(&imgLen)
	_ = db.QueryRow(`SELECT COALESCE(length(local_data), 0) FROM message_attachments WHERE attachment_id='v_ls'`).Scan(&clearedLen)
	if orphanLen != 2 || imgLen != 3 || clearedLen != 0 {
		t.Fatalf("unexpected remaining blob sizes: orphan=%d img=%d cleared=%d", orphanLen, imgLen, clearedLen)
	}
}
