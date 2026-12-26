package messenger

import (
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	_ "modernc.org/sqlite"
)

func TestTypingRouteReturnsOnlyUnexpiredRemoteIndicators(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if _, err := db.Exec(`CREATE TABLE typing_indicators (thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, expires_at INTEGER NOT NULL, PRIMARY KEY(thread_id, sender_id)); INSERT INTO typing_indicators VALUES ('thread-active', 'user-1', ?), ('thread-expired', 'user-2', ?);`, time.Now().Add(time.Minute).UnixMilli(), time.Now().Add(-time.Second).UnixMilli()); err != nil {
		t.Fatal(err)
	}

	mux := http.NewServeMux()
	registerTypingRoute(mux, db)
	for _, test := range []struct {
		threadID string
		want     bool
	}{
		{threadID: "thread-active", want: true},
		{threadID: "thread-expired", want: false},
		{threadID: "thread-unknown", want: false},
	} {
		t.Run(test.threadID, func(t *testing.T) {
			request := httptest.NewRequest(http.MethodGet, "/v1/threads/"+test.threadID+"/typing", nil)
			recorder := httptest.NewRecorder()
			mux.ServeHTTP(recorder, request)
			if recorder.Code != http.StatusOK {
				t.Fatalf("status = %d, want 200: %s", recorder.Code, recorder.Body.String())
			}
			var response struct {
				IsTyping bool `json:"isTyping"`
			}
			if err := json.Unmarshal(recorder.Body.Bytes(), &response); err != nil {
				t.Fatal(err)
			}
			if response.IsTyping != test.want {
				t.Fatalf("isTyping = %t, want %t", response.IsTyping, test.want)
			}
		})
	}
}

func TestTypingRouteReturnsResolvedSendersAndFiltersExpired(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	now := time.Now().UnixMilli()
	for _, stmt := range []string{
		`CREATE TABLE typing_indicators (thread_id TEXT NOT NULL, sender_id TEXT NOT NULL, expires_at INTEGER NOT NULL, PRIMARY KEY(thread_id, sender_id))`,
		`CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '')`,
		`CREATE TABLE thread_participants (thread_id TEXT NOT NULL, contact_id TEXT NOT NULL, nickname TEXT NOT NULL DEFAULT '', PRIMARY KEY(thread_id, contact_id))`,
		`INSERT INTO contacts VALUES ('u1', 'Alice Full', 'https://cdn.example/alice.jpg'), ('u2', 'Bob', 'https://cdn.example/bob.jpg')`,
		`INSERT INTO thread_participants VALUES ('g1', 'u1', 'Ali')`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := db.Exec(`INSERT INTO typing_indicators VALUES
		('g1', 'u1', ?),
		('g1', 'u2', ?),
		('g1', 'u3', ?),
		('g1', 'u_expired', ?)`,
		now+60_000, now+30_000, now+10_000, now-1_000,
	); err != nil {
		t.Fatal(err)
	}

	mux := http.NewServeMux()
	registerTypingRoute(mux, db)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/v1/threads/g1/typing", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d: %s", rec.Code, rec.Body.String())
	}
	var resp struct {
		IsTyping bool `json:"isTyping"`
		Senders  []struct {
			ID        string `json:"id"`
			Name      string `json:"name"`
			AvatarURL string `json:"avatarURL"`
		} `json:"senders"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if !resp.IsTyping || len(resp.Senders) != 3 {
		t.Fatalf("unexpected response: %+v", resp)
	}
	if resp.Senders[0].ID != "u1" || resp.Senders[0].Name != "Ali" || resp.Senders[0].AvatarURL != "https://cdn.example/alice.jpg" {
		t.Fatalf("sender[0] = %+v, want nickname Ali + avatar", resp.Senders[0])
	}
	if resp.Senders[1].ID != "u2" || resp.Senders[1].Name != "Bob" || resp.Senders[1].AvatarURL != "https://cdn.example/bob.jpg" {
		t.Fatalf("sender[1] = %+v, want Bob + avatar", resp.Senders[1])
	}
	if resp.Senders[2].ID != "u3" || resp.Senders[2].Name != "u3" || resp.Senders[2].AvatarURL != "" {
		t.Fatalf("sender[2] = %+v, want raw fallback u3", resp.Senders[2])
	}
}
