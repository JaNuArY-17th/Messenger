package messenger

import (
	"bytes"
	"context"
	"image"
	"image/png"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/whatsmeow"
)

func TestMediaTransportMetadata(t *testing.T) {
	for _, tc := range []struct {
		w, h   int64
		tw, th uint32
	}{
		{1920, 1080, 400, 225}, {1080, 1920, 225, 400},
		{1, 100000, 1, 400}, {0, 0, 400, 400}, {32, 24, 32, 24},
	} {
		upload := whatsmeow.UploadResponse{DirectPath: "/path", MediaKey: []byte{1}, FileSHA256: []byte{2}, FileEncSHA256: []byte{3}, FileLength: 10, ObjectID: "object"}
		tr := makeMediaTransport(upload, "image/png", tc.w, tc.h)
		thumb := tr.GetAncillary().GetThumbnail()
		if thumb.GetThumbnailWidth() != tc.tw || thumb.GetThumbnailHeight() != tc.th ||
			tr.GetIntegral().GetMediaKeyTimestamp() <= 0 || tr.GetIntegral().GetDirectPath() != "/path" ||
			!bytes.Equal(tr.GetIntegral().GetMediaKey(), upload.MediaKey) ||
			tr.GetAncillary().GetFileLength() != 10 || tr.GetAncillary().GetMimetype() != "image/png" {
			t.Fatalf("invalid transport for %dx%d: %v", tc.w, tc.h, tr)
		}
	}
}

func TestTrimPNGMediaTrailer(t *testing.T) {
	var buf bytes.Buffer
	if err := png.Encode(&buf, image.NewRGBA(image.Rect(0, 0, 4, 3))); err != nil {
		t.Fatal(err)
	}
	pngBytes := buf.Bytes()
	withTrailer := append(append([]byte(nil), pngBytes...), []byte("extra clipboard data")...)
	if got := trimPNGMediaTrailer(withTrailer); !bytes.Equal(got, pngBytes) {
		t.Fatal("PNG trailer retained")
	}
	for _, input := range [][]byte{nil, []byte("not png"), pngBytes[:12]} {
		if got := trimPNGMediaTrailer(input); !bytes.Equal(got, input) {
			t.Fatal("malformed input changed")
		}
	}
}

func TestMediaRoutingRejectsUnavailableEncryptedThreads(t *testing.T) {
	db := newThreadMessagesTestDB(t)
	if _, err := db.Exec(`INSERT INTO threads(id,title,is_e2ee,is_group) VALUES ('42','Encrypted',1,1),('43','Hybrid',0,0);
		INSERT INTO hybrid_thread_mappings(fb_thread_key,wa_thread_jid,updated_at) VALUES ('99','43',1)`); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"42", "43"} {
		group, encrypted, err := loadThreadRoutingFlags(context.Background(), db, id)
		if err != nil || !encrypted || group != (id == "42") {
			t.Fatalf("%s: %v %v %v", id, group, encrypted, err)
		}
	}
	state := &messengerRuntime{db: db, userID: 7, status: "connected"}
	mux := http.NewServeMux()
	registerMediaSendRoute(mux, state, db)
	for _, id := range []string{"42", "43", "999"} {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest("POST", "/v1/messages/media",
			strings.NewReader(`{"clientRequestID":"r","threadID":"`+id+`","stagingPath":"/unused","filename":"a.png","mimeType":"image/png"}`)))
		if rec.Code != http.StatusServiceUnavailable && !(id == "999" && rec.Code == http.StatusBadRequest) {
			t.Fatalf("%s: %d %s", id, rec.Code, rec.Body.String())
		}
	}
}

func TestMediaPersistenceRequiresMatchingConfirmation(t *testing.T) {
	db := newThreadMessagesTestDB(t)
	id := (&methods.MetaMessageID{ChatType: 'c', Time: time.Now(), TxnID: 42}).String()
	response := &table.LSTable{LSReplaceOptimsiticMessage: []*table.LSReplaceOptimsiticMessage{
		{OfflineThreadingId: "99", MessageId: id},
	}}
	persist := func() (string, error) {
		return ensureSentLightspeedMediaPersisted(context.Background(), db, nil, response, "t1", 7, 42, "123", "a.png", "image/png", "image", []byte{1}, 4, 3)
	}
	if _, err := persist(); err == nil {
		t.Fatal("unrelated confirmation accepted")
	}
	response.LSReplaceOptimsiticMessage[0].OfflineThreadingId = strconv.Itoa(42)
	if got, err := persist(); err != nil || got != id {
		t.Fatalf("confirmed: %s %v", got, err)
	}
	var count int
	if err := db.QueryRow(`SELECT COUNT(*) FROM message_attachments WHERE message_id=?`, id).Scan(&count); err != nil || count != 1 {
		t.Fatalf("attachment count %d: %v", count, err)
	}
}
