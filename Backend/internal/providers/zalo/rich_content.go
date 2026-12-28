package zalo

import (
	"database/sql"
	"encoding/json"
	"net/url"
	"strconv"
	"strings"

	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/domain"
)

func richTrustedMediaURL(raw string) string {
	s := strings.TrimSpace(raw)
	if s == "" {
		return ""
	}
	u, err := url.Parse(s)
	if err != nil || !trustedCDN(u) {
		return ""
	}
	return s
}

func richAspectRatio(params map[string]any) float64 {
	num := func(v any) float64 {
		switch x := v.(type) {
		case float64:
			return x
		case string:
			f, _ := strconv.ParseFloat(x, 64)
			return f
		default:
			return 0
		}
	}
	w, h := num(params["width"]), num(params["height"])
	if w > 0 && h > 0 {
		return w / h
	}
	return 0
}

func isZaloVoiceHost(rawURL string) bool {
	u, err := url.Parse(strings.TrimSpace(rawURL))
	if err != nil {
		return false
	}
	return strings.Contains(strings.ToLower(u.Hostname()), "voice")
}

func isZaloFileCard(obj, params map[string]any) bool {
	if params != nil && (params["fileSize"] != nil || params["fileUrl"] != nil || params["fileExt"] != nil) {
		return true
	}
	href := strings.ToLower(richString(obj["href"]))
	if href == "" && params != nil {
		href = strings.ToLower(richString(params["href"]))
	}
	if u, err := url.Parse(href); err == nil {
		host := strings.ToLower(u.Hostname())
		if host == "dlmd.me" || host == "dlfl.vn" || strings.HasPrefix(host, "f") && (strings.HasSuffix(host, ".zadn.vn") || strings.HasSuffix(host, ".zdn.vn")) {
			return true
		}
	}
	title := strings.ToLower(richString(obj["title"]))
	for _, ext := range []string{".pdf", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx", ".zip", ".rar", ".7z"} {
		if strings.HasSuffix(title, ext) || strings.HasSuffix(href, ext) {
			return true
		}
	}
	return false
}

func isZaloVideoURL(rawURL string) bool {
	u, err := url.Parse(strings.TrimSpace(rawURL))
	if err != nil {
		return false
	}
	host := strings.ToLower(u.Hostname())
	if strings.HasPrefix(host, "video-") || strings.Contains(host, ".video") {
		return true
	}
	path := strings.ToLower(u.Path)
	for _, ext := range []string{".mp4", ".mov", ".m4v", ".webm", ".3gp"} {
		if strings.HasSuffix(path, ext) {
			return true
		}
	}
	return false
}

func parseZaloActionListNotice(obj, params map[string]any) (string, bool) {
	msgObj := richObject(params["msg"])
	tpl := richString(msgObj["vi"])
	if tpl == "" {
		tpl = richString(msgObj["en"])
	}
	if tpl == "" {
		return "", false
	}
	if hl, ok := params["highLightsV2"].([]any); ok {
		for i, item := range hl {
			m, ok := item.(map[string]any)
			if !ok {
				continue
			}
			dpn := richString(m["dpn"])
			if dpn == "" {
				dpn = richString(m["name"])
			}
			if dpn != "" {
				tpl = strings.ReplaceAll(tpl, "%"+strconv.Itoa(i+1)+"$s", dpn)
			}
		}
	}
	return tpl, true
}

func parseZaloMembershipNotice(obj map[string]any) (string, bool) {
	act := richString(obj["act"])
	ev := richObject(obj["eventInfo"])
	if act == "" || ev == nil {
		return "", false
	}
	src := richObject(ev["source"])
	actor := richString(src["dName"])
	if actor == "" {
		actor = "Ai đó"
	}
	var names []string
	if updates, ok := ev["updateMembers"].([]any); ok {
		for _, u := range updates {
			if m, ok := u.(map[string]any); ok {
				if dpn := richString(m["dName"]); dpn != "" {
					names = append(names, dpn)
				}
			}
		}
	}
	target := strings.Join(names, ", ")
	switch act {
	case "join", "add":
		if target != "" {
			return actor + " đã thêm " + target + " vào nhóm", true
		}
		return actor + " đã tham gia nhóm", true
	case "leave":
		return actor + " đã rời khỏi nhóm", true
	case "remove":
		if target != "" {
			return actor + " đã mời " + target + " ra khỏi nhóm", true
		}
	}
	return "", false
}

// parseZaloRich recognizes Zalo's structured cards (news lists, OA notices,
// photo JSON, recommended.link JSON). Ordinary user-authored JSON stays text.
func parseZaloRich(raw string) (string, []attachment, bool) {
	if len(raw) > 1<<20 {
		return "", nil, false
	}
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return "", nil, false
	}
	var entries []map[string]any
	if raw[0] == '[' {
		if json.Unmarshal([]byte(raw), &entries) != nil || len(entries) == 0 || len(entries) > 100 {
			return "", nil, false
		}
		first, _ := entries[0]["type"].(string)
		if !strings.HasPrefix(first, "l.a.header.") && !strings.HasPrefix(first, "l.a.child.") {
			return "", nil, false
		}
	} else if raw[0] == '{' {
		var obj map[string]any
		if json.Unmarshal([]byte(raw), &obj) != nil {
			return "", nil, false
		}
		action := richString(obj["action"])
		params := richObject(obj["params"])

		// Some imported histories store sticker payloads without a message type.
		// Require explicit sticker fields to avoid treating arbitrary IDs as stickers.
		if info, ok := parseStrictStickerMap(obj); ok {
			return "", []attachment{stickerAttachment("zalo-sticker-0", info)}, true
		}

		// 0a) Zalo contact card: action == "recommened.user" (note Zalo's typo).
		if action == "recommened.user" {
			name := richString(obj["title"])
			uid := richString(obj["params"])
			if uid == "" && params != nil {
				uid = richString(params["userId"])
			}
			descObj := richObject(obj["description"])
			qrURL := ""
			if descObj != nil {
				qrURL = richURL(richString(descObj["qrCodeUrl"]))
			}
			thumb := richTrustedMediaURL(richString(obj["thumb"]))
			if uid != "" || name != "" {
				if name == "" {
					name = uid
				}
				return "", []attachment{{
					ID:                 uid,
					Kind:               "zalo_contact",
					URL:                qrURL,
					Title:              name,
					PreviewURL:         thumb,
					PreviewDescription: uid,
				}}, true
			}
		}

		// 0b) Zalo call card: recommened.calltime / recommened.misscall.
		if action == "recommened.calltime" || action == "recommened.misscall" {
			isVideo := false
			var dur int64
			var reason int
			if params != nil {
				if ct, ok := params["calltype"].(float64); ok && ct == 1 {
					isVideo = true
				}
				if d, ok := params["duration"].(float64); ok && d > 0 {
					dur = int64(d)
				}
				if r, ok := params["reason"].(float64); ok {
					reason = int(r)
				}
			}
			missed := action == "recommened.misscall" || dur == 0
			kindLabel := "Cuộc gọi thoại"
			if isVideo {
				kindLabel = "Cuộc gọi video"
			}
			status := kindLabel
			if missed {
				if reason == 3 {
					status = kindLabel + " · Đã từ chối"
				} else {
					status = kindLabel + " nhỡ"
				}
			} else if dur > 0 {
				status = kindLabel + " · " + formatDuration(dur)
			}
			mediaKind := "audio"
			if isVideo {
				mediaKind = "video"
			}
			return "", []attachment{{
				ID:                 mediaKind,
				Kind:               "zalo_call",
				URL:                "",
				Title:              status,
				FileSize:           dur,
				PreviewDescription: action,
			}}, true
		}

		// 0c) Zalo system notices: msginfo.actionlist, vote, msgType -4 membership.
		if action == "msginfo.actionlist" && params != nil {
			if notice, ok := parseZaloActionListNotice(obj, params); ok {
				return notice, nil, true
			}
		}
		if action == "vote" {
			q := richString(obj["question"])
			if q == "" && params != nil {
				q = richString(params["question"])
			}
			if q == "" && params != nil {
				if msgObj := richObject(params["msg"]); msgObj != nil {
					q = richString(msgObj["vi"])
				}
			}
			if q != "" {
				return "[Bình chọn: " + q + "]", nil, true
			}
		}
		if notice, ok := parseZaloMembershipNotice(obj); ok {
			return notice, nil, true
		}

		// 1) Zalo recommended.link / recommened.link card (note Zalo's typo in outgoing messages).
		if action == "recommended.link" || action == "recommened.link" {
			href := richURL(richString(obj["href"]))
			if href == "" {
				href = richURL(richString(obj["url"]))
			}
			if href == "" {
				href = richURL(richString(params["href"]))
			}
			if href != "" {
				title := richString(params["mediaTitle"])
				if title == "" {
					title = richString(obj["title"])
				}
				if title == "" {
					title = richString(params["src"])
				}
				if title == "" {
					title = href
				}
				thumb := richURL(richString(obj["thumb"]))
				if thumb == "" {
					thumb = richURL(richString(params["thumb"]))
				}
				desc := richString(obj["description"])
				if desc == title {
					desc = ""
				}
				return "", []attachment{{
					ID:                 "zalo-link-0",
					Kind:               "link",
					URL:                href,
					Title:              title,
					PreviewURL:         thumb,
					PreviewDescription: desc,
				}}, true
			}
		}

		// 1b) Zalo shared file JSON object (must be checked BEFORE generic link/photo to keep PDF/DOCX/ZIP out of Links tab).
		if isZaloFileCard(obj, params) {
			fileURL := richURL(richString(obj["href"]))
			if fileURL == "" && params != nil {
				fileURL = richURL(richString(params["fileUrl"]))
			}
			if fileURL == "" && params != nil {
				fileURL = richURL(richString(params["href"]))
			}
			if fileURL != "" {
				fileName := richString(obj["title"])
				if fileName == "" && params != nil {
					fileName = richString(params["fileName"])
				}
				if fileName == "" {
					fileName = "Attachment"
				}
				var fsize int64
				if params != nil {
					fsize = int64(anyInt(params["fileSize"]))
				}
				kind := "file"
				if isZaloVideoURL(fileURL) {
					kind = "video"
				}
				return "", []attachment{{
					ID:       "zalo-file-0",
					Kind:     kind,
					URL:      fileURL,
					Title:    fileName,
					FileSize: fsize,
				}}, true
			}
		}

		// 2) Zalo photo/video/media JSON object (from .zl.zip backup or sync, both top-level & params).
		if (params == nil || (params["fileUrl"] == nil && params["fileExt"] == nil)) && (!isZaloFileCard(obj, params) || isZaloVideoURL(richTrustedMediaURL(richString(obj["oriUrl"]))) || isZaloVideoURL(richTrustedMediaURL(richString(params["oriUrl"])))) {
			var full, preview string
			candidates := []string{
				richString(obj["oriUrl"]),
				richString(obj["hdUrl"]),
				richString(obj["hd"]),
				richString(obj["normalUrl"]),
				richString(obj["thumbUrl"]),
			}
			if params != nil {
				candidates = append(candidates,
					richString(params["oriUrl"]),
					richString(params["hdUrl"]),
					richString(params["hd"]),
					richString(params["normalUrl"]),
					richString(params["thumbUrl"]),
				)
			}
			for _, candidate := range candidates {
				if u := richTrustedMediaURL(candidate); u != "" {
					if full == "" {
						full = u
					} else if preview == "" && u != full {
						preview = u
					}
				}
			}
			if full != "" {
				durMs := anyInt(obj["duration"])
				if durMs == 0 && params != nil {
					durMs = anyInt(params["duration"])
				}
				kind := "image"
				if durMs > 0 || isZaloVideoURL(full) {
					kind = "video"
				}
				ratio := richAspectRatio(params)
				if ratio == 0 {
					ratio = richAspectRatio(obj)
				}
				caption := richString(obj["title"])
				if caption == full || strings.HasPrefix(caption, "http") {
					caption = ""
				}
				return caption, []attachment{{
					ID:          "zalo-photo-0",
					Kind:        kind,
					URL:         full,
					PreviewURL:  preview,
					AspectRatio: ratio,
					DurationMs:  durMs,
				}}, true
			}
		}

		// 3) Zalo OA bundle_data.post card.
		item := richObject(params["item"])
		bundle := richObject(item["bundle_data"])
		post := richObject(bundle["post"])
		if post != nil && (item["zinstantdata_id"] != nil || item["bundle_data"] != nil) {
			entries = []map[string]any{post}
		} else {
			// 4) OA fallback: customMsg.msg.vi when bundle_data.post is missing.
			custom := richObject(item["customMsg"])
			if custom == nil {
				custom = richObject(params["customMsg"])
			}
			if custom == nil {
				custom = richObject(obj["customMsg"])
			}
			msgObj := richObject(custom["msg"])
			vi := richString(msgObj["vi"])
			if vi == "" {
				vi = richString(msgObj["en"])
			}
			if vi == "" {
				return "", nil, false
			}
			return vi, nil, true
		}
	} else {
		return "", nil, false
	}
	title := ""
	cards := []attachment{}
	var descriptions []string
	for _, e := range entries {
		t := richString(e["title"])
		desc := richString(e["description"])
		if t == "" {
			t = desc
		}
		if t == "" {
			continue
		}
		if title == "" {
			title = t
		}
		if desc != "" && desc != t {
			descriptions = append(descriptions, desc)
		}
		href := richURL(richString(e["href"]))
		if href == "" {
			href = richURL(richString(e["url"]))
		}
		if href != "" {
			thumb := richURL(richString(e["thumb"]))
			if thumb == "" {
				thumb = richURL(richString(e["thumbnail"]))
			}
			cards = append(cards, attachment{Compact: len(cards) > 0, ID: "zalo-card-" + strconv.Itoa(len(cards)), Kind: "link", URL: href, Title: t, PreviewURL: thumb, PreviewDescription: desc})
		} else if len(entries) > 1 && t != title {
			descriptions = append(descriptions, t)
		}
	}
	if title == "" {
		return "", nil, false
	}
	if len(cards) == 0 && len(descriptions) > 0 {
		title += "\n" + strings.Join(descriptions, "\n")
	}
	return title, cards, true
}

func richObject(v any) map[string]any {
	for i := 0; i < 4; i++ {
		switch x := v.(type) {
		case map[string]any:
			return x
		case string:
			if len(x) > 1<<20 || json.Unmarshal([]byte(x), &v) != nil {
				return nil
			}
		default:
			return nil
		}
	}
	return nil
}

func richString(v any) string { s, _ := v.(string); return strings.TrimSpace(s) }

func richURL(s string) string {
	u, e := url.Parse(s)
	if e != nil || (u.Scheme != "https" && u.Scheme != "http") || u.Hostname() == "" || u.User != nil {
		return ""
	}
	return s
}

// repairRichMessage updates recognized rich messages (never recalled) and their
// derived media/FTS/snippet data. Outgoing messages are updated only for Zalo
// photo/recommended.link cards so outgoing OA/news-list JSON stays untouched.
func repairRichMessage(tx *sql.Tx, account, thread, id, raw string) (bool, error) {
	title, cards, ok := parseZaloRich(raw)
	if !ok {
		return false, nil
	}
	var old string
	var recalled, outgoing bool
	var ts int64
	if err := tx.QueryRow("SELECT body,recalled,outgoing,ts FROM zalo_messages WHERE account=? AND thread=? AND id=?", account, thread, id).Scan(&old, &recalled, &outgoing, &ts); err != nil {
		return false, err
	}
	if recalled {
		return false, nil
	}
	if outgoing {
		allowOutgoing := len(cards) == 1 && (cards[0].ID == "zalo-photo-0" || cards[0].ID == "zalo-link-0" || cards[0].Kind == "zalo_contact" || cards[0].Kind == "zalo_call" || cards[0].Kind == "sticker")
		if !allowOutgoing {
			return false, nil
		}
	}
	if _, err := tx.Exec("CREATE TABLE IF NOT EXISTS zalo_rich_source(account TEXT,thread TEXT,id TEXT,raw TEXT NOT NULL,PRIMARY KEY(account,thread,id))"); err != nil {
		return false, err
	}
	if _, err := tx.Exec("INSERT OR IGNORE INTO zalo_rich_source VALUES(?,?,?,?)", account, thread, id, raw); err != nil {
		return false, err
	}

	if len(cards) == 1 && cards[0].Kind == "sticker" && cards[0].ID == "zalo-sticker-0" {
		cards[0].ID = id
	}

	displayBody := title
	snippet := title
	if len(cards) > 0 {
		if cards[0].Kind == "image" {
			if snippet == "" {
				snippet = "[Photo]"
			}
		} else {
			if displayBody != "" && cards[0].Title != "" {
				displayBody = cards[0].Title
			}
			if cards[0].Title != "" {
				snippet = cards[0].Title
			} else if snippet == "" {
				if label := domain.MediaPreviewLabel(cards[0].Kind, cards[0].Title); label != "" {
					snippet = label
				}
			}
		}
	}
	if _, err := tx.Exec("UPDATE zalo_messages SET body=? WHERE account=? AND thread=? AND id=?", displayBody, account, thread, id); err != nil {
		return false, err
	}
	if len(cards) > 0 {
		data, err := json.Marshal(cards)
		if err != nil {
			return false, err
		}
		if _, err = tx.Exec("INSERT OR REPLACE INTO zalo_message_media VALUES(?,?,?,?)", account, thread, id, string(data)); err != nil {
			return false, err
		}
	}
	if _, err := tx.Exec("DELETE FROM zalo_messages_fts WHERE account=? AND thread=? AND id=?", account, thread, id); err == nil {
		searchText := snippet
		for _, card := range cards {
			if card.Title != "" && card.Title != snippet {
				searchText += "\n" + card.Title
			}
		}
		if searchText != "" {
			_, _ = tx.Exec("INSERT INTO zalo_messages_fts(account,thread,id,body) VALUES(?,?,?,?)", account, thread, id, searchText)
		}
	}
	_, err := tx.Exec("UPDATE zalo_threads SET snippet=? WHERE account=? AND id=? AND updated=? AND snippet=?", snippet, account, thread, ts, old)
	return true, err
}

func migrateZaloRichHistory(db *sql.DB) error {
	if _, err := db.Exec("CREATE TABLE IF NOT EXISTS zalo_migrations(name TEXT PRIMARY KEY); CREATE TABLE IF NOT EXISTS zalo_rich_source(account TEXT,thread TEXT,id TEXT,raw TEXT NOT NULL,PRIMARY KEY(account,thread,id))"); err != nil {
		return err
	}
	if err := runRichMigration(db, "rich-v1", false); err != nil {
		return err
	}
	if err := runRichMigration(db, "rich-v2", false); err != nil {
		return err
	}
	if err := runRichMigration(db, "rich-v3", true); err != nil {
		return err
	}
	if err := runRichMigration(db, "rich-v4", true); err != nil {
		return err
	}
	if err := runRichMigration(db, "rich-v5", true); err != nil {
		return err
	}
	if err := runRichMigration(db, "rich-v6", true); err != nil {
		return err
	}
	return runRichMigration(db, "rich-v7", true)
}

func runRichMigration(db *sql.DB, name string, includeOutgoing bool) error {
	var done int
	if err := db.QueryRow("SELECT count(*) FROM zalo_migrations WHERE name=?", name).Scan(&done); err != nil {
		return err
	}
	if done > 0 {
		return nil
	}
	type candidate struct{ account, thread, id, body, meta, src string }
	var all []candidate
	outFilter := "AND m.outgoing=0"
	if includeOutgoing {
		outFilter = ""
	}
	rows, err := db.Query(`SELECT m.account,m.thread,m.id,m.body,coalesce(z.data,''),coalesce(s.raw,'') FROM zalo_messages m LEFT JOIN zalo_message_meta z ON z.account=m.account AND z.thread=m.thread AND z.message=m.id LEFT JOIN zalo_rich_source s ON s.account=m.account AND s.thread=m.thread AND s.id=m.id WHERE m.recalled=0 ` + outFilter + ` AND (substr(ltrim(m.body),1,1) IN ('[','{') OR z.data LIKE '%bundle_data%' OR z.data LIKE '%customMsg%' OR z.data LIKE '%recommended.link%' OR z.data LIKE '%recommened.%' OR z.data LIKE '%msginfo.actionlist%' OR z.data LIKE '%l.a.header%' OR z.data LIKE '%l.a.child%' OR z.data LIKE '%oriUrl%' OR z.data LIKE '%fileSize%' OR z.data LIKE '%catId%' OR z.data LIKE '%cateId%' OR z.data LIKE '%stickerId%' OR s.raw<>'')`)
	if err != nil {
		return err
	}
	for rows.Next() {
		var c candidate
		if err = rows.Scan(&c.account, &c.thread, &c.id, &c.body, &c.meta, &c.src); err != nil {
			rows.Close()
			return err
		}
		all = append(all, c)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	for start := 0; start < len(all); start += 250 {
		end := min(start+250, len(all))
		tx, e := db.Begin()
		if e != nil {
			return e
		}
		for _, c := range all[start:end] {
			raw := c.src
			if _, _, ok := parseZaloRich(raw); !ok {
				raw = c.body
			}
			if _, _, ok := parseZaloRich(raw); !ok {
				var meta map[string]json.RawMessage
				if json.Unmarshal([]byte(c.meta), &meta) == nil {
					cand := string(meta["content"])
					var decoded string
					if json.Unmarshal([]byte(cand), &decoded) == nil {
						cand = decoded
					}
					if _, _, ok := parseZaloRich(cand); ok {
						raw = cand
					}
				}
			}
			if _, e = repairRichMessage(tx, c.account, c.thread, c.id, raw); e != nil {
				tx.Rollback()
				return e
			}
		}
		if e = tx.Commit(); e != nil {
			return e
		}
	}
	// Repair any stale thread snippet that still holds raw JSON.
	type snippetRow struct{ account, id, snippet string }
	var stale []snippetRow
	sRows, err := db.Query("SELECT account,id,snippet FROM zalo_threads WHERE substr(ltrim(snippet),1,1) IN ('[','{')")
	if err == nil {
		for sRows.Next() {
			var r snippetRow
			if sRows.Scan(&r.account, &r.id, &r.snippet) == nil {
				stale = append(stale, r)
			}
		}
		sRows.Close()
		if len(stale) > 0 {
			if tx, e := db.Begin(); e == nil {
				for _, r := range stale {
					var latestBody, latestMedia string
					if tx.QueryRow(`SELECT m.body, coalesce(v.attachments,'') FROM zalo_messages m LEFT JOIN zalo_message_media v ON v.account=m.account AND v.thread=m.thread AND v.message=m.id WHERE m.account=? AND m.thread=? ORDER BY m.ts DESC, m.id DESC LIMIT 1`, r.account, r.id).Scan(&latestBody, &latestMedia) == nil {
						next := latestBody
						if title, cards, ok := parseZaloRich(next); ok {
							next = title
							if next == "" && len(cards) > 0 {
								if cards[0].Title != "" {
									next = cards[0].Title
								} else if label := domain.MediaPreviewLabel(cards[0].Kind, cards[0].Title); label != "" {
									next = label
								}
							} else if len(cards) > 0 && cards[0].Title != "" {
								next = cards[0].Title
							}
						} else if next == "" && latestMedia != "" {
							var atts []attachment
							if json.Unmarshal([]byte(latestMedia), &atts) == nil && len(atts) > 0 {
								if label := domain.MediaPreviewLabel(atts[0].Kind, atts[0].Title); label != "" {
									next = label
								}
							}
						}
						if next != "" && !strings.HasPrefix(strings.TrimSpace(next), "{") && !strings.HasPrefix(strings.TrimSpace(next), "[") {
							_, _ = tx.Exec("UPDATE zalo_threads SET snippet=? WHERE account=? AND id=? AND snippet=?", next, r.account, r.id, r.snippet)
						}
					}
				}
				_ = tx.Commit()
			}
		}
	}
	_, err = db.Exec("INSERT OR IGNORE INTO zalo_migrations VALUES(?)", name)
	return err
}

func parseZaloRichContentFromMessage(m model.Message) (string, []attachment, bool) {
	d, ok := messageData(m)
	if !ok {
		return "", nil, false
	}
	raw, err := json.Marshal(d.Content)
	if err != nil {
		return "", nil, false
	}
	var str string
	if json.Unmarshal(raw, &str) == nil {
		raw = []byte(str)
	}
	return parseZaloRich(string(raw))
}
