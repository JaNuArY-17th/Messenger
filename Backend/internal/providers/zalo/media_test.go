package zalo

import (
	"encoding/json"
	"testing"

	"github.com/amrakk/zcago/model"
)

func TestZaloPhotoURLs(t *testing.T) {
	for _, tc := range []struct{ name, content, full, preview string }{
		{"object", `{"title":"photo","hdUrl":"https://a.zadn.vn/full","thumb":"https://a.zadn.vn/thumb"}`, "https://a.zadn.vn/full", "https://a.zadn.vn/thumb"},
		{"encoded", `"{\"url\":\"https://a.zalo.vn/full\",\"thumbUrl\":\"https://a.zadn.vn/thumb\"}"`, "https://a.zalo.vn/full", "https://a.zadn.vn/thumb"},
		{"nested", `{"params":"{\"normalUrl\":\"https://a.zadn.vn/full\"}"}`, "https://a.zadn.vn/full", ""},
		{"thumb only", `{"hdUrl":"https://evil.example/full","thumb":"https://a.zadn.vn/thumb"}`, "https://a.zadn.vn/thumb", ""},
		{"untrusted", `{"url":"http://a.zadn.vn/full","thumb":"https://zadn.vn.evil.example/x"}`, "", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var c model.Content
			if err := json.Unmarshal([]byte(tc.content), &c); err != nil {
				t.Fatal(err)
			}
			full, preview := zaloMediaURLs(c)
			if full != tc.full || preview != tc.preview {
				t.Fatalf("got %q %q", full, preview)
			}
			d := model.TMessage{MsgID: "1", UIDFrom: "7", IDTo: "42", TS: "1700000000000", MsgType: "chat.photo", Content: c}
			for _, group := range []bool{false, true} {
				var m model.Message = model.NewUserMessage("42", d)
				if group {
					d.IDTo = "99"
					m = model.NewGroupMessage("42", model.TGroupMessage{TMessage: d})
				}
				_, mapped, ok := mapMessage(m, group, "42")
				if !ok {
					t.Fatal("mapping failed")
				}
				if tc.full != "" && (len(mapped.Attachments) != 1 || mapped.Attachments[0].URL != tc.full || mapped.Attachments[0].PreviewURL != tc.preview || mapped.Body != "") {
					t.Fatalf("bad attachment: %+v", mapped)
				}
				if tc.full == "" && (len(mapped.Attachments) != 0 || mapped.Body != "[Photo]") {
					t.Fatalf("bad placeholder: %+v", mapped)
				}
			}
		})
	}
}

func TestRepairStoredMediaIsScopedAndIdempotent(t *testing.T) {
	s := testState(t)
	for _, account := range []string{"42", "43"} {
		d := model.TMessage{MsgID: "1", UIDFrom: "7", IDTo: account, TS: "1700000000000", MsgType: "chat.photo"}
		if err := json.Unmarshal([]byte(`{"title":"photo","hdUrl":"https://a.zadn.vn/full","thumb":"https://a.zadn.vn/thumb"}`), &d.Content); err != nil {
			t.Fatal(err)
		}
		raw, err := json.Marshal(d)
		if err != nil {
			t.Fatal(err)
		}
		if _, err = s.db.Exec("INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing) VALUES(?,?,?,?,?,?,?,?)", account, "u-7", "1", "7", "name", "photo", 1700000000000, false); err != nil {
			t.Fatal(err)
		}
		if _, err = s.db.Exec("INSERT INTO zalo_message_meta VALUES(?,?,?,?)", account, "u-7", "1", string(raw)); err != nil {
			t.Fatal(err)
		}
	}
	s.repairStoredMedia(t.Context(), "42")
	s.repairStoredMedia(t.Context(), "42")
	var count int
	if err := s.db.QueryRow("SELECT count(*) FROM zalo_message_media WHERE account='42'").Scan(&count); err != nil || count != 1 {
		t.Fatalf("count=%d err=%v", count, err)
	}
	if err := s.db.QueryRow("SELECT count(*) FROM zalo_message_media WHERE account='43'").Scan(&count); err != nil || count != 0 {
		t.Fatalf("count=%d err=%v", count, err)
	}
	var body string
	if err := s.db.QueryRow("SELECT body FROM zalo_messages WHERE account='42'").Scan(&body); err != nil || body != "" {
		t.Fatalf("body=%q err=%v", body, err)
	}
}

func TestSharedFileMetadata(t *testing.T) {
	for _, tc := range []struct{ kind, raw, want string }{
		{"share.file", `{"title":"notes.pdf","href":"https://a.zadn.vn/notes","params":"{\"fileSize\":\"42\"}"}`, "https://a.zadn.vn/notes"},
		{"share.fil:", `{"title":"notes.pdf","thumb":"https://a.zadn.vn/thumb"}`, ""},
		{"chat.file", `{"title":"notes.pdf","href":"https://zadn.vn.example/test"}`, ""},
	} {
		var c model.Content
		if err := json.Unmarshal([]byte(tc.raw), &c); err != nil {
			t.Fatal(err)
		}
		d := model.TMessage{MsgID: "1", UIDFrom: "7", IDTo: "42", TS: "1700000000000", MsgType: tc.kind, Content: c}
		_, m, ok := mapMessage(model.NewUserMessage("42", d), false, "42")
		if !ok || len(m.Attachments) != 1 {
			t.Fatalf("missing file: %+v", m)
		}
		a := m.Attachments[0]
		if a.Title != "notes.pdf" || a.URL != tc.want || a.Kind != "file" || (tc.want != "" && a.FileSize != 42) {
			t.Fatalf("unexpected file: %+v", a)
		}
	}
}

func TestRepairStoredSharedFile(t *testing.T) {
	s := testState(t)
	data := model.TMessage{MsgID: "f1", UIDFrom: "7", IDTo: "42", TS: "1700000000000", MsgType: "share.file"}
	if err := json.Unmarshal([]byte(`{"title":"old.pdf","params":{"fileUrl":"https://a.zadn.vn/archive","fileSize":81}}`), &data.Content); err != nil {
		t.Fatal(err)
	}
	if _, err := s.saveMessage("42", model.NewUserMessage("42", data), false, true); err != nil {
		t.Fatal(err)
	}
	if _, err := s.db.Exec("DELETE FROM zalo_message_media WHERE account='42' AND message='f1'"); err != nil {
		t.Fatal(err)
	}
	s.repairStoredMedia(t.Context(), "42")
	var raw string
	if err := s.db.QueryRow("SELECT attachments FROM zalo_message_media WHERE account='42' AND message='f1'").Scan(&raw); err != nil {
		t.Fatal(err)
	}
	var files []attachment
	if err := json.Unmarshal([]byte(raw), &files); err != nil || len(files) != 1 || files[0].URL != "https://a.zadn.vn/archive" || files[0].Title != "old.pdf" || files[0].FileSize != 81 {
		t.Fatalf("repaired data=%s err=%v", raw, err)
	}
}
