package messenger

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestSetThreadEmojiSendsTaskAndUpdatesOnlyTarget(t *testing.T) {
	state, db := newThreadMgmtTestState(t)
	if _, err := db.Exec(`ALTER TABLE threads ADD COLUMN custom_emoji TEXT NOT NULL DEFAULT '';
		ALTER TABLE threads ADD COLUMN custom_emoji_image_url TEXT NOT NULL DEFAULT '';
		INSERT INTO threads(id,custom_emoji,custom_emoji_image_url) VALUES ('42','👍','old'),('43','❤️','other')`); err != nil {
		t.Fatal(err)
	}
	executor := &captureThreadMgmtExecutor{}
	state.threadMgmtTaskExecutor = executor
	mux := http.NewServeMux()
	registerSetThreadEmojiRoute(mux, state)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest("PUT", "/v1/threads/42/emoji", strings.NewReader(`{"emoji":"🍄"}`)))
	if rec.Code != http.StatusOK {
		t.Fatalf("status=%d body=%s", rec.Code, rec.Body.String())
	}
	if len(executor.tasks) != 1 {
		t.Fatalf("tasks=%v", executor.tasks)
	}
	task, ok := executor.tasks[0].(*setThreadEmojiTask)
	if !ok || task.ThreadKey != "42" || task.CustomEmoji != "🍄" || task.SyncGroup != 1 || task.GetLabel() != "53" {
		t.Fatalf("task=%+v", task)
	}
	payload, queue := task.Create()
	data, err := json.Marshal(payload)
	if err != nil || queue != "thread_custom_emoji" || string(data) != `{"thread_key":"42","custom_emoji":"🍄","sync_group":1}` {
		t.Fatalf("payload=%s queue=%s err=%v", data, queue, err)
	}
	for _, tc := range []struct{ id, emoji, image string }{{"42", "🍄", ""}, {"43", "❤️", "other"}} {
		var emoji, image string
		if err := db.QueryRow("SELECT custom_emoji,custom_emoji_image_url FROM threads WHERE id=?", tc.id).Scan(&emoji, &image); err != nil {
			t.Fatal(err)
		}
		if emoji != tc.emoji || image != tc.image {
			t.Fatalf("%s: %q %q", tc.id, emoji, image)
		}
	}
}

func TestSetThreadEmojiRejectsInvalidAndFailedRequests(t *testing.T) {
	state, db := newThreadMgmtTestState(t)
	if _, err := db.Exec(`ALTER TABLE threads ADD COLUMN custom_emoji TEXT NOT NULL DEFAULT '';
		ALTER TABLE threads ADD COLUMN custom_emoji_image_url TEXT NOT NULL DEFAULT '';
		INSERT INTO threads(id,custom_emoji) VALUES ('42','👍')`); err != nil {
		t.Fatal(err)
	}
	executor := &captureThreadMgmtExecutor{}
	state.threadMgmtTaskExecutor = executor
	mux := http.NewServeMux()
	registerSetThreadEmojiRoute(mux, state)
	for _, tc := range []struct {
		path, body string
		status     int
	}{
		{"/v1/threads/42/emoji", `{"emoji":"hello"}`, 400},
		{"/v1/threads/42/emoji", `{"emoji":""}`, 400},
		{"/v1/threads/99/emoji", `{"emoji":"🔥"}`, 404},
	} {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest("PUT", tc.path, strings.NewReader(tc.body)))
		if rec.Code != tc.status {
			t.Fatalf("%s: %d", tc.body, rec.Code)
		}
	}
	executor.err = context.DeadlineExceeded
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest("PUT", "/v1/threads/42/emoji", strings.NewReader(`{"emoji":"🔥"}`)))
	if rec.Code != http.StatusBadGateway {
		t.Fatalf("status=%d", rec.Code)
	}
	var emoji string
	if err := db.QueryRow("SELECT custom_emoji FROM threads WHERE id='42'").Scan(&emoji); err != nil || emoji != "👍" {
		t.Fatalf("emoji=%q err=%v", emoji, err)
	}
}
