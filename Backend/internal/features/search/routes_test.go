package search

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

type fakeStore struct {
	query    string
	threadID string
	limit    int
	err      error
}

func (f *fakeStore) SearchThreads(_ context.Context, query string) ([]map[string]any, error) {
	f.query = query
	return []map[string]any{{"threadID": "1", "title": "Alice", "snippet": ""}}, f.err
}

func (f *fakeStore) SearchMessagesInThread(_ context.Context, threadID, query string, limit int) ([]map[string]any, error) {
	f.threadID = threadID
	f.query = query
	f.limit = limit
	return []map[string]any{{"id": "m1", "threadID": threadID, "body": "hello Alice"}}, f.err
}

func TestSearchWithProviderIndependentStore(t *testing.T) {
	store := &fakeStore{}
	mux := http.NewServeMux()
	Register(mux, store)
	w := httptest.NewRecorder()
	mux.ServeHTTP(w, httptest.NewRequest("GET", "/v1/search/threads?q=Alice", nil))
	if w.Code != 200 || store.query != "Alice" || !strings.Contains(w.Body.String(), `"threadID":"1"`) {
		t.Fatalf("%d %s", w.Code, w.Body)
	}

	w2 := httptest.NewRecorder()
	mux.ServeHTTP(w2, httptest.NewRequest("GET", "/v1/threads/42/messages/search?q=hello&limit=25", nil))
	if w2.Code != 200 || store.threadID != "42" || store.query != "hello" || store.limit != 25 || !strings.Contains(w2.Body.String(), `"id":"m1"`) {
		t.Fatalf("%d %s", w2.Code, w2.Body.String())
	}
}
