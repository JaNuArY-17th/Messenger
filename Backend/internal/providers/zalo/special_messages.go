package zalo

import (
	"context"
	"encoding/json"
	"fmt"
	"html"
	"io"
	"log"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

const zinstantAllowedHost = "zinst-stc.zadn.vn"

var (
	seenUnknownMsgTypes sync.Map
	htmlParagraphRe     = regexp.MustCompile(`(?is)<p(?:\s[^>]*)?>(.*?)</p>`)
	htmlTagRe           = regexp.MustCompile(`(?is)<[^>]+>`)
	cssURLRe            = regexp.MustCompile(`(?i)url\(["']?(https://[^"')]+)["']?\)`)
)

func anyFloat(v any) (float64, bool) {
	switch t := v.(type) {
	case float64:
		return t, true
	case int:
		return float64(t), true
	case int64:
		return float64(t), true
	case string:
		f, err := strconv.ParseFloat(strings.TrimSpace(t), 64)
		return f, err == nil
	default:
		return 0, false
	}
}

func isValidLatLon(lat, lon float64) bool {
	if lat < -90 || lat > 90 || lon < -180 || lon > 180 {
		return false
	}
	if lat == 0 && lon == 0 {
		return false
	}
	return true
}

func parseZaloLocation(msgID, rawBody string, other map[string]any, attParams string) (attachment, string, bool) {
	check := func(m map[string]any) (attachment, string, bool) {
		if len(m) == 0 {
			return attachment{}, "", false
		}
		lat, okLat := anyFloat(m["lat"])
		lon, okLon := anyFloat(m["lo"])
		if !okLon {
			lon, okLon = anyFloat(m["lon"])
		}
		if !okLon {
			lon, okLon = anyFloat(m["lng"])
		}
		if (!okLat || !okLon) && m["params"] != nil {
			if p := richObject(m["params"]); p != nil {
				lat, okLat = anyFloat(p["lat"])
				lon, okLon = anyFloat(p["lo"])
				if !okLon {
					lon, okLon = anyFloat(p["lon"])
				}
				if title := richString(p["title"]); title != "" && richString(m["title"]) == "" {
					m["title"] = title
				}
			}
		}
		if !okLat || !okLon || !isValidLatLon(lat, lon) {
			return attachment{}, "", false
		}
		title := richString(m["title"])
		if title == "" {
			title = richString(m["address"])
		}
		if title == "" {
			title = fmt.Sprintf("%.5f, %.5f", lat, lon)
		}
		mapsURL := fmt.Sprintf("https://maps.google.com/maps?q=%.6f,%.6f&z=15", lat, lon)
		coords := fmt.Sprintf("%.6f,%.6f", lat, lon)
		return attachment{
			ID:                 msgID,
			Kind:               "location",
			URL:                mapsURL,
			Title:              title,
			PreviewDescription: coords,
		}, title, true
	}

	if att, title, ok := check(other); ok {
		return att, title, true
	}
	if strings.TrimSpace(attParams) != "" {
		if p := richObject(attParams); p != nil {
			if att, title, ok := check(p); ok {
				return att, title, true
			}
		}
	}
	trimmed := strings.TrimSpace(rawBody)
	if strings.HasPrefix(trimmed, "{") {
		if p := richObject(trimmed); p != nil {
			if att, title, ok := check(p); ok {
				return att, title, true
			}
		}
	}
	return attachment{}, "", false
}

type boardCardPart struct {
	Title  string `json:"title,omitempty"`
	Desc   string `json:"desc,omitempty"`
	Thumb  string `json:"thumb,omitempty"`
	URL    string `json:"url,omitempty"`
	Header bool   `json:"header,omitempty"`
}

func sanitizeZinstantURL(raw string) string {
	s := strings.TrimSpace(raw)
	if s == "" {
		return ""
	}
	u, err := url.Parse(s)
	if err != nil || u.Scheme != "https" || u.User != nil {
		return ""
	}
	if !strings.EqualFold(u.Hostname(), zinstantAllowedHost) {
		return ""
	}
	return u.String()
}

func parseZaloBoardCard(msgID, rawBody string, other map[string]any, msgType string) (string, attachment, bool) {
	// 1. chat.webcontent (zInstant broadcast)
	if msgType == "chat.webcontent" || msgType == "chat.webcontent.v2" {
		obj := other
		if len(obj) == 0 && strings.HasPrefix(strings.TrimSpace(rawBody), "{") {
			obj = richObject(rawBody)
		}
		if len(obj) > 0 {
			params := richObject(obj["params"])
			title := richString(obj["title"])
			if params != nil {
				if cm := richObject(params["customMsg"]); cm != nil {
					if m := richObject(cm["msg"]); m != nil {
						if vi := richString(m["vi"]); vi != "" {
							title = vi
						}
					}
				}
			}
			var pageURL string
			if params != nil {
				if pc := richObject(params["pcItem"]); pc != nil {
					pageURL = sanitizeZinstantURL(richString(pc["data_url"]))
				}
				if pageURL == "" {
					if it := richObject(params["item"]); it != nil {
						pageURL = sanitizeZinstantURL(richString(it["data_url"]))
					}
				}
			}
			if title != "" || pageURL != "" {
				return title, attachment{
					ID:          msgID,
					Kind:        "link",
					Title:       title,
					URL:         richURL(richString(obj["href"])),
					PreviewURL:  richTrustedMediaURL(richString(obj["thumb"])),
					PlayableURL: pageURL,
				}, true
			}
		}
	}

	// 2. chat.ecard (single-part card)
	if msgType == "chat.ecard" {
		obj := other
		if len(obj) == 0 && strings.HasPrefix(strings.TrimSpace(rawBody), "{") {
			obj = richObject(rawBody)
		}
		if len(obj) > 0 {
			title := richString(obj["title"])
			desc := richString(obj["description"])
			if title == "" {
				if params := richObject(obj["params"]); params != nil {
					title = richString(params["previewTxt"])
				}
			}
			href := richURL(richString(obj["href"]))
			thumb := richTrustedMediaURL(richString(obj["thumb"]))
			if title != "" || href != "" || thumb != "" {
				return title, attachment{
					ID:                 msgID,
					Kind:               "link",
					Title:              title,
					PreviewDescription: desc,
					URL:                href,
					PreviewURL:         thumb,
				}, true
			}
		}
	}

	// 3. chat.list.action (array of parts)
	trimmed := strings.TrimSpace(rawBody)
	if msgType == "chat.list.action" || (strings.HasPrefix(trimmed, "[") && strings.Contains(trimmed, "l.a.")) {
		var items []map[string]any
		if json.Unmarshal([]byte(trimmed), &items) == nil && len(items) > 0 {
			parts := make([]boardCardPart, 0, len(items))
			for idx, it := range items {
				kind := richString(it["type"])
				isHeader := idx == 0
				if kind != "" {
					isHeader = strings.HasPrefix(kind, "l.a.header")
				}
				p := boardCardPart{
					Title:  richString(it["title"]),
					Desc:   richString(it["description"]),
					Thumb:  richTrustedMediaURL(richString(it["thumb"])),
					URL:    richURL(richString(it["href"])),
					Header: isHeader,
				}
				if p.Title != "" || p.Thumb != "" || p.URL != "" {
					parts = append(parts, p)
				}
			}
			if len(parts) > 0 {
				partsJSON, _ := json.Marshal(parts)
				return parts[0].Title, attachment{
					ID:                 msgID,
					Kind:               "board",
					Title:              parts[0].Title,
					PreviewDescription: string(partsJSON),
					PreviewURL:         parts[0].Thumb,
					URL:                parts[0].URL,
				}, true
			}
		}
	}
	return "", attachment{}, false
}

func extractPhotoLayout(attParams string, other map[string]any) (string, int, int) {
	readFrom := func(m map[string]any) (string, int, int) {
		if len(m) == 0 {
			return "", 0, 0
		}
		gid := richString(m["group_layout_id"])
		if gid == "" {
			if n := anyInt(m["group_layout_id"]); n > 0 {
				gid = strconv.Itoa(n)
			}
		}
		if gid == "" {
			return "", 0, 0
		}
		idx := anyInt(m["id_in_group"])
		total := anyInt(m["total_item_in_group"])
		if total <= 1 {
			return "", 0, 0
		}
		return gid, idx, total
	}
	if strings.TrimSpace(attParams) != "" {
		if p := richObject(attParams); p != nil {
			if gid, idx, total := readFrom(p); gid != "" {
				return gid, idx, total
			}
		}
	}
	if len(other) > 0 {
		if gid, idx, total := readFrom(other); gid != "" {
			return gid, idx, total
		}
		if p := richObject(other["params"]); p != nil {
			if gid, idx, total := readFrom(p); gid != "" {
				return gid, idx, total
			}
		}
	}
	return "", 0, 0
}

func quotedAttachmentLabel(attach string) string {
	trimmed := strings.TrimSpace(attach)
	if trimmed == "" {
		return "[Message]"
	}
	var m map[string]any
	if json.Unmarshal([]byte(trimmed), &m) != nil {
		return "[Attachment]"
	}
	if hasStrictStickerFields(m) {
		return "[Sticker]"
	}
	href := richString(m["href"])
	title := richString(m["title"])
	if isZaloVoiceHost(href) {
		return "[Voice]"
	}
	if isZaloVideoURL(href) {
		return "[Video]"
	}
	if title != "" && !strings.HasPrefix(title, "http") {
		if m["oriUrl"] != nil || m["hdUrl"] != nil || m["thumb"] != nil && strings.Contains(strings.ToLower(href), "photo") {
			return "[Photo] " + title
		}
		return "[File] " + title
	}
	if href != "" || m["thumb"] != nil || m["hdUrl"] != nil || m["oriUrl"] != nil {
		return "[Photo]"
	}
	return "[Attachment]"
}

func recallTargets(rawBody string, other map[string]any) []string {
	var targets []string
	seen := make(map[string]struct{}, 4)
	add := func(v any) {
		var s string
		switch t := v.(type) {
		case json.Number:
			n := strings.TrimSpace(t.String())
			if n != "" && n != "0" {
				s = n
			}
		case float64:
			if int64(t) > 0 {
				s = strconv.FormatInt(int64(t), 10)
			}
		case int64:
			if t > 0 {
				s = strconv.FormatInt(t, 10)
			}
		case string:
			trimmed := strings.TrimSpace(t)
			if trimmed != "" && trimmed != "0" {
				s = trimmed
			}
		}
		if s != "" {
			if _, ok := seen[s]; !ok {
				seen[s] = struct{}{}
				targets = append(targets, s)
			}
		}
	}
	trimmed := strings.TrimSpace(rawBody)
	if strings.HasPrefix(trimmed, "{") {
		var m map[string]any
		dec := json.NewDecoder(strings.NewReader(trimmed))
		dec.UseNumber()
		if dec.Decode(&m) == nil && m != nil {
			add(m["globalMsgId"])
			add(m["cliMsgId"])
		}
	}
	if len(other) > 0 {
		add(other["globalMsgId"])
		add(other["cliMsgId"])
	}
	return targets
}

func logUnknownMsgType(msgType string, other map[string]any) {
	if msgType == "" {
		return
	}
	if _, loaded := seenUnknownMsgTypes.LoadOrStore(msgType, struct{}{}); loaded {
		return
	}
	keys := make([]string, 0, len(other))
	for k := range other {
		keys = append(keys, k)
	}
	log.Printf("[zalo] unsupported msgType=%q keys=%v", msgType, keys)
}

func parseZaloPoll(rawBody string, other map[string]any) *pollContent {
	m := other
	if len(m) == 0 && strings.HasPrefix(strings.TrimSpace(rawBody), "{") {
		m = richObject(rawBody)
	}
	if len(m) == 0 {
		return nil
	}
	pollID := int64(anyInt(m["poll_id"]))
	if pollID <= 0 {
		pollID = int64(anyInt(m["pollId"]))
	}
	question := richString(m["question"])
	if question == "" {
		question = richString(m["title"])
	}
	if pollID <= 0 && question == "" {
		return nil
	}
	var opts []pollOptionContent
	if rawOpts, ok := m["options"].([]any); ok {
		for idx, item := range rawOpts {
			if om, ok := item.(map[string]any); ok {
				oid := int64(anyInt(om["option_id"]))
				if oid <= 0 {
					oid = int64(anyInt(om["id"]))
				}
				if oid <= 0 {
					oid = int64(idx + 1)
				}
				text := richString(om["content"])
				if text == "" {
					text = richString(om["text"])
				}
				votes := anyInt(om["votes"])
				if votes == 0 {
					votes = anyInt(om["voteCount"])
				}
				voted, _ := om["voted"].(bool)
				if text != "" {
					opts = append(opts, pollOptionContent{ID: oid, Text: text, VoteCount: votes, Voted: voted})
				}
			}
		}
	}
	return &pollContent{PollID: pollID, Question: question, Options: opts}
}

func extractZinstantSummary(htmlBody string) (string, string) {
	banner := ""
	for _, m := range cssURLRe.FindAllStringSubmatch(htmlBody, 12) {
		candidate := m[1]
		low := strings.ToLower(candidate)
		if strings.Contains(low, "icon") || strings.Contains(low, "font") || strings.Contains(low, "logo") || strings.HasSuffix(low, ".woff2") || strings.HasSuffix(low, ".ttf") {
			continue
		}
		if parsed, err := url.Parse(candidate); err == nil && trustedCDN(parsed) {
			banner = candidate
			break
		}
	}
	section := htmlBody
	if idx := strings.Index(htmlBody, `id="messages"`); idx >= 0 {
		section = htmlBody[idx:]
	}
	if end := strings.Index(section, `id="buttons"`); end > 0 {
		section = section[:end]
	}
	matches := htmlParagraphRe.FindAllStringSubmatch(section, 20)
	paragraphs := make([]string, 0, len(matches))
	totalChars := 0
	for _, m := range matches {
		cleaned := strings.Join(strings.Fields(html.UnescapeString(htmlTagRe.ReplaceAllString(m[1], " "))), " ")
		if cleaned == "" {
			continue
		}
		paragraphs = append(paragraphs, cleaned)
		totalChars += len([]rune(cleaned))
		if totalChars > 900 {
			break
		}
	}
	return strings.Join(paragraphs, "\n"), banner
}

func (s *state) fetchZinstantSummary(w http.ResponseWriter, r *http.Request) {
	rawURL := sanitizeZinstantURL(r.URL.Query().Get("url"))
	if rawURL == "" {
		http.Error(w, "Invalid zinstant URL", 400)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		http.Error(w, "Invalid request", 400)
		return
	}
	client := &http.Client{
		Timeout: 20 * time.Second,
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	resp, err := client.Do(req)
	if err != nil || resp.StatusCode != 200 {
		if resp != nil {
			_ = resp.Body.Close()
		}
		http.Error(w, "Failed to load broadcast", 502)
		return
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		http.Error(w, "Failed to read broadcast", 502)
		return
	}
	text, banner := extractZinstantSummary(string(body))
	httpapi.WriteJSON(w, map[string]string{
		"text":      text,
		"bannerURL": banner,
	})
}
