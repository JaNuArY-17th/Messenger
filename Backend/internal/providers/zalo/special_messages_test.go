package zalo

import "testing"

func TestParseZaloLocation(t *testing.T) {
	att, title, ok := parseZaloLocation("m1", "", map[string]any{
		"lat":   21.028511,
		"lo":    105.804817,
		"title": "Hồ Hoàn Kiếm",
	}, "")
	if !ok || att.Kind != "location" || title != "Hồ Hoàn Kiếm" || att.PreviewDescription != "21.028511,105.804817" {
		t.Fatalf("unexpected location: %+v %q %v", att, title, ok)
	}
	if _, _, ok := parseZaloLocation("m2", `{"lat":0,"lo":0}`, nil, ""); ok {
		t.Fatal("expected (0,0) location to be rejected")
	}
}

func TestParseZaloBoardCardAndZinstant(t *testing.T) {
	raw := `[{"type":"l.a.header.full","title":"Tin nóng","description":"Mô tả","thumb":"https://f1.zadn.vn/h.jpg","href":"https://zalo.me/news"},{"type":"l.a.child.full","title":"Tin phụ","href":"https://zalo.me/sub"}]`
	title, att, ok := parseZaloBoardCard("b1", raw, nil, "chat.list.action")
	if !ok || att.Kind != "board" || title != "Tin nóng" {
		t.Fatalf("unexpected board card: %+v %q %v", att, title, ok)
	}
	_, zatt, ok := parseZaloBoardCard("z1", "", map[string]any{
		"params": `{"customMsg":{"msg":{"vi":"Tin mới từ Zalo"}},"pcItem":{"data_url":"https://zinst-stc.zadn.vn/static/p.html?data=html"}}`,
	}, "chat.webcontent")
	if !ok || zatt.Title != "Tin mới từ Zalo" || zatt.PlayableURL != "https://zinst-stc.zadn.vn/static/p.html?data=html" {
		t.Fatalf("unexpected zinstant card: %+v %v", zatt, ok)
	}
	if sanitizeZinstantURL("https://evil.example.com/x.html") != "" {
		t.Fatal("expected untrusted zinstant host to be rejected")
	}
}

func TestExtractPhotoLayoutQuotedLabelAndRecallTargets(t *testing.T) {
	gid, idx, total := extractPhotoLayout(`{"group_layout_id":"123","id_in_group":2,"total_item_in_group":4}`, nil)
	if gid != "123" || idx != 2 || total != 4 {
		t.Fatalf("unexpected photo layout: %q %d %d", gid, idx, total)
	}
	if lbl := quotedAttachmentLabel(`{"href":"https://photo-stal.zdn.vn/a.jpg"}`); lbl != "[Photo]" {
		t.Fatalf("unexpected quoted label: %q", lbl)
	}
	targets := recallTargets(`{"globalMsgId":987654,"cliMsgId":"111222"}`, nil)
	if len(targets) != 2 || targets[0] != "987654" || targets[1] != "111222" {
		t.Fatalf("unexpected recall targets: %v", targets)
	}
}

func TestExtractZinstantSummary(t *testing.T) {
	html := `<style>.banner{background:url("https://f1.zadn.vn/banner.jpg")}.ico{background:url("https://f1.zadn.vn/icon.png")}</style><div id="messages"><p>Xin chào</p><p>Nội dung &amp; chi tiết</p></div><div id="buttons"><p>Xem ngay</p></div>`
	text, banner := extractZinstantSummary(html)
	if text != "Xin chào\nNội dung & chi tiết" {
		t.Fatalf("unexpected summary text: %q", text)
	}
	if banner != "https://f1.zadn.vn/banner.jpg" {
		t.Fatalf("unexpected banner: %q", banner)
	}
}

func TestParseRecommenedLinkTypo(t *testing.T) {
	raw := `{"action":"recommened.link","params":"{\"src\":\"customer.nhanhoa.com\",\"mediaTitle\":\"Nhân Hòa Customer Portal\"}","title":"https://customer.nhanhoa.com/login?logged_out=1","href":"https://customer.nhanhoa.com/login?logged_out=1","thumb":"","description":"Nhân Hòa Customer Portal - Quản lý dịch vụ và thông tin tài khoản","childNumber":-1,"remains":"{\"srcSend\":\"1\"}"}`
	title, cards, ok := parseZaloRich(raw)
	if !ok || title != "" || len(cards) != 1 {
		t.Fatalf("expected recommened.link to parse: ok=%v title=%q cards=%+v", ok, title, cards)
	}
	if cards[0].Kind != "link" || cards[0].URL != "https://customer.nhanhoa.com/login?logged_out=1" || cards[0].Title != "Nhân Hòa Customer Portal" {
		t.Fatalf("unexpected link card: %+v", cards[0])
	}
}

func TestMessageWireRefFallbackToMessagesTable(t *testing.T) {
	s := testState(t)
	_, err := s.db.Exec("INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES('acc','u-1','999111','acc','You','hello',1700000000000,1,0)")
	if err != nil {
		t.Fatal(err)
	}
	ref, err := s.messageWireRef(t.Context(), "acc", "u-1", "999111")
	if err != nil || ref.MsgID != "999111" || ref.CliMsgID != "999111" || ref.TS != 1700000000000 {
		t.Fatalf("expected fallback wireRef, got %+v err=%v", ref, err)
	}
}
