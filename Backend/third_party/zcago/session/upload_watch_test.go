package session

import (
	"context"
	"errors"
	"github.com/amrakk/zcago/model"
	"testing"
	"time"
)

func TestUploadWatch(t *testing.T) {
	c := NewCallbacksMap()
	w := c.WatchUploads()
	c.Deliver(model.NewUploadAttachment("other", "other"))
	c.Deliver(model.NewUploadAttachment("1", "first"))
	c.Deliver(model.NewUploadAttachment("1", "duplicate"))
	got, err := w.Wait(t.Context(), "1")
	if err != nil || got.FileURL != "first" {
		t.Fatalf("early event: %v %v", got, err)
	}
	for _, mode := range []string{"cancel", "timeout", "close", "success"} {
		w := c.WatchUploads()
		ctx, cancel := context.WithTimeout(t.Context(), time.Second)
		if mode == "timeout" {
			cancel()
			ctx, cancel = context.WithTimeout(t.Context(), time.Millisecond)
		}
		go func() {
			switch mode {
			case "cancel":
				cancel()
			case "close":
				c.Close()
			case "success":
				c.Deliver(model.NewUploadAttachment("2", "url"))
			}
		}()
		got, err := w.Wait(ctx, "2")
		cancel()
		if mode == "success" {
			if err != nil || got.FileURL != "url" {
				t.Fatal(err)
			}
		} else if mode == "timeout" {
			if !errors.Is(err, context.DeadlineExceeded) {
				t.Fatal(err)
			}
		} else if !errors.Is(err, context.Canceled) {
			t.Fatal(err)
		}
		w.Close()
		if len(c.watches) != 0 {
			t.Fatal("leaked upload watch")
		}
	}
}
