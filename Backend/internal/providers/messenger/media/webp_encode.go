package media

import (
	"bytes"
	"encoding/binary"
	"errors"
	"image"
	"image/draw"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"
	"math/bits"
)

// IsWebP reports whether data starts with a valid RIFF/WEBP signature.
func IsWebP(data []byte) bool {
	return len(data) >= 12 &&
		string(data[0:4]) == "RIFF" &&
		string(data[8:12]) == "WEBP"
}

// ConvertToStickerWebP converts PNG/JPEG/GIF image bytes to lossless RGBA WebP
// (RFC 9649 VP8L) while preserving transparency. If data is already WebP, it is
// returned as-is.
func ConvertToStickerWebP(data []byte) ([]byte, int64, int64, error) {
	if len(data) == 0 {
		return nil, 0, 0, errors.New("empty image payload")
	}
	if IsWebP(data) {
		w, h := DetectImageDimensions(data)
		return data, w, h, nil
	}
	cfg, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return nil, 0, 0, err
	}
	if cfg.Width <= 0 || cfg.Height <= 0 || cfg.Width > 2048 || cfg.Height > 2048 || int64(cfg.Width)*int64(cfg.Height) > 4_194_304 {
		return nil, 0, 0, errors.New("image dimensions out of sticker range")
	}
	img, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, 0, 0, err
	}
	bounds := img.Bounds()
	w, h := bounds.Dx(), bounds.Dy()
	if w <= 0 || h <= 0 || w > 16383 || h > 16383 {
		return nil, 0, 0, errors.New("image dimensions out of WebP range")
	}
	rgba := image.NewNRGBA(image.Rect(0, 0, w, h))
	draw.Draw(rgba, rgba.Bounds(), img, bounds.Min, draw.Src)

	encoded, err := encodeVP8LLosslessNRGBA(rgba)
	if err != nil {
		return nil, 0, 0, err
	}
	return encoded, int64(w), int64(h), nil
}

type bitWriter struct {
	buf   bytes.Buffer
	acc   uint64
	nbits uint
}

func (bw *bitWriter) writeBits(val uint64, n uint) {
	if n == 0 {
		return
	}
	mask := (uint64(1) << n) - 1
	bw.acc |= (val & mask) << bw.nbits
	bw.nbits += n
	for bw.nbits >= 8 {
		bw.buf.WriteByte(byte(bw.acc & 0xff))
		bw.acc >>= 8
		bw.nbits -= 8
	}
}

func (bw *bitWriter) flush() []byte {
	if bw.nbits > 0 {
		bw.buf.WriteByte(byte(bw.acc & 0xff))
		bw.acc = 0
		bw.nbits = 0
	}
	return bw.buf.Bytes()
}

// writeFlat8BitHuffmanTree writes a normal VP8L Huffman tree where symbols 0..255
// all have code length 8 and any trailing symbols (e.g. Green 256..279) have
// code length 0.
func writeFlat8BitHuffmanTree(bw *bitWriter, alphabetSize int) {
	// Normal code (not simple).
	bw.writeBits(0, 1)

	// Code length code order (RFC 9649 §3.5.2.1):
	// {17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}
	// Index 2 -> symbol 0 (code length 1, code bit 0)
	// Index 11 -> symbol 8 (code length 1, code bit 1)
	// We emit 12 code length code lengths (num_code_lengths = 12 => field = 8).
	bw.writeBits(12-4, 4)
	codeLengthCodeLengths := [12]uint64{0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 1}
	for _, cl := range codeLengthCodeLengths {
		bw.writeBits(cl, 3)
	}

	// use_max_symbol = 0 => read alphabetSize symbols.
	bw.writeBits(0, 1)
	for sym := 0; sym < alphabetSize; sym++ {
		if sym < 256 {
			// Symbol 8 in the code-length Huffman tree has code bit 1.
			bw.writeBits(1, 1)
		} else {
			// Symbol 0 in the code-length Huffman tree has code bit 0.
			bw.writeBits(0, 1)
		}
	}
}

// writeSingleSymbolTree writes a simple 1-symbol VP8L Huffman tree for symbol 0.
func writeSingleSymbolTree(bw *bitWriter) {
	bw.writeBits(1, 1) // is_simple_code = 1
	bw.writeBits(0, 1) // num_symbols - 1 = 0 (1 symbol)
	bw.writeBits(0, 1) // is_first_8bits = 0 (1-bit symbol)
	bw.writeBits(0, 1) // symbol = 0
}

func encodeVP8LLosslessNRGBA(img *image.NRGBA) ([]byte, error) {
	w := img.Bounds().Dx()
	h := img.Bounds().Dy()
	if w <= 0 || h <= 0 {
		return nil, errors.New("empty image")
	}

	var bw bitWriter
	// VP8L signature byte.
	bw.writeBits(0x2f, 8)
	// Width-1 (14 bits), Height-1 (14 bits), alpha_is_used (1 bit), version (3 bits).
	bw.writeBits(uint64(w-1), 14)
	bw.writeBits(uint64(h-1), 14)
	bw.writeBits(1, 1) // alpha_is_used
	bw.writeBits(0, 3) // version

	bw.writeBits(0, 1) // no transforms
	bw.writeBits(0, 1) // no color cache
	bw.writeBits(0, 1) // no meta Huffman codes

	// 5 Huffman trees: Green (280), Red (256), Blue (256), Alpha (256), Distance (40).
	writeFlat8BitHuffmanTree(&bw, 280)
	writeFlat8BitHuffmanTree(&bw, 256)
	writeFlat8BitHuffmanTree(&bw, 256)
	writeFlat8BitHuffmanTree(&bw, 256)
	writeSingleSymbolTree(&bw)

	// VP8L reads Huffman codes MSB-first within an LSB-first bitstream.
	var rev [256]uint64
	for i := 0; i < 256; i++ {
		rev[i] = uint64(bits.Reverse8(uint8(i)))
	}

	pix := img.Pix
	stride := img.Stride
	for y := 0; y < h; y++ {
		row := pix[y*stride : y*stride+w*4]
		for x := 0; x < w*4; x += 4 {
			r := row[x]
			g := row[x+1]
			b := row[x+2]
			a := row[x+3]
			bw.writeBits(rev[g], 8)
			bw.writeBits(rev[r], 8)
			bw.writeBits(rev[b], 8)
			bw.writeBits(rev[a], 8)
		}
	}

	vp8lPayload := bw.flush()
	pad := len(vp8lPayload) & 1
	riffPayloadSize := 4 /* "WEBP" */ + 8 /* chunk header */ + len(vp8lPayload) + pad

	var out bytes.Buffer
	out.Grow(8 + riffPayloadSize)
	out.WriteString("RIFF")
	_ = binary.Write(&out, binary.LittleEndian, uint32(riffPayloadSize))
	out.WriteString("WEBP")
	out.WriteString("VP8L")
	_ = binary.Write(&out, binary.LittleEndian, uint32(len(vp8lPayload)))
	out.Write(vp8lPayload)
	if pad != 0 {
		out.WriteByte(0)
	}
	return out.Bytes(), nil
}
