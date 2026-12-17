package messenger

import (
	"bytes"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	messengermedia "messenger-native/backend/internal/providers/messenger/media"
	"testing"
)

// messengermedia.DetectImageDimensions feeds the media-send path (main.go: POST /v1/messages/media)
// the width/height stored on outbox/E2EE media payloads. Verify it decodes real
// image headers and degrades to 0x0 instead of failing the send.
func TestDetectImageDimensionsPNG(t *testing.T) {
	src := image.NewRGBA(image.Rect(0, 0, 7, 5))
	var buf bytes.Buffer
	if err := png.Encode(&buf, src); err != nil {
		t.Fatalf("png encode: %v", err)
	}
	w, h := messengermedia.DetectImageDimensions(buf.Bytes())
	if w != 7 || h != 5 {
		t.Fatalf("PNG dims = %dx%d, want 7x5", w, h)
	}
}

func TestDetectImageDimensionsJPEG(t *testing.T) {
	src := image.NewRGBA(image.Rect(0, 0, 33, 17))
	for x := 0; x < 33; x++ {
		for y := 0; y < 17; y++ {
			src.Set(x, y, color.RGBA{R: uint8(x), G: uint8(y), B: 128, A: 255})
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, src, &jpeg.Options{Quality: 75}); err != nil {
		t.Fatalf("jpeg encode: %v", err)
	}
	w, h := messengermedia.DetectImageDimensions(buf.Bytes())
	if w != 33 || h != 17 {
		t.Fatalf("JPEG dims = %dx%d, want 33x17", w, h)
	}
}

func TestDetectImageDimensionsDegrades(t *testing.T) {
	if w, h := messengermedia.DetectImageDimensions(nil); w != 0 || h != 0 {
		t.Fatalf("nil input = %dx%d, want 0x0", w, h)
	}
	if w, h := messengermedia.DetectImageDimensions([]byte("not an image at all")); w != 0 || h != 0 {
		t.Fatalf("garbage input = %dx%d, want 0x0", w, h)
	}
	// Truncated PNG header must not panic or return bogus dimensions.
	truncated := []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n', 0x00, 0x00}
	if w, h := messengermedia.DetectImageDimensions(truncated); w != 0 || h != 0 {
		t.Fatalf("truncated PNG = %dx%d, want 0x0", w, h)
	}
}
