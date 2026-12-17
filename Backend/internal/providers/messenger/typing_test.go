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
