package zalo

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func TestLegacyHistoryImportFormatsAndIsolation(t *testing.T) {
	s := openTestZaloState(t)
	dir := t.TempDir()
	write := func(name, body string) string {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, []byte(body), 0600); err != nil {
			t.Fatal(err)
		}
		return path
	}
	jsonPath := write("threads_cache.json", `{"threads":[{"id":"123","name":"Group","is_group":true,"messages":[{"id":"m1","sender":"An","text":"Xin chào","is_outgoing":false,"ts":1700000000000,"is_starred":true,"reply_to_id":"m0","reply_to_text":"Hi"},{"id":"m2","sender":"An","text":"[Nhãn dán]","ts":1700000001000,"sticker_id":42,"sticker_cate_id":7}]}]}`)
	ctx := context.Background()
	n, skip, err := s.importLegacyHistory(ctx, jsonPath, "a", nil)
	if err != nil || n != 2 || skip != 0 {
		t.Fatalf("import %d %d %v", n, skip, err)
	}
	n, skip, err = s.importLegacyHistory(ctx, jsonPath, "a", nil)
	if err != nil || n != 0 || skip != 2 {
		t.Fatalf("repeat %d %d %v", n, skip, err)
	}
	var count int
	if err = s.db.QueryRow("SELECT count(*) FROM zalo_messages WHERE account='a' AND thread='g-123'").Scan(&count); err != nil || count != 2 {
		t.Fatalf("messages %d %v", count, err)
	}
	var starred bool
	if err = s.db.QueryRow("SELECT starred FROM zalo_message_flags WHERE account='a' AND thread='g-123' AND message='m1'").Scan(&starred); err != nil || !starred {
		t.Fatalf("starred %v %v", starred, err)
	}
	var raw string
	if err = s.db.QueryRow("SELECT attachments FROM zalo_message_media WHERE account='a' AND thread='g-123' AND message='m2'").Scan(&raw); err != nil {
		t.Fatal(err)
	}
	var media []attachment
	if json.Unmarshal([]byte(raw), &media) != nil || len(media) != 1 || media[0].Kind != "sticker" {
		t.Fatal(raw)
	}
	jsonl := write("history.jsonl", "{\"account\":\"b\",\"threadID\":\"u-9\",\"id\":\"x\",\"body\":\"private\",\"timestamp\":1700000000000}\n")
	if _, _, err = s.importLegacyHistory(ctx, jsonl, "a", nil); err == nil {
		t.Fatal("accepted another account")
	}
	n, _, err = s.importLegacyHistory(ctx, jsonl, "b", nil)
	if err != nil || n != 1 {
		t.Fatalf("jsonl %d %v", n, err)
	}
	if err = s.db.QueryRow("SELECT count(*) FROM zalo_messages WHERE account='a' AND id='x'").Scan(&count); err != nil || count != 0 {
		t.Fatal("cross account leak")
	}
}

func TestLegacyZaloliteSQLiteAndSourceValidation(t *testing.T) {
	s := openTestZaloState(t)
	dir := t.TempDir()
	path := filepath.Join(dir, "42_history.db")
	db, err := sql.Open("sqlite3", path)
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec(`CREATE TABLE threads(thread_id TEXT PRIMARY KEY,name TEXT,is_group INTEGER,last_ts INTEGER);
 CREATE TABLE messages(msg_id TEXT PRIMARY KEY,thread_id TEXT,sender_id TEXT,sender_name TEXT,text TEXT,msg_type TEXT,ts INTEGER,is_outgoing INTEGER,raw_json TEXT);
 INSERT INTO threads VALUES('123','Group',1,1700000000000);
 INSERT INTO messages VALUES('m1','123','7','An','Hi','chat.text',1700000000000,0,'{"is_pinned":true}');`)
	if err != nil {
		t.Fatal(err)
	}
	db.Close()
	if _, _, err = legacySources(path, "99"); err == nil {
		t.Fatal("wrong owner accepted")
	}
	paths, total, err := legacySources(dir, "42")
	if err != nil || len(paths) != 1 || total <= 0 {
		t.Fatalf("sources %v %d %v", paths, total, err)
	}
	n, _, err := s.importLegacyHistory(context.Background(), path, "42", nil)
	if err != nil || n != 1 {
		t.Fatalf("sqlite %d %v", n, err)
	}
	var pinned bool
	if err = s.db.QueryRow("SELECT local_pinned FROM zalo_message_flags WHERE account='42' AND thread='g-123' AND message='m1'").Scan(&pinned); err != nil || !pinned {
		t.Fatalf("pin %v %v", pinned, err)
	}
	raw := []byte(`{"path":` + strconvQuote(path) + `,"confirmAccount":"99"}`)
	r := httptest.NewRequest("POST", "/", bytes.NewReader(raw))
	r = r.WithContext(context.WithValue(r.Context(), httpapi.AccountIDKey{}, "42"))
	w := httptest.NewRecorder()
	s.startLegacyImport(w, r)
	if w.Code != 400 {
		t.Fatalf("confirmation %d", w.Code)
	}
	if err = os.Symlink(path, filepath.Join(dir, "link.db")); err == nil {
		if _, _, err = legacySources(filepath.Join(dir, "link.db"), "42"); err == nil {
			t.Fatal("symlink accepted")
		}
	}
}
func strconvQuote(s string) string { b, _ := json.Marshal(s); return string(b) }

func TestHistoryExportImportRoundTrip(t *testing.T) {
	source := openTestZaloState(t)
	_, err := source.db.Exec(`INSERT INTO zalo_threads(account,id,title,updated,is_group) VALUES('42','g-123','Team',1700000000000,1);
 INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES('42','g-123','m1','7','An','Hello',1700000000000,0,0);
 INSERT INTO zalo_message_flags(account,thread,message,starred,local_pinned) VALUES('42','g-123','m1',1,1);
 INSERT INTO zalo_message_replies(account,thread,message,data) VALUES('42','g-123','m1','{"targetID":"m0","senderName":"B","snippet":"Hi"}');`)
	if err != nil {
		t.Fatal(err)
	}
	var data bytes.Buffer
	if err = exportHistory(context.Background(), source.db, "42", &data); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), "history.jsonl")
	if err = os.WriteFile(path, data.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
	dest := openTestZaloState(t)
	n, skip, err := dest.importLegacyHistory(context.Background(), path, "42", nil)
	if err != nil || n != 1 || skip != 0 {
		t.Fatalf("roundtrip %d %d %v", n, skip, err)
	}
	var title, reply string
	var starred, pinned bool
	if err = dest.db.QueryRow("SELECT title FROM zalo_threads WHERE account='42' AND id='g-123'").Scan(&title); err != nil || title != "Team" {
		t.Fatalf("title %q %v", title, err)
	}
	if err = dest.db.QueryRow("SELECT starred,local_pinned FROM zalo_message_flags WHERE account='42' AND thread='g-123' AND message='m1'").Scan(&starred, &pinned); err != nil || !starred || !pinned {
		t.Fatalf("flags %v %v %v", starred, pinned, err)
	}
	if err = dest.db.QueryRow("SELECT data FROM zalo_message_replies WHERE account='42' AND thread='g-123' AND message='m1'").Scan(&reply); err != nil || !bytes.Contains([]byte(reply), []byte("m0")) {
		t.Fatalf("reply %q %v", reply, err)
	}
}

func TestLegacyImportJobCompletes(t *testing.T) {
	s := openTestZaloState(t)
	path := filepath.Join(t.TempDir(), "export.json")
	if err := os.WriteFile(path, []byte(`[{"id":"123","name":"Alice","is_group":false,"messages":[{"id":"1","sender":"Alice","text":"Hello","ts":1700000000000}]}]`), 0600); err != nil {
		t.Fatal(err)
	}
	payload, _ := json.Marshal(map[string]string{"path": path, "confirmAccount": "42"})
	req := httptest.NewRequest("POST", "/", bytes.NewReader(payload))
	req = req.WithContext(context.WithValue(req.Context(), httpapi.AccountIDKey{}, "42"))
	w := httptest.NewRecorder()
	s.startLegacyImport(w, req)
	if w.Code != 200 {
		t.Fatalf("start %d %s", w.Code, w.Body)
	}
	var result backupJobResult
	if err := json.Unmarshal(w.Body.Bytes(), &result); err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		s.backupJobMu.Lock()
		result = s.backupJob.snapshot()
		s.backupJobMu.Unlock()
		if result.State != "running" {
			break
		}
		time.Sleep(time.Millisecond)
	}
	if result.State != "completed" || result.Imported != 1 {
		t.Fatalf("job %+v", result)
	}
}

func TestStartLegacyImportRejectsSymlinkAndOutsideRoot(t *testing.T) {
	s := openTestZaloState(t)
	dir := t.TempDir()
	realFile := filepath.Join(dir, "real.json")
	if err := os.WriteFile(realFile, []byte(`[]`), 0600); err != nil {
		t.Fatal(err)
	}
	linkFile := filepath.Join(dir, "link.json")
	if err := os.Symlink(realFile, linkFile); err != nil {
		t.Skip("symlinks not supported")
	}
	for _, bad := range []string{linkFile, "/etc/passwd"} {
		payload, _ := json.Marshal(map[string]string{"path": bad, "confirmAccount": "42"})
		req := httptest.NewRequest("POST", "/", bytes.NewReader(payload))
		req = req.WithContext(context.WithValue(req.Context(), httpapi.AccountIDKey{}, "42"))
		w := httptest.NewRecorder()
		s.startLegacyImport(w, req)
		if w.Code != 400 {
			t.Fatalf("expected 400 for %q, got %d", bad, w.Code)
		}
	}
}
