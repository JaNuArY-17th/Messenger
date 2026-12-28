package zalo

import (
	"encoding/json"
	"fmt"
	"strings"
	"unicode/utf16"

	"github.com/amrakk/zcago/model"
)

// displayEmoticons converts unambiguous Zalo text emoticon codes into Unicode
// emoji for display DTOs and sidebar snippets without altering stored text
// (zalolite re-notes/74).
func displayEmoticons(text string) string {
	out, _ := displayEmoticonsWithMentions(text, nil)
	return out
}

// displayEmoticonsWithMentions converts Zalo text emoticon codes into Unicode
// emoji while keeping UTF-16 mention offsets aligned with the transformed text.
func displayEmoticonsWithMentions(text string, mentions []textMention) (string, []textMention) {
	trimmed := strings.TrimSpace(text)
	switch trimmed {
	case ":>":
		return "😄", nil
	case ":o", ":O":
		return "😮", nil
	case ":-((":
		return "😢", nil
	case ":-h":
		return "😡", nil
	}
	if !strings.Contains(text, "/-") && !strings.Contains(text, "_()_") {
		return text, mentions
	}
	replacements := []struct {
		code  string
		emoji string
	}{
		{"/-strong", "👍"},
		{"/-weak", "👎"},
		{"/-heart", "❤️"},
		{"/-break", "💔"},
		{"/-rose", "🌹"},
		{"/-thanks", "🙏"},
		{"/-punch", "👊"},
		{"/-shit", "💩"},
		{"/-ok", "👌"},
		{"/-v", "✌️"},
		{"/-bd", "🎂"},
		{"/-bome", "💣"},
		{"/-fade", "🥀"},
		{"/-loveu", "🥰"},
		{"_()_", "🙏"},
	}
	out := text
	var adjusted []textMention
	if len(mentions) > 0 {
		adjusted = make([]textMention, len(mentions))
		copy(adjusted, mentions)
	}
	u16Len := func(s string) int {
		return len(utf16.Encode([]rune(s)))
	}
	for _, r := range replacements {
		if !strings.Contains(out, r.code) {
			continue
		}
		if len(adjusted) == 0 {
			out = strings.ReplaceAll(out, r.code, r.emoji)
			continue
		}
		codeU16 := u16Len(r.code)
		emojiU16 := u16Len(r.emoji)
		delta := emojiU16 - codeU16
		searchFrom := 0
		for {
			rel := strings.Index(out[searchFrom:], r.code)
			if rel < 0 {
				break
			}
			idx := searchFrom + rel
			matchU16 := u16Len(out[:idx])
			matchEndU16 := matchU16 + codeU16
			out = out[:idx] + r.emoji + out[idx+len(r.code):]
			if delta != 0 {
				for i := range adjusted {
					mStart := adjusted[i].Offset
					mEnd := mStart + adjusted[i].Length
					if mStart >= matchEndU16 {
						adjusted[i].Offset += delta
					} else if mStart <= matchU16 && mEnd >= matchEndU16 {
						adjusted[i].Length += delta
					} else if mStart < matchEndU16 && mEnd > matchU16 {
						if mStart > matchU16 {
							adjusted[i].Offset = matchU16 + emojiU16
						}
						newEnd := mEnd + delta
						if newEnd < adjusted[i].Offset {
							adjusted[i].Length = 0
						} else {
							adjusted[i].Length = newEnd - adjusted[i].Offset
						}
					}
				}
			}
			searchFrom = idx + len(r.emoji)
		}
	}
	if len(adjusted) > 0 {
		maxU16 := u16Len(out)
		filtered := adjusted[:0]
		for _, m := range adjusted {
			if m.Offset >= 0 && m.Length > 0 && m.Offset+m.Length <= maxU16 {
				filtered = append(filtered, m)
			}
		}
		adjusted = filtered
	}
	return out, adjusted
}

// isGroupNotice detects system/group notices delivered as plain text (sometimes
// with sender ID "0"), matching zalolite re-notes/59 & re-notes/82.
func isGroupNotice(text, senderID, senderName string) bool {
	t := strings.TrimSpace(text)
	if t == "" {
		return false
	}
	if senderID == "0" {
		return true
	}
	suffixes := []string{
		"đã rời khỏi nhóm",
		"đã tham gia nhóm",
		"được thêm vào nhóm",
		"đã bị mời ra khỏi nhóm",
		"ghim 1 tin nhắn",
		"bỏ ghim 1 tin nhắn",
		"đã đổi tên nhóm",
		"đã cập nhật ảnh đại diện nhóm",
		"left the group",
		"joined the group",
		"pinned a message",
		"unpinned a message",
	}
	lower := strings.ToLower(t)
	for _, s := range suffixes {
		if strings.HasSuffix(lower, s) || strings.Contains(lower, " "+s) {
			return true
		}
	}
	if senderName != "" && strings.HasPrefix(t, senderName+" ") {
		for _, kw := range []string{"đã ghim", "đã bỏ ghim", "đã tạo bình chọn", "đã bình chọn"} {
			if strings.Contains(lower, kw) {
				return true
			}
		}
	}
	return false
}

func formatDuration(seconds int64) string {
	if seconds <= 0 {
		return ""
	}
	m := seconds / 60
	s := seconds % 60
	if m >= 60 {
		h := m / 60
		m %= 60
		return fmt.Sprintf("%d:%02d:%02d", h, m, s)
	}
	return fmt.Sprintf("%d:%02d", m, s)
}

func extractDurationFromAttachment(a *model.TAttachmentContent) int64 {
	if a == nil || a.Params == "" {
		return 0
	}
	var p struct {
		Duration int64 `json:"duration"`
	}
	if json.Unmarshal([]byte(a.Params), &p) == nil && p.Duration > 0 {
		if p.Duration > 10000 {
			return p.Duration / 1000
		}
		return p.Duration
	}
	return 0
}

func voiceLabel(d model.TMessage) string {
	if dur := extractDurationFromAttachment(d.Content.Attachment); dur > 0 {
		return "[Voice message " + formatDuration(dur) + "]"
	}
	return "[Voice message]"
}

func callCardLabel(d model.TMessage) string {
	raw := ""
	if d.Content.String != nil {
		raw = *d.Content.String
	} else if d.Content.Attachment != nil && d.Content.Attachment.Params != "" {
		raw = d.Content.Attachment.Params
	}
	var payload struct {
		CallType int   `json:"callType"`
		Duration int64 `json:"duration"`
		Status   int   `json:"status"`
		IsVideo  bool  `json:"isVideo"`
		Reason   int   `json:"reason"`
	}
	label := "Audio call"
	if json.Unmarshal([]byte(raw), &payload) == nil {
		if payload.IsVideo || payload.CallType == 2 {
			label = "Video call"
		}
		if payload.Duration > 0 {
			return fmt.Sprintf("[%s · %s]", label, formatDuration(payload.Duration))
		}
		switch payload.Status {
		case 1, 2:
			return "[" + label + " · Missed]"
		case 3:
			return "[" + label + " · Declined]"
		case 4:
			return "[" + label + " · Answered elsewhere]"
		}
	}
	return "[" + label + "]"
}
