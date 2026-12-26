package domain

import (
	"net/url"
	"strings"
)

// IsStandaloneURL reports whether raw consists solely of a single http(s) URL.
func IsStandaloneURL(raw string) bool {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" || strings.ContainsAny(trimmed, " \t\r\n") {
		return false
	}
	u, err := url.Parse(trimmed)
	return err == nil && (u.Scheme == "http" || u.Scheme == "https") && u.Hostname() != ""
}

// NormalizeAttachmentKind maps provider-specific attachment kinds to canonical preview kinds.
func NormalizeAttachmentKind(kind string) string {
	switch strings.ToLower(strings.TrimSpace(kind)) {
	case "image", "photo":
		return "image"
	case "sticker":
		return "sticker"
	case "link", "url":
		return "link"
	case "file", "document":
		return "file"
	case "video":
		return "video"
	case "audio", "voice":
		return "audio"
	case "gif":
		return "gif"
	case "call", "zalo_call":
		return "call"
	default:
		return ""
	}
}

// MediaPreviewLabel returns the fallback text snippet for a canonical attachment kind.
func MediaPreviewLabel(kind, filename string) string {
	switch NormalizeAttachmentKind(kind) {
	case "image":
		return "[Photo]"
	case "sticker":
		return "[Sticker]"
	case "link":
		return "[Link]"
	case "file":
		if name := strings.TrimSpace(filename); name != "" {
			return name
		}
		return "[File]"
	case "video":
		return "[Video]"
	case "audio":
		return "[Audio]"
	case "gif":
		return "[GIF]"
	case "call":
		return formatCallPreviewLabel(filename)
	default:
		return ""
	}
}

// InferMessagePreview computes canonical snippet, kind, and attachment filename
// from a message body and optional primary attachment metadata.
func InferMessagePreview(body, attachmentKind, attachmentName string) (snippet, kind, name string) {
	trimmed := strings.TrimSpace(body)
	normKind := NormalizeAttachmentKind(attachmentKind)
	cleanName := strings.TrimSpace(attachmentName)

	if normKind == "call" {
		label := formatCallPreviewLabel(cleanName)
		return label, "call", label
	}

	if normKind != "" && (trimmed == "" || isGenericPlaceholder(trimmed)) {
		if normKind == "file" {
			return MediaPreviewLabel("file", cleanName), "file", cleanName
		}
		return MediaPreviewLabel(normKind, cleanName), normKind, ""
	}

	if normKind == "link" && IsStandaloneURL(trimmed) {
		return "[Link]", "link", ""
	}

	switch trimmed {
	case "[Sticker]", "[Nhãn dán]":
		return "[Sticker]", "sticker", ""
	case "[Photo]", "[Ảnh]", "[Hình ảnh]":
		return "[Photo]", "image", ""
	case "[Link]":
		return "[Link]", "link", ""
	case "[Video]":
		return "[Video]", "video", ""
	case "[Audio]":
		return "[Audio]", "audio", ""
	case "[GIF]":
		return "[GIF]", "gif", ""
	case "[File]":
		return MediaPreviewLabel("file", cleanName), "file", cleanName
	}

	if IsStandaloneURL(trimmed) {
		return "[Link]", "link", ""
	}

	if trimmed != "" {
		return trimmed, "text", ""
	}

	return "", "", ""
}

func isGenericPlaceholder(s string) bool {
	switch s {
	case "Attachment", "[Attachment]", "Media message", "Zalo message", "...":
		return true
	}
	return false
}

// formatCallPreviewLabel keeps the call type and status (e.g. "nhỡ", "Đã từ chối")
// while stripping trailing duration suffixes like " · 2:05" for compact chat list rows.
func formatCallPreviewLabel(raw string) string {
	s := strings.TrimSpace(raw)
	if s == "" {
		return "[Call]"
	}
	if idx := strings.LastIndex(s, " · "); idx > 0 {
		suffix := strings.TrimSpace(s[idx+len(" · "):])
		if isCallDurationSuffix(suffix) {
			s = strings.TrimSpace(s[:idx])
		}
	}
	if s == "" {
		return "[Call]"
	}
	return s
}

func isCallDurationSuffix(s string) bool {
	if s == "" || !strings.Contains(s, ":") {
		return false
	}
	for _, part := range strings.Split(s, ":") {
		if part == "" {
			return false
		}
		for _, r := range part {
			if r < '0' || r > '9' {
				return false
			}
		}
	}
	return true
}
