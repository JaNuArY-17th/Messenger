package zalo

import (
	"context"
	"encoding/json"
	"github.com/amrakk/zcago/model"
	"strings"
	"testing"
)

func TestZaloRichContent(t *testing.T) {
	cases := []struct {
		name, raw  string
		count      int
		title      string
		recognized bool
	}{
		{"news", `[{"type":"l.a.header.only","title":"Bài chính","href":"https://example.com/a","thumb":"https://example.com/a.jpg"},{"type":"l.a.child.full","title":"Bài phụ","href":"https://example.com/b"}]`, 2, "Bài chính", true},
		{"notice", `[{"type":"l.a.header.only","action":"action.open.logindevices","title":"Đăng nhập thành công","description":"Máy tính mới"}]`, 0, "Đăng nhập thành công\nMáy tính mới", true},
		{"oa", `{"params":"{\"item\":{\"bundle_data\":\"{\\\"post\\\":{\\\"title\\\":\\\"Bài OA\\\",\\\"url\\\":\\\"https://example.com/oa\\\"}}\"}}","title":"","href":"","thumb":""}`, 1, "Bài OA", true},
		{"user json", `{"title":"hello","href":"https://example.com"}`, 0, "", false},
		{"unsafe", `[{"type":"l.a.header.only","title":"Bad","href":"javascript:alert(1)"}]`, 0, "Bad", true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			title, cards, ok := parseZaloRich(c.raw)
			if ok != c.recognized || title != c.title || len(cards) != c.count {
				t.Fatalf("got %q, %d, %v", title, len(cards), ok)
			}
		})
	}
}

func TestRichHistoryRepair(t *testing.T) {
	s := testState(t)
	raw := `[{"type":"l.a.header.only","title":"Main","href":"https://example.com/a"},{"type":"l.a.child.full","title":"Second","href":"https://example.com/b"}]`
	for _, row := range []struct {
		id                 string
		outgoing, recalled bool
	}{{"1", false, false}, {"2", true, false}, {"3", false, true}} {
		if _, err := s.db.Exec("INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES('42','u-9',?,'9','Name',?,100,?,?)", row.id, raw, row.outgoing, row.recalled); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := s.db.Exec("INSERT INTO zalo_threads(account,id,snippet,updated) VALUES('42','u-9',?,100)", raw); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		if err := migrateZaloRichHistory(s.db); err != nil {
			t.Fatal(err)
		}
	}
	var body, snippet, source, media string
	for query, dest := range map[string]*string{
		"SELECT body FROM zalo_messages WHERE id='1'":                  &body,
		"SELECT snippet FROM zalo_threads WHERE id='u-9'":              &snippet,
		"SELECT raw FROM zalo_rich_source WHERE id='1'":                &source,
		"SELECT attachments FROM zalo_message_media WHERE message='1'": &media,
	} {
		if err := s.db.QueryRow(query).Scan(dest); err != nil {
			t.Fatal(err)
		}
	}
	if body != "Main" || snippet != "Main" || source != raw || !strings.Contains(media, "Second") {
		t.Fatalf("repair failed: %q %q %q %q", body, snippet, source, media)
	}
	for _, id := range []string{"2", "3"} {
		var got string
		if err := s.db.QueryRow("SELECT body FROM zalo_messages WHERE id=?", id).Scan(&got); err != nil || got != raw {
			t.Fatalf("modified protected message %s", id)
		}
	}
}

func TestRichSDKRoundTrip(t *testing.T) {
	raw := `{"msgId":"123","uidFrom":"9","idTo":"42","ts":"1700000000000","msgType":"webchat","content":[{"type":"l.a.header.only","title":"Main","href":"https://example.com/a"},{"type":"l.a.child.full","title":"Second","href":"https://example.com/b"}]}`
	var data model.TMessage
	if err := json.Unmarshal([]byte(raw), &data); err != nil {
		t.Fatal(err)
	}
	s := testState(t)
	if _, err := s.saveMessage("42", model.NewUserMessage("42", data), false, true); err != nil {
		t.Fatal(err)
	}
	var body, media string
	if err := s.db.QueryRow("SELECT body FROM zalo_messages WHERE id='123'").Scan(&body); err != nil {
		t.Fatal(err)
	}
	if err := s.db.QueryRow("SELECT attachments FROM zalo_message_media WHERE message='123'").Scan(&media); err != nil {
		t.Fatal(err)
	}
	if body != "Main" || !strings.Contains(media, `"compact":true`) || !strings.Contains(media, "Second") {
		t.Fatalf("got %s %s", body, media)
	}
}

func TestRichV2RepairsAfterV1AndSnippetOnly(t *testing.T) {
	s := testState(t)
	_, err := s.db.Exec(`CREATE TABLE IF NOT EXISTS zalo_migrations(name TEXT PRIMARY KEY);
	INSERT OR IGNORE INTO zalo_migrations VALUES('rich-v1');
	INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES('acc','u-1','m1','1','OA','{"params":{"item":{"customMsg":{"msg":{"vi":"Thông báo đơn hàng"}}}}}',1000,0,0);
	INSERT INTO zalo_threads(account,id,title,snippet,updated,is_group) VALUES('acc','u-1','OA','{"params":{"item":{"customMsg":{"msg":{"vi":"Thông báo đơn hàng"}}}}}',1000,0);
	INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES('acc','u-2','m2','2','OA2','Đã sửa',2000,0,0);
	INSERT INTO zalo_threads(account,id,title,snippet,updated,is_group) VALUES('acc','u-2','OA2','[{"type":"l.a.header.only","title":"Tiêu đề"}]',2000,0);`)
	if err != nil {
		t.Fatal(err)
	}
	if err := migrateZaloRichHistory(s.db); err != nil {
		t.Fatal(err)
	}
	var body1, snip1, snip2 string
	_ = s.db.QueryRow("SELECT body FROM zalo_messages WHERE id='m1'").Scan(&body1)
	_ = s.db.QueryRow("SELECT snippet FROM zalo_threads WHERE id='u-1'").Scan(&snip1)
	_ = s.db.QueryRow("SELECT snippet FROM zalo_threads WHERE id='u-2'").Scan(&snip2)
	if body1 != "Thông báo đơn hàng" || snip1 != "Thông báo đơn hàng" {
		t.Fatalf("expected OA customMsg.msg.vi repaired, got body=%q snip=%q", body1, snip1)
	}
	if snip2 != "Đã sửa" {
		t.Fatalf("expected stale JSON snippet repaired from latest message body, got %q", snip2)
	}
}

func TestScreenshotPayloadsAndRichV3Outgoing(t *testing.T) {
	s := testState(t)
	// Exact shapes observed in the user's screenshot (zdn.vn photos + recommended.link).
	incomingPhoto := `{"title":"r nhé anh","description":"","childnumber":0,"action":"","params":"{\"convertible\":\"jxl\",\"width\":1368,\"hd\":\"https://photo-stal-32.zdn.vn/no/jxl/3f373e8ea63c0b62522d/2aOboRLSXC9aNtUMffnOvgoJfyO2pTgY4xdkaGH2.jxl?jxlstatus=1\",\"height\":932,\"type\":\"\",\"thumbUrl\":\"https://photo-stal-32.zdn.vn/no/jxl/3f373e8ea63c0b62522d/2aOboRLSXC9aNtUMffnOvgoJfyO2pTgY4xdkaGH2.jxl?jxlstatus=1\",\"oriUrl\":\"https://photo-stal-32.zdn.vn/no/jxl/3f373e8ea63c0b62522d/2aOboRLSXC9aNtUMffnOvgoJfyO2pTgY4xdkaGH2.jxl?jxlstatus=1\",\"hdUrl\":\"https://photo-stal-32.zdn.vn/no/jxl/3f373e8ea63c0b62522d/2aOboRLSXC9aNtUMffnOvgoJfyO2pTgY4xdkaGH2.jxl?jxlstatus=1\",\"normalUrl\":\"https://photo-stal-32.zdn.vn/no/jxl/3f373e8ea63c0b62522d/2aOboRLSXC9aNtUMffnOvgoJfyO2pTgY4xdkaGH2.jxl?jxlstatus=1\"}"}`
	outgoingPhoto := `{"title":"","description":"","childnumber":0,"action":"","params":"{\"width\":480,\"height\":480,\"type\":\"\",\"thumbUrl\":\"https://photo-stal-19.zdn.vn/no/0289435ed2ec7fb226fd/2aOboRLSXcnblyuPHC2DYyuHiMzLiv6KiyA1X9Ci.jpg\",\"oriUrl\":\"https://photo-stal-19.zdn.vn/no/0289435ed2ec7fb226fd/2aOboRLSXcnblyuPHC2DYyuHiMzLiv6KiyA1X9Ci.jpg\",\"normalUrl\":\"https://photo-stal-19.zdn.vn/no/0289435ed2ec7fb226fd/2aOboRLSXcnblyuPHC2DYyuHiMzLiv6KiyA1X9Ci.jpg\"}"}`
	recommendedLink := `{"action":"recommended.link","params":"{\"streamUrl\":\"\",\"mediaTitle\":\"manfusi - Google Drive\",\"stream_icon\":\"\",\"src\":\"drive.google.com\",\"artist\":\"\",\"type\":0}","title":"https://drive.google.com/drive/folders/1v80VwpsTi7o_ipzSfONnCtNDpTTzLgwM?usp=sharing","href":"https://drive.google.com/drive/folders/1v80VwpsTi7o_ipzSfONnCtNDpTTzLgwM?usp=sharing","thumb":"","description":"https://drive.google.com/drive/folders/1v80VwpsTi7o_ipzSfONnCtNDpTTzLgwM?usp=sharing","childNumber":0}`
	userJSON := `{"foo":"bar","count":1}`

	// Direct parse checks.
	cap1, atts1, ok := parseZaloRich(incomingPhoto)
	if !ok || cap1 != "r nhé anh" || len(atts1) != 1 || atts1[0].Kind != "image" {
		t.Fatalf("incoming photo parse failed: cap=%q atts=%+v ok=%v", cap1, atts1, ok)
	}
	cap2, atts2, ok := parseZaloRich(outgoingPhoto)
	if !ok || cap2 != "" || len(atts2) != 1 || atts2[0].Kind != "image" || atts2[0].AspectRatio != 1 {
		t.Fatalf("outgoing photo parse failed: cap=%q atts=%+v ok=%v", cap2, atts2, ok)
	}
	cap3, atts3, ok := parseZaloRich(recommendedLink)
	if !ok || cap3 != "" || len(atts3) != 1 || atts3[0].Kind != "link" || atts3[0].Title != "manfusi - Google Drive" {
		t.Fatalf("recommended.link parse failed: cap=%q atts=%+v ok=%v", cap3, atts3, ok)
	}
	if _, _, ok := parseZaloRich(userJSON); ok {
		t.Fatal("ordinary user JSON must NOT be parsed as a Zalo card")
	}

	// Simulate DB that already finished rich-v1 and rich-v2, then run rich-v3.
	_, err := s.db.Exec(`CREATE TABLE IF NOT EXISTS zalo_migrations(name TEXT PRIMARY KEY);
	INSERT OR IGNORE INTO zalo_migrations VALUES('rich-v1');
	INSERT OR IGNORE INTO zalo_migrations VALUES('rich-v2');`)
	if err != nil {
		t.Fatal(err)
	}
	_, _ = s.db.Exec("INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES('acc','u-1','p1','1','Peer',?,1000,0,0)", incomingPhoto)
	_, _ = s.db.Exec("INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES('acc','u-1','p2','acc','Me',?,2000,1,0)", outgoingPhoto)
	_, _ = s.db.Exec("INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES('acc','u-1','l1','acc','Me',?,3000,1,0)", recommendedLink)
	_, _ = s.db.Exec("INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES('acc','u-1','u1','acc','Me',?,4000,1,0)", userJSON)
	_, _ = s.db.Exec("INSERT INTO zalo_threads(account,id,title,snippet,updated,is_group) VALUES('acc','u-1','Peer',?,2000,0)", outgoingPhoto)

	if err := migrateZaloRichHistory(s.db); err != nil {
		t.Fatal(err)
	}
	var b1, b2, b3, b4, snip string
	_ = s.db.QueryRow("SELECT body FROM zalo_messages WHERE id='p1'").Scan(&b1)
	_ = s.db.QueryRow("SELECT body FROM zalo_messages WHERE id='p2'").Scan(&b2)
	_ = s.db.QueryRow("SELECT body FROM zalo_messages WHERE id='l1'").Scan(&b3)
	_ = s.db.QueryRow("SELECT body FROM zalo_messages WHERE id='u1'").Scan(&b4)
	_ = s.db.QueryRow("SELECT snippet FROM zalo_threads WHERE id='u-1'").Scan(&snip)
	if b1 != "r nhé anh" || b2 != "" || b3 != "" || b4 != userJSON {
		t.Fatalf("unexpected bodies after rich-v3: p1=%q p2=%q l1=%q u1=%q", b1, b2, b3, b4)
	}
	if snip != "[Photo]" {
		t.Fatalf("expected snippet [Photo], got %q", snip)
	}
}

func TestGroupReconcilePromotesMisclassifiedThread(t *testing.T) {
	s := testState(t)
	_, _ = s.db.Exec("INSERT INTO zalo_threads(account,id,title,snippet,updated,unread,is_group) VALUES('acc','u-555','Tràng An - BA','hi',1500,0,0)")
	_, _ = s.db.Exec("INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES('acc','u-555','m1','99','An','hello',1500,0,0)")

	s.reconcileGroupThread(context.Background(), "acc", "555")

	var countOld, countNew, isGroup int
	_ = s.db.QueryRow("SELECT count(*) FROM zalo_threads WHERE account='acc' AND id='u-555'").Scan(&countOld)
	_ = s.db.QueryRow("SELECT count(*), coalesce(max(is_group),0) FROM zalo_threads WHERE account='acc' AND id='g-555'").Scan(&countNew, &isGroup)
	if countOld != 0 || countNew != 1 || isGroup != 1 {
		t.Fatalf("expected u-555 promoted to g-555 (is_group=1), got old=%d new=%d isGroup=%d", countOld, countNew, isGroup)
	}
	var movedMsg int
	_ = s.db.QueryRow("SELECT count(*) FROM zalo_messages WHERE account='acc' AND thread='g-555' AND id='m1'").Scan(&movedMsg)
	if movedMsg != 1 {
		t.Fatalf("expected message moved to g-555, got %d", movedMsg)
	}
}

func TestZaloliteCardsNoticesAndVoiceVideoHosts(t *testing.T) {
	contactJSON := `{"action":"recommened.user","title":"Nguyễn Văn A","thumb":"https://s120.avatar.zaloapp.com/a.jpg","params":"99887766","description":"{\"qrCodeUrl\":\"https://zalo.me/qr/99887766\"}"}`
	_, atts, ok := parseZaloRich(contactJSON)
	if !ok || len(atts) != 1 || atts[0].Kind != "zalo_contact" || atts[0].ID != "99887766" || atts[0].Title != "Nguyễn Văn A" {
		t.Fatalf("unexpected contact card: %+v ok=%v", atts, ok)
	}

	callJSON := `{"action":"recommened.calltime","params":"{\"calltype\":1,\"duration\":125}"}`
	_, catts, ok := parseZaloRich(callJSON)
	if !ok || len(catts) != 1 || catts[0].Kind != "zalo_call" || catts[0].ID != "video" || catts[0].Title != "Cuộc gọi video · 2:05" {
		t.Fatalf("unexpected call card: %+v ok=%v", catts, ok)
	}

	missJSON := `{"action":"recommened.misscall","params":"{\"calltype\":0,\"duration\":0}"}`
	_, matts, ok := parseZaloRich(missJSON)
	if !ok || len(matts) != 1 || matts[0].Kind != "zalo_call" || matts[0].Title != "Cuộc gọi thoại nhỡ" {
		t.Fatalf("unexpected missed call card: %+v ok=%v", matts, ok)
	}

	actionList := `{"action":"msginfo.actionlist","params":"{\"msg\":{\"vi\":\"%1$s đã thêm %2$s vào nhóm\"},\"highLightsV2\":[{\"dpn\":\"An\"},{\"dpn\":\"Bình\"}]}"}`
	notice, _, ok := parseZaloRich(actionList)
	if !ok || notice != "An đã thêm Bình vào nhóm" {
		t.Fatalf("unexpected actionlist notice: %q ok=%v", notice, ok)
	}

	memberNotice := `{"act":"add","eventInfo":{"source":{"dName":"Chi"},"updateMembers":[{"dName":"Dũng"}]}}`
	mNotice, _, ok := parseZaloRich(memberNotice)
	if !ok || mNotice != "Chi đã thêm Dũng vào nhóm" {
		t.Fatalf("unexpected membership notice: %q ok=%v", mNotice, ok)
	}

	if !isZaloVoiceHost("https://voice-dl.zdn.vn/abc.aac") || isZaloVoiceHost("https://f1.zdn.vn/doc.pdf") {
		t.Fatal("voice host detection failed")
	}
	if !isZaloVideoURL("https://video-1.zdn.vn/clip") || !isZaloVideoURL("https://f1.zdn.vn/clip.mp4") {
		t.Fatal("video host/ext detection failed")
	}
}

func TestImportedVideoAndStickerPayloads(t *testing.T) {
	cases := []struct{ raw, kind string }{
		{`{"action":"","description":"","childnumber":0,"duration":140000,"params":"{\"fileSize\":37406367,\"video_height\":3840,\"video_width\":2160,\"isHD\":1,\"video_rotation\":0,\"duration\":140000}","oriUrl":"https://video-stal-41.dlmd.me/no/clip","thumbUrl":"https://photo-stal-37.zdn.vn/no/thumb.jpg","type":""}`, "video"},
		{`{"type":"7","catId":12676,"id":50753,"childNumber":-1}`, "sticker"},
	}
	for _, tc := range cases {
		title, cards, ok := parseZaloRich(tc.raw)
		if !ok || title != "" || len(cards) != 1 || cards[0].Kind != tc.kind || cards[0].URL == "" {
			t.Fatalf("unexpected %s result: %q %+v %v", tc.kind, title, cards, ok)
		}
	}
}
