package domain

import "testing"

func TestInferMessagePreview(t *testing.T) {
	tests := []struct {
		name     string
		body     string
		attKind  string
		attName  string
		wantSnip string
		wantKind string
		wantName string
	}{
		{name: "plain text", body: "Xin chào", wantSnip: "Xin chào", wantKind: "text"},
		{name: "sticker attachment", body: "", attKind: "sticker", wantSnip: "[Sticker]", wantKind: "sticker"},
		{name: "sticker placeholder", body: "[Sticker]", wantSnip: "[Sticker]", wantKind: "sticker"},
		{name: "image attachment", body: "", attKind: "image", wantSnip: "[Photo]", wantKind: "image"},
		{name: "zalo legacy Attachment with image", body: "Attachment", attKind: "image", wantSnip: "[Photo]", wantKind: "image"},
		{name: "file attachment with name", body: "", attKind: "file", attName: "bao-cao.pdf", wantSnip: "bao-cao.pdf", wantKind: "file", wantName: "bao-cao.pdf"},
		{name: "zalo legacy Attachment with file", body: "Attachment", attKind: "file", attName: "hop-dong.docx", wantSnip: "hop-dong.docx", wantKind: "file", wantName: "hop-dong.docx"},
		{name: "pure url text", body: "https://example.com/path", wantSnip: "[Link]", wantKind: "link"},
		{name: "link attachment with url body", body: "https://example.com", attKind: "link", wantSnip: "[Link]", wantKind: "link"},
		{name: "link attachment without body", body: "", attKind: "link", wantSnip: "[Link]", wantKind: "link"},
		{name: "text containing url keeps text", body: "Xem thử https://example.com", attKind: "link", wantSnip: "Xem thử https://example.com", wantKind: "text"},
		{name: "plain text containing url keeps text", body: "Vào https://example.com nhé", wantSnip: "Vào https://example.com nhé", wantKind: "text"},
		{name: "zalo video call strips duration", body: "", attKind: "zalo_call", attName: "Cuộc gọi video · 2:05", wantSnip: "Cuộc gọi video", wantKind: "call", wantName: "Cuộc gọi video"},
		{name: "zalo legacy Attachment with missed call", body: "Attachment", attKind: "zalo_call", attName: "Cuộc gọi thoại nhỡ", wantSnip: "Cuộc gọi thoại nhỡ", wantKind: "call", wantName: "Cuộc gọi thoại nhỡ"},
		{name: "zalo declined call keeps status", body: "", attKind: "zalo_call", attName: "Cuộc gọi thoại · Đã từ chối", wantSnip: "Cuộc gọi thoại · Đã từ chối", wantKind: "call", wantName: "Cuộc gọi thoại · Đã từ chối"},
		{name: "call without title falls back", body: "", attKind: "call", wantSnip: "[Call]", wantKind: "call", wantName: "[Call]"},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			snip, kind, name := InferMessagePreview(tc.body, tc.attKind, tc.attName)
			if snip != tc.wantSnip || kind != tc.wantKind || name != tc.wantName {
				t.Fatalf("InferMessagePreview(%q,%q,%q) = (%q,%q,%q), want (%q,%q,%q)",
					tc.body, tc.attKind, tc.attName, snip, kind, name, tc.wantSnip, tc.wantKind, tc.wantName)
			}
		})
	}
}
