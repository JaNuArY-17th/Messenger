package messenger

import (
	"encoding/json"
	"sort"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf16"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/types"
)

type textMention struct {
	UserID string `json:"userID"`
	Offset int    `json:"offset"`
	Length int    `json:"length"`
	Type   string `json:"type"`
}

func serializeMentions(mentions []textMention) string {
	if len(mentions) == 0 {
		return ""
	}
	encoded, err := json.Marshal(mentions)
	if err != nil {
		return ""
	}
	return string(encoded)
}

func deserializeMentions(raw string) []textMention {
	if raw == "" {
		return nil
	}
	var mentions []textMention
	if err := json.Unmarshal([]byte(raw), &mentions); err != nil || len(mentions) == 0 {
		return nil
	}
	return mentions
}

func serializeLightspeedMentions(ids, offsets, lengths, typesCSV string) string {
	if ids == "" {
		return ""
	}
	parsed, err := (&socket.MentionData{
		MentionIDs:     ids,
		MentionOffsets: offsets,
		MentionLengths: lengths,
		MentionTypes:   typesCSV,
	}).Parse()
	if err != nil || len(parsed) == 0 {
		return ""
	}
	out := make([]textMention, 0, len(parsed))
	for _, m := range parsed {
		kind := "person"
		if m.Type == socket.MentionTypeThread || m.Type == socket.MentionTypeThreadActive {
			kind = "everyone"
		}
		out = append(out, textMention{
			UserID: strconv.FormatInt(m.ID, 10),
			Offset: m.Offset,
			Length: m.Length,
			Type:   kind,
		})
	}
	return serializeMentions(out)
}

func buildLightspeedMentions(threadID int64, mentions []textMention) socket.Mentions {
	if len(mentions) == 0 {
		return nil
	}
	out := make(socket.Mentions, 0, len(mentions))
	for _, m := range mentions {
		if m.Length <= 0 || m.Offset < 0 {
			continue
		}
		if m.Type == "everyone" {
			out = append(out, socket.Mention{
				ID:     threadID,
				Offset: m.Offset,
				Length: m.Length,
				Type:   socket.MentionTypeThread,
			})
			continue
		}
		uid, err := strconv.ParseInt(m.UserID, 10, 64)
		if err != nil || uid <= 0 {
			continue
		}
		out = append(out, socket.Mention{
			ID:     uid,
			Offset: m.Offset,
			Length: m.Length,
			Type:   socket.MentionTypePerson,
		})
	}
	if len(out) == 0 {
		return nil
	}
	return out
}

func applyEncryptedMentions(msg *waCommon.MessageText, mentions []textMention) {
	if msg == nil || len(mentions) == 0 {
		return
	}
	seenJID := make(map[string]struct{})
	for _, m := range mentions {
		if m.Length <= 0 || m.Offset < 0 {
			continue
		}
		offset := uint32(m.Offset)
		length := uint32(m.Length)
		if m.Type == "everyone" {
			cmdType := waCommon.Command_EVERYONE
			msg.Commands = append(msg.Commands, &waCommon.Command{
				CommandType: &cmdType,
				Offset:      &offset,
				Length:      &length,
			})
			continue
		}
		uid, err := strconv.ParseInt(m.UserID, 10, 64)
		if err != nil || uid <= 0 {
			continue
		}
		jid := types.NewJID(strconv.FormatInt(uid, 10), types.MessengerServer).String()
		mentionType := waCommon.Mention_PROFILE
		msg.Mentions = append(msg.Mentions, &waCommon.Mention{
			MentionType:  &mentionType,
			MentionedJID: &jid,
			Offset:       &offset,
			Length:       &length,
		})
		if _, ok := seenJID[jid]; !ok {
			seenJID[jid] = struct{}{}
			msg.MentionedJID = append(msg.MentionedJID, jid)
		}
	}
}

func utf16Len(s string) int {
	return len(utf16.Encode([]rune(s)))
}

func extractEncryptedMentions(msg *waCommon.MessageText, rawText, trimmedText string) []textMention {
	if msg == nil || trimmedText == "" {
		return nil
	}
	if len(msg.GetMentions()) == 0 && len(msg.GetCommands()) == 0 {
		return nil
	}
	leadUTF16 := 0
	if rawText != "" && rawText != trimmedText && strings.TrimSpace(rawText) == trimmedText {
		trimmedLeft := strings.TrimLeftFunc(rawText, unicode.IsSpace)
		leadBytes := len(rawText) - len(trimmedLeft)
		if leadBytes > 0 {
			leadUTF16 = utf16Len(rawText[:leadBytes])
		}
	}
	maxUTF16 := utf16Len(trimmedText)
	out := make([]textMention, 0, len(msg.GetMentions())+len(msg.GetCommands()))
	for _, m := range msg.GetMentions() {
		if m == nil {
			continue
		}
		off := int(m.GetOffset()) - leadUTF16
		length := int(m.GetLength())
		if off < 0 || length <= 0 || off+length > maxUTF16 {
			continue
		}
		uid := strings.TrimSpace(m.GetMentionedJID())
		if parsed, err := types.ParseJID(uid); err == nil && parsed.User != "" {
			uid = parsed.User
		}
		if uid == "" {
			continue
		}
		out = append(out, textMention{
			UserID: uid,
			Offset: off,
			Length: length,
			Type:   "person",
		})
	}
	for _, cmd := range msg.GetCommands() {
		if cmd == nil || cmd.GetCommandType() != waCommon.Command_EVERYONE {
			continue
		}
		off := int(cmd.GetOffset()) - leadUTF16
		length := int(cmd.GetLength())
		if off < 0 || length <= 0 || off+length > maxUTF16 {
			continue
		}
		out = append(out, textMention{
			UserID: "-1",
			Offset: off,
			Length: length,
			Type:   "everyone",
		})
	}
	if len(out) == 0 {
		return nil
	}
	sort.SliceStable(out, func(i, j int) bool {
		if out[i].Offset != out[j].Offset {
			return out[i].Offset < out[j].Offset
		}
		return out[i].Length < out[j].Length
	})
	return out
}

func serializeEncryptedMentions(msg *waCommon.MessageText, rawText, trimmedText string) string {
	return serializeMentions(extractEncryptedMentions(msg, rawText, trimmedText))
}
