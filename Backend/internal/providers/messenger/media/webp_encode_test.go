package media

import (
	"bytes"
	"encoding/binary"
	"image"
	"image/color"
	"image/png"
	"testing"
)

func TestConvertToStickerWebPFromPNG(t *testing.T) {
	img := image.NewNRGBA(image.Rect(0, 0, 4, 4))
	img.SetNRGBA(0, 0, color.NRGBA{R: 255, G: 0, B: 0, A: 255})
	img.SetNRGBA(1, 0, color.NRGBA{R: 0, G: 255, B: 0, A: 128})
	img.SetNRGBA(2, 0, color.NRGBA{R: 0, G: 0, B: 255, A: 0})
	img.SetNRGBA(3, 3, color.NRGBA{R: 255, G: 255, B: 255, A: 255})

	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatalf("png.Encode: %v", err)
	}

	webp, w, h, err := ConvertToStickerWebP(buf.Bytes())
	if err != nil {
		t.Fatalf("ConvertToStickerWebP: %v", err)
	}
	if w != 4 || h != 4 {
		t.Fatalf("expected 4x4, got %dx%d", w, h)
	}
	if !IsWebP(webp) {
		t.Fatalf("output is not a WebP header")
	}
	if string(webp[12:16]) != "VP8L" {
		t.Fatalf("expected VP8L chunk, got %q", string(webp[12:16]))
	}
	riffSize := binary.LittleEndian.Uint32(webp[4:8])
	if int(riffSize)+8 != len(webp) {
		t.Fatalf("RIFF size mismatch: header=%d total=%d", riffSize, len(webp))
	}
	if webp[20] != 0x2f {
		t.Fatalf("expected VP8L signature 0x2f, got 0x%02x", webp[20])
	}
}
