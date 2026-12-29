package zalo

import (
	"bytes"
	"os"
	"testing"
	"time"

	"github.com/amrakk/zcago/model"
)

func BenchmarkQuickMedia(b *testing.B) {
	data := make([]byte, 4<<20)
	copy(data, "GIF89a")
	b.SetBytes(int64(len(data)))
	b.ReportAllocs()
	for b.Loop() {
		path, err := stageQuickImage(bytes.NewReader(data), maxZaloPhotoBytes)
		if err != nil {
			b.Fatal(err)
		}
		if err = os.Remove(path); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkSyncBurst(b *testing.B) {
	b.ReportAllocs()
	for b.Loop() {
		h := newHistorySync(b.Context(), nil)
		s := &state{history: h}
		for range 100 {
			s.triggerSync()
		}
		h.stop()
	}
}

func TestQuickImageLimit(t *testing.T) {
	data := []byte("GIF89a12345")
	for _, limit := range []int64{10, 11, 12} {
		path, err := stageQuickImage(bytes.NewReader(data), limit)
		if path != "" {
			defer os.Remove(path)
		}
		if limit < 11 {
			if err == nil || path != "" {
				t.Fatal("oversized image accepted")
			}
			continue
		}
		if err != nil {
			t.Fatal(err)
		}
		got, err := os.ReadFile(path)
		if err != nil || !bytes.Equal(data, got) {
			t.Fatal("incorrect image")
		}
	}
	if path, err := stageQuickImage(bytes.NewReader([]byte("text")), 20); err == nil {
		os.Remove(path)
		t.Fatal("accepted text")
	}
}

func TestHistoryStop(t *testing.T) {
	h := newHistorySync(t.Context(), nil)
	defer h.stop()
	req, ok := h.request(t.Context(), model.ThreadTypeUser)
	if !ok {
		t.Fatal("no request")
	}
	h.stop()
	select {
	case <-req.done:
		if _, ok := h.request(t.Context(), model.ThreadTypeGroup); ok {
			t.Fatal("stopped history accepted a new page")
		}
	case <-time.After(2 * time.Second):
		t.Fatal("pending request")
	}
}
