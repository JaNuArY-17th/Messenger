package api

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime"
	"mime/multipart"
	"runtime"
	"strings"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	"github.com/amrakk/zcago/config"
	"github.com/amrakk/zcago/internal/httpx"
	"github.com/amrakk/zcago/model"
	"github.com/amrakk/zcago/session"
)

type uploadSession struct {
	session.Context
	callbacks *session.CallbacksMap
}

func (s uploadSession) UploadCallback() *session.CallbacksMap { return s.callbacks }

func uploadFixture(kind model.FileType) fileAttachmentData {
	w, h := 3, 7
	return fileAttachmentData{FileType: kind, Reader: strings.NewReader("abc"), FileData: fileData{FileName: "abc", TotalSize: 3, Width: &w, Height: &h}, Params: attachmentParams{ChunkID: 1, TotalChunk: 1, TotalSize: 3}}
}
func TestUploadResponses(t *testing.T) {
	sc := uploadSession{callbacks: session.NewCallbacksMap()}
	for _, tc := range []struct {
		kind model.FileType
		raw  string
		ok   bool
	}{
		{model.FileTypeImage, `{"fileId":"8"}`, false},
		{model.FileTypeImage, `{"photoId":"8"}`, false},
		{model.FileTypeImage, `{"photoId":9007199254740993,"normalUrl":"normal"}`, true},
		{model.FileTypeOther, `{"photoId":"8"}`, false},
		{model.FileTypeOther, `{"fileId":"-1"}`, false},
		{model.FileTypeOther, `{"fileId":"42"}`, true},
	} {
		result, err := uploadOne(t.Context(), sc, uploadFixture(tc.kind), 3, func(context.Context, attachmentParams, *httpx.FormData) (rawResponse, error) {
			var data rawResponse
			err := json.Unmarshal([]byte(tc.raw), &data)
			sc.callbacks.Deliver(model.NewUploadAttachment("42", "file"))
			return data, err
		})
		if (err == nil) != tc.ok {
			t.Fatalf("%s err=%v", tc.raw, err)
		}
		if !tc.ok {
			continue
		}
		if tc.kind == model.FileTypeImage {
			if result.Image == nil || result.Image.PhotoID != "9007199254740993" || result.Image.HDURL != "normal" || result.Image.ThumbURL != "normal" {
				t.Fatal("incorrect photo response")
			}
		} else if result.File == nil || result.File.FileURL != "file" || result.File.Checksum != "900150983cd24fb0d6963f7d28e17f72" {
			t.Fatal("incorrect file result")
		}
	}
}

func TestUploadConfirmationDeadline(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		sc := uploadSession{callbacks: session.NewCallbacksMap()}
		start := time.Now()
		_, err := uploadOne(t.Context(), sc, uploadFixture(model.FileTypeOther), 3, func(context.Context, attachmentParams, *httpx.FormData) (rawResponse, error) {
			id := "123"
			return rawResponse{FileID: &id}, nil
		})
		if !errors.Is(err, context.DeadlineExceeded) || time.Since(start) != config.DefaultUploadCallbackTTL {
			t.Fatalf("timeout: %v %v", err, time.Since(start))
		}
	})
}
func TestStreamUploadChunks(t *testing.T) {
	data := []byte("abcdefghijklmn")
	params := attachmentParams{FileName: "sample", ChunkID: 1, TotalChunk: 4, TotalSize: int64(len(data))}
	var chunks [4][]byte
	var active, maxActive atomic.Int32
	send := func(ctx context.Context, p attachmentParams, form *httpx.FormData) (rawResponse, error) {
		n := active.Add(1)
		defer active.Add(-1)
		for old := maxActive.Load(); n > old && !maxActive.CompareAndSwap(old, n); old = maxActive.Load() {
		}
		_, fields, err := mime.ParseMediaType(form.Header.Get("Content-Type"))
		if err != nil {
			return rawResponse{}, err
		}
		part, err := multipart.NewReader(form.Body, fields["boundary"]).NextPart()
		if err != nil {
			return rawResponse{}, err
		}
		if part.FileName() != p.FileName || part.FormName() != "chunkContent" {
			return rawResponse{}, errors.New("bad form")
		}
		chunks[p.ChunkID-1], err = io.ReadAll(part)
		return rawResponse{}, err
	}
	if _, err := streamChunks(t.Context(), bytes.NewReader(data), params, 4, send); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(bytes.Join(chunks[:], nil), data) || maxActive.Load() > 2 {
		t.Fatalf("chunks=%q concurrency=%d", chunks, maxActive.Load())
	}
	if _, err := streamChunks(t.Context(), bytes.NewReader(data[:13]), params, 4, send); !errors.Is(err, io.ErrUnexpectedEOF) {
		t.Fatal(err)
	}
	if _, err := streamChunks(t.Context(), bytes.NewReader(append(data, 'x')), params, 4, send); err == nil {
		t.Fatal("oversized source was silently truncated")
	}
	bad := params
	bad.TotalChunk--
	if _, err := streamChunks(t.Context(), bytes.NewReader(data), bad, 4, send); err == nil {
		t.Fatal("inconsistent chunk count was accepted")
	}
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	_, err := streamChunks(ctx, bytes.NewReader(data), params, 4, func(ctx context.Context, _ attachmentParams, _ *httpx.FormData) (rawResponse, error) {
		cancel()
		<-ctx.Done()
		return rawResponse{}, ctx.Err()
	})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("unexpected cancellation: %v", err)
	}
}

type zeroReader struct{}

func (zeroReader) Read(buf []byte) (int, error) { clear(buf); return len(buf), nil }

// Separate runs allow measuring peak RSS without retaining a source fixture.
func BenchmarkUploadBuffering(b *testing.B) {
	const total = 32 << 20
	const size = 512 << 10
	for _, mode := range []string{"buffered", "stream"} {
		b.Run(mode, func(b *testing.B) {
			b.ReportAllocs()
			for b.Loop() {
				src := io.LimitReader(zeroReader{}, total)
				if mode == "buffered" {
					forms, err := httpx.BuildFormData("chunkContent", src, httpx.WithChunkSize(size), httpx.WithContentType("application/octet-stream"), httpx.WithFileName("file"))
					if err != nil || len(forms) != total/size {
						b.Fatalf("forms %d %v", len(forms), err)
					}
					runtime.KeepAlive(forms)
				} else {
					var count atomic.Int32
					_, err := streamChunks(b.Context(), src, attachmentParams{FileName: "file", ChunkID: 1, TotalChunk: total / size, TotalSize: total}, size, func(_ context.Context, _ attachmentParams, f *httpx.FormData) (rawResponse, error) {
						if f.Body.Len() < size {
							return rawResponse{}, fmt.Errorf("short form")
						}
						count.Add(1)
						return rawResponse{}, nil
					})
					if err != nil || count.Load() != total/size {
						b.Fatal(err, count.Load())
					}
				}
			}
		})
	}
}
