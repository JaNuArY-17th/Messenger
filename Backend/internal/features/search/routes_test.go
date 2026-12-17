package search

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

type fakeStore struct {
	query string
	err   error
}

func (f *fakeStore) SearchThreads(_ context.Context, query string) ([]map[string]any, error) {
	f.query = query
	return []map[string]any{{"threadID": "1", "title": "Alice", "snippet": ""}}, f.err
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
}
