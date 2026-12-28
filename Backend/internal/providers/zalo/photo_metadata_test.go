package zalo

import (
	"bytes"
	"image"
	"image/png"
	"os"
	"testing"
)

func photoMetadataFixture(t testing.TB) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := png.Encode(&buf, image.NewRGBA(image.Rect(0, 0, 41, 23))); err != nil {
		t.Fatal(err)
	}
	data := make([]byte, 4<<20)
	copy(data, buf.Bytes())
	return data
}

func BenchmarkQuickImageMetadata(b *testing.B) {
	data := photoMetadataFixture(b)
	b.ReportAllocs()
	for b.Loop() {
		path, err := stageQuickImage(bytes.NewReader(data), maxZaloPhotoBytes)
		if err != nil {
			b.Fatal(err)
		}
		meta, err := zaloImageMetadata(path)
		if e := os.Remove(path); e != nil {
			b.Fatal(e)
		}
		if err != nil || meta.Width != 41 || meta.Height != 23 || meta.Size != int64(len(data)) {
			b.Fatalf("metadata=%v err=%v", meta, err)
		}
	}
}

func TestStagedPhotoMetadata(t *testing.T) {
	data := photoMetadataFixture(t)
	path, err := stageQuickImage(bytes.NewReader(data), maxZaloPhotoBytes)
	if err != nil {
		t.Fatal(err)
	}
	defer os.Remove(path)
	meta, err := zaloImageMetadata(path)
	if err != nil || meta.Width != 41 || meta.Height != 23 || meta.Size != int64(len(data)) {
		t.Fatalf("metadata=%v err=%v", meta, err)
	}
	if err := os.Truncate(path, 2); err != nil {
		t.Fatal(err)
	}
	if w, h := photoDimensions(path); w != 800 || h != 600 {
		t.Fatalf("fallback=%dx%d", w, h)
	}
	if _, err := downloadStagedPhoto(t.Context(), "https://not-a-cdn.invalid/photo"); err == nil {
		t.Fatal("accepted invalid CDN")
	}
}

func TestPhotoUploadRoute(t *testing.T) {
	for _, c := range []struct {
		path string
		file bool
	}{{"a.Gif", true}, {"a.BMP", true}, {"a.png", false}, {"a.jpeg", false}, {"a.webp", false}} {
		if requiresFileUpload(c.path) != c.file {
			t.Errorf("wrong route for %s", c.path)
		}
	}
}
