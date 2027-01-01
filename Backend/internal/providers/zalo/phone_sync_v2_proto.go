package zalo

import (
	"encoding/binary"
	"strings"
)

type syncV2PlainRecord struct {
	Kind byte
	Body []byte
}

// splitSyncV2PlainRecords splits `u8 kind | u32 LE length | bytes` records,
// stopping cleanly on any truncated trailing record.
func splitSyncV2PlainRecords(data []byte) []syncV2PlainRecord {
	var out []syncV2PlainRecord
	offset := 0
	for offset+5 <= len(data) {
		kind := data[offset]
		length := int(binary.LittleEndian.Uint32(data[offset+1 : offset+5]))
		start := offset + 5
		if length < 0 || start+length > len(data) {
			break
		}
		body := make([]byte, length)
		copy(body, data[start:start+length])
		out = append(out, syncV2PlainRecord{Kind: kind, Body: body})
		offset = start + length
	}
	return out
}

type syncV2ProtoMsg struct {
	SenderID  string
	ClientID  uint64
	MsgStatus int32
	MsgType   int32
	Timestamp uint64
	GlobalID  string
	Content   string
}

type syncV2ProtoPartition struct {
	ID       string
	Messages []syncV2ProtoMsg
}

func parseVLI(buf []byte, offset int) (uint64, int, bool) {
	var result uint64
	var shift uint
	for offset < len(buf) {
		b := buf[offset]
		offset++
		result |= uint64(b&0x7f) << shift
		if b&0x80 == 0 {
			return result, offset, true
		}
		shift += 7
		if shift >= 64 {
			return 0, offset, false
		}
	}
	return 0, offset, false
}

func parseSyncV2Message(buf []byte) (syncV2ProtoMsg, bool) {
	var msg syncV2ProtoMsg
	offset := 0
	for offset < len(buf) {
		tag, next, ok := parseVLI(buf, offset)
		if !ok {
			return msg, false
		}
		offset = next
		fieldNum := tag >> 3
		wireType := tag & 0x07
		switch wireType {
		case 0:
			val, n, ok := parseVLI(buf, offset)
			if !ok {
				return msg, false
			}
			offset = n
			switch fieldNum {
			case 2:
				msg.ClientID = val
			case 3:
				msg.MsgStatus = int32(val)
			case 4:
				msg.MsgType = int32(val)
			case 5:
				msg.Timestamp = val
			}
		case 2:
			length, n, ok := parseVLI(buf, offset)
			if !ok || length > uint64(len(buf)-n) {
				return msg, false
			}
			end := n + int(length)
			bytes := buf[n:end]
			offset = end
			switch fieldNum {
			case 1:
				msg.SenderID = string(bytes)
			case 6:
				msg.GlobalID = string(bytes)
			case 7:
				msg.Content = string(bytes)
			}
		case 1:
			if offset+8 > len(buf) {
				return msg, false
			}
			offset += 8
		case 5:
			if offset+4 > len(buf) {
				return msg, false
			}
			offset += 4
		default:
			return msg, false
		}
	}
	return msg, true
}

func parseSyncV2Partition(buf []byte) (syncV2ProtoPartition, bool) {
	var part syncV2ProtoPartition
	offset := 0
	for offset < len(buf) {
		tag, next, ok := parseVLI(buf, offset)
		if !ok {
			return part, false
		}
		offset = next
		fieldNum := tag >> 3
		wireType := tag & 0x07
		switch {
		case fieldNum == 1 && wireType == 2:
			length, n, ok := parseVLI(buf, offset)
			if !ok || length > uint64(len(buf)-n) {
				return part, false
			}
			end := n + int(length)
			part.ID = string(buf[n:end])
			offset = end
		case fieldNum == 2 && wireType == 2:
			length, n, ok := parseVLI(buf, offset)
			if !ok || length > uint64(len(buf)-n) {
				return part, false
			}
			end := n + int(length)
			if m, ok := parseSyncV2Message(buf[n:end]); ok {
				part.Messages = append(part.Messages, m)
			}
			offset = end
		case wireType == 0:
			_, n, ok := parseVLI(buf, offset)
			if !ok {
				return part, false
			}
			offset = n
		case wireType == 2:
			length, n, ok := parseVLI(buf, offset)
			if !ok || length > uint64(len(buf)-n) {
				return part, false
			}
			offset = n + int(length)
		case wireType == 1:
			if offset+8 > len(buf) {
				return part, false
			}
			offset += 8
		case wireType == 5:
			if offset+4 > len(buf) {
				return part, false
			}
			offset += 4
		default:
			return part, false
		}
	}
	return part, true
}

func parseSyncV2Chunk(buf []byte) ([]syncV2ProtoPartition, bool) {
	var parts []syncV2ProtoPartition
	offset := 0
	for offset < len(buf) {
		tag, next, ok := parseVLI(buf, offset)
		if !ok {
			return nil, false
		}
		offset = next
		fieldNum := tag >> 3
		wireType := tag & 0x07
		switch {
		case fieldNum == 2 && wireType == 2:
			length, n, ok := parseVLI(buf, offset)
			if !ok || length > uint64(len(buf)-n) {
				return nil, false
			}
			end := n + int(length)
			if p, ok := parseSyncV2Partition(buf[n:end]); ok {
				parts = append(parts, p)
			}
			offset = end
		case wireType == 0:
			_, n, ok := parseVLI(buf, offset)
			if !ok {
				return nil, false
			}
			offset = n
		case wireType == 2:
			length, n, ok := parseVLI(buf, offset)
			if !ok || length > uint64(len(buf)-n) {
				return nil, false
			}
			offset = n + int(length)
		case wireType == 1:
			if offset+8 > len(buf) {
				return nil, false
			}
			offset += 8
		case wireType == 5:
			if offset+4 > len(buf) {
				return nil, false
			}
			offset += 4
		default:
			return nil, false
		}
	}
	return parts, true
}

// mobileMessageLabel maps numeric phone/Sync-v2 msg_type values to canonical
// Zalo message types and readable placeholders (zalolite history_sync.rs).
func mobileMessageLabel(msgType int64, content string) (string, string) {
	text := strings.TrimSpace(content)
	kind, placeholder := "webchat", ""
	switch msgType {
	case 3:
		kind, placeholder = "chat.photo", "[Hình ảnh]"
	case 6:
		kind, placeholder = "chat.voice", "[Tin nhắn thoại]"
	case 10:
		kind, placeholder = "chat.sticker", "[Nhãn dán]"
	case 12:
		kind, placeholder = "chat.link", "[Liên kết]"
	case 18:
		kind, placeholder = "chat.location.new", "[Vị trí]"
	case 19, 25:
		kind, placeholder = "chat.video.msg", "[Video]"
	case 22:
		kind, placeholder = "share.file", "[Tập tin]"
	case 23:
		kind, placeholder = "chat.gif", "[GIF]"
	}
	if text == "" || (kind != "webchat" && strings.HasPrefix(text, "{")) {
		text = placeholder
	}
	return kind, text
}
