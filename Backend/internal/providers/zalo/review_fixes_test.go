package zalo

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

func openZaloTestDB(t *testing.T) *sql.DB {
	t.Helper()
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	db.SetMaxOpenConns(1)
	t.Cleanup(func() { _ = db.Close() })
	if err := initSchema(db); err != nil {
		t.Fatal(err)
	}
	return db
}

func TestSaveAnimatedStickerNoDeadlock(t *testing.T) {
	db := openZaloTestDB(t)
	s := &state{db: db, ctx: context.Background()}
	msg := model.NewUserMessage("42", model.TMessage{
		MsgID:   "777001",
		UIDFrom: "99",
		IDTo:    "42",
		DName:   "Alice",
		TS:      "1700000000000",
		MsgType: "chat.sticker",
		Content: model.Content{
			Other: map[string]any{
				"id":          float64(555123),
				"catId":       float64(10),
				"type":        float64(7),
				"stickerUrl":  "https://zalo-api.zadn.vn/api/emoticon/sticker/webpc?eid=555123",
				"spriteUrl":   "https://zalo-api.zadn.vn/api/emoticon/sprite?eid=555123",
				"totalFrames": float64(12),
				"duration":    float64(1000),
			},
		},
	})
	done := make(chan error, 1)
	go func() {
		_, err := s.saveMessage("42", msg, false, false)
		done <- err
	}()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("saveMessage animated sticker failed: %v", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("saveMessage deadlocked while caching animated sticker inside open transaction")
	}
}

func TestMessagesStickerEnrichNoDeadlock(t *testing.T) {
	db := openZaloTestDB(t)
	s := &state{db: db, ctx: context.Background()}
	if _, err := db.Exec(`INSERT INTO zalo_sticker_cache(id,cate_id,sticker_type,static_url,sprite_url,total_frames,duration_ms,updated_at)
		VALUES(888111, 20, 7, 'https://zalo-api.zadn.vn/s.webp', 'https://zalo-api.zadn.vn/sp.png', 8, 900, 1700000000000)`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled)
		VALUES('42', 'u-99', 'm1', '99', 'Alice', '[Sticker]', 1700000000000, 0, 0)`); err != nil {
		t.Fatal(err)
	}
	meta, _ := json.Marshal(model.TGroupMessage{TMessage: model.TMessage{
		MsgType: "chat.sticker",
		Content: model.Content{Other: map[string]any{"id": float64(888111), "catId": float64(20)}},
	}})
	if _, err := db.Exec(`INSERT INTO zalo_message_meta(account,thread,message,data) VALUES('42', 'u-99', 'm1', ?)`, string(meta)); err != nil {
		t.Fatal(err)
	}

	mux := http.NewServeMux()
	s.routes(mux)
	req := httptest.NewRequest(http.MethodGet, "/v1/zalo/messages/u-99", nil)
	req = req.WithContext(context.WithValue(req.Context(), httpapi.AccountIDKey{}, "42"))
	ctx, cancel := context.WithTimeout(req.Context(), 2*time.Second)
	defer cancel()
	req = req.WithContext(ctx)

	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /v1/zalo/messages/u-99 status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var resp struct {
		Messages []message `json:"messages"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if len(resp.Messages) != 1 || len(resp.Messages[0].Attachments) != 1 || resp.Messages[0].Attachments[0].TotalFrames != 8 {
		t.Fatalf("unexpected enriched sticker message: %+v", resp.Messages)
	}
}

func TestReconcileGroupThreadMovesFTSAndPrefs(t *testing.T) {
	db := openZaloTestDB(t)
	s := &state{db: db, ctx: context.Background()}
	stmts := []string{
		`INSERT INTO zalo_threads(account,id,title,avatar,snippet,updated,unread,is_group) VALUES('42','u-123','Old','','hello',100,0,0)`,
		`INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES('42','u-123','m1','99','Alice','hello',100,0,0)`,
		`INSERT INTO zalo_messages_fts(account,thread,id,body) VALUES('42','u-123','m1','hello')`,
		`INSERT INTO zalo_thread_prefs(account,id,category,priority,wallpaper_json,hidden_local,draft) VALUES('42','u-123','work',2,'',1,'draft text')`,
		`INSERT INTO zalo_flags(account,id,muted,pinned) VALUES('42','u-123',1,1)`,
	}
	for _, stmt := range stmts {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}
	s.reconcileGroupThread(context.Background(), "42", "123")
	var ftsThread, draft string
	if err := db.QueryRow(`SELECT thread FROM zalo_messages_fts WHERE account='42' AND id='m1'`).Scan(&ftsThread); err != nil || ftsThread != "g-123" {
		t.Fatalf("expected FTS thread g-123, got %q (err=%v)", ftsThread, err)
	}
	if err := db.QueryRow(`SELECT draft FROM zalo_thread_prefs WHERE account='42' AND id='g-123'`).Scan(&draft); err != nil || draft != "draft text" {
		t.Fatalf("expected migrated draft, got %q (err=%v)", draft, err)
	}
	var muted, pinned int
	if err := db.QueryRow(`SELECT muted,pinned FROM zalo_flags WHERE account='42' AND id='g-123'`).Scan(&muted, &pinned); err != nil || muted != 1 || pinned != 1 {
		t.Fatalf("expected migrated flags (1,1), got (%d,%d) err=%v", muted, pinned, err)
	}
}
