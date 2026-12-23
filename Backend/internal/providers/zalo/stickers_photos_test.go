package zalo

import (
	"testing"

	"github.com/amrakk/zcago/model"
)

func TestParseZaloStickerJSONAndMobileCode(t *testing.T) {
	// 1. JSON map with sprite animation
	info, ok := parseZaloSticker("", map[string]any{
		"id":               float64(21285),
		"catId":            float64(10293),
		"type":             float64(7),
		"stickerWebpUrl":   "https://zalo-api.zadn.vn/api/emoticon/sticker/webpc?eid=21285&size=130",
		"stickerSpriteUrl": "https://zalo-api.zadn.vn/api/emoticon/sprite?eid=21285",
		"totalFrames":      float64(12),
		"duration":         float64(120),
	}, "")
	if !ok {
		t.Fatal("expected parseZaloSticker to succeed for JSON map")
	}
	if info.ID != 21285 || info.CateID != 10293 || info.TotalFrames != 12 || info.DurationMs != 120 {
		t.Fatalf("unexpected sticker info: %+v", info)
	}
	att := stickerAttachment("m1", info)
	if att.Kind != "sticker" || att.PlayableURL != "https://zalo-api.zadn.vn/api/emoticon/sprite?eid=21285" || att.TotalFrames != 12 || att.DurationMs != 120 {
		t.Fatalf("unexpected sticker attachment: %+v", att)
	}

	// 2. Mobile sticker code default category 0
	info0, ok := parseZaloSticker("[^0,3^]", nil, "")
	if !ok {
		t.Fatal("expected mobile sticker code [^0,3^] to parse")
	}
	if info0.CateID != 0 || info0.ID != 3 || info0.StaticURL != "https://stc-chat.zdn.vn/images/stickers/default/thumb/3.png" {
		t.Fatalf("unexpected default sticker info: %+v", info0)
	}

	// 3. mapMessage sets sticker attachment and clears raw [Sticker] placeholder
	dm := model.NewUserMessage("acc", model.TMessage{
		MsgID:   "m-sticker",
		UIDFrom: "999",
		IDTo:    "acc",
		TS:      "1700000000000",
		MsgType: "chat.sticker",
		Content: model.Content{
			Other: map[string]any{
				"id":    float64(21285),
				"catId": float64(10293),
				"type":  float64(7),
			},
		},
	})
	_, mapped, ok := mapMessage(dm, false, "acc")
	if !ok || len(mapped.Attachments) != 1 || mapped.Attachments[0].Kind != "sticker" || mapped.Body != "" {
		t.Fatalf("unexpected mapped sticker message: %+v", mapped)
	}
}

func TestSupportedZaloImageExt(t *testing.T) {
	for _, ext := range []string{"png", ".JPG", "jpeg", "webp", "gif", "bmp"} {
		if !isSupportedZaloImageExt(ext) {
			t.Fatalf("expected %s to be supported", ext)
		}
	}
	for _, ext := range []string{"pdf", "exe", ""} {
		if isSupportedZaloImageExt(ext) {
			t.Fatalf("expected %s to be unsupported", ext)
		}
	}
}

func TestNormalizeAndAggregateReactions(t *testing.T) {
	if icon, emoji, ok := normalizeReactionEmoji("🎉"); !ok || icon != model.ReactionBirthday || emoji != "🎂" {
		t.Fatalf("unexpected birthday mapping: %q %q %v", icon, emoji, ok)
	}
	if icon, emoji, ok := normalizeReactionEmoji(""); !ok || icon != model.ReactionNone || emoji != "" {
		t.Fatalf("unexpected remove mapping: %q %q %v", icon, emoji, ok)
	}
	agg := aggregateReactions("acc", []reactionRow{
		{ReactorID: "0", Icon: string(model.ReactionHeart)},
		{ReactorID: "u1", Icon: string(model.ReactionKiss)},
		{ReactorID: "acc", Icon: string(model.ReactionNone)},
	})
	if len(agg) != 1 || agg[0].Emoji != "😘" || agg[0].Count != 1 || agg[0].Me {
		t.Fatalf("unexpected aggregated reactions: %+v", agg)
	}
}
