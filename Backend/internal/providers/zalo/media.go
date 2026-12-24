package zalo

import (
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"strconv"

	"github.com/amrakk/zcago/model"
)

// Zalo returns photo URLs in either an object or a JSON-encoded content string.
func zaloMediaURLs(c model.Content) (full, preview string) {
	return attachmentURLs(c, false)
}
func attachmentURLs(c model.Content, file bool) (full, preview string) {
	var root map[string]any
	if c.Other != nil {
		root = map[string]any(c.Other)
	} else if c.String != nil {
		if json.Unmarshal([]byte(*c.String), &root) != nil {
			root = map[string]any{"url": *c.String}
		}
	} else if c.Attachment != nil {
		root = map[string]any{"href": c.Attachment.Href, "thumb": c.Attachment.Thumb, "params": c.Attachment.Params}
	}
	var objects []map[string]any
	var collect func(map[string]any, int)
	collect = func(m map[string]any, depth int) {
		if m == nil || depth > 2 {
			return
		}
		objects = append(objects, m)
		for _, key := range []string{"params", "data"} {
			switch v := m[key].(type) {
			case map[string]any:
				collect(v, depth+1)
			case string:
				var nested map[string]any
				if json.Unmarshal([]byte(v), &nested) == nil {
					collect(nested, depth+1)
				}
			}
		}
	}
	collect(root, 0)
	find := func(keys []string) string {
		for _, key := range keys {
			for _, obj := range objects {
				raw, ok := obj[key].(string)
				if !ok || raw == "" {
					continue
				}
				u, err := url.Parse(raw)
				if err == nil && trustedCDN(u) {
					return raw
				}
			}
		}
		return ""
	}
	if file {
		return find([]string{"fileUrl", "fileURL", "href", "url"}), ""
	}
	full = find([]string{"hdUrl", "oriUrl", "rawUrl", "normalUrl", "fileUrl", "url", "href"})
	preview = find([]string{"thumbUrl", "previewUrl", "thumb"})
	if full == "" {
		full, preview = preview, ""
	}
	if full == preview {
		preview = ""
	}
	return full, preview
}

func zaloMediaAspectRatio(c model.Content) float64 {
	var root map[string]any
	if c.Other != nil {
		root = map[string]any(c.Other)
	} else if c.String != nil {
		_ = json.Unmarshal([]byte(*c.String), &root)
	} else if c.Attachment != nil {
		root = map[string]any{"params": c.Attachment.Params}
	}
	var objects []map[string]any
	var collect func(map[string]any, int)
	collect = func(m map[string]any, depth int) {
		if m == nil || depth > 2 {
			return
		}
		objects = append(objects, m)
		for _, key := range []string{"params", "data"} {
			switch v := m[key].(type) {
			case map[string]any:
				collect(v, depth+1)
			case string:
				var nested map[string]any
				if json.Unmarshal([]byte(v), &nested) == nil {
					collect(nested, depth+1)
				}
			}
		}
	}
	collect(root, 0)
	asFloat := func(v any) float64 {
		switch n := v.(type) {
		case float64:
			return n
		case int:
			return float64(n)
		case int64:
			return float64(n)
		case json.Number:
			f, _ := n.Float64()
			return f
		}
		return 0
	}
	pairs := [][2]string{{"width", "height"}, {"oriWidth", "oriHeight"}, {"w", "h"}}
	for _, obj := range objects {
		for _, pair := range pairs {
			w := asFloat(obj[pair[0]])
			h := asFloat(obj[pair[1]])
			if w > 0 && h > 0 {
				return w / h
			}
		}
	}
	return 0
}

// Repair cached messages when their stored metadata still contains a usable URL.
// Pages are closed before writes because the database uses a single connection.
func (s *state) repairStoredMedia(ctx context.Context, account string) {
	var after int64
	for ctx.Err() == nil {
		rows, err := s.db.QueryContext(ctx, `SELECT m.rowid,m.thread,m.message,m.data FROM zalo_message_meta m
		 JOIN zalo_messages v ON v.account=m.account AND v.thread=m.thread AND v.id=m.message
		 LEFT JOIN zalo_message_media a ON a.account=m.account AND a.thread=m.thread AND a.message=m.message
		 WHERE m.account=? AND m.rowid>? AND a.message IS NULL ORDER BY m.rowid LIMIT 200`, account, after)
		if err != nil {
			return
		}
		type entry struct {
			row              int64
			thread, id, data string
		}
		var page []entry
		for rows.Next() {
			var e entry
			if rows.Scan(&e.row, &e.thread, &e.id, &e.data) != nil {
				rows.Close()
				return
			}
			page = append(page, e)
		}
		err = rows.Err()
		rows.Close()
		if err != nil || len(page) == 0 {
			return
		}
		for _, e := range page {
			after = e.row
			var data model.TMessage
			_, typ, valid := parseThread(e.thread)
			if !valid || json.Unmarshal([]byte(e.data), &data) != nil {
				continue
			}
			group := typ == model.ThreadTypeGroup
			var msg model.Message = model.NewUserMessage(account, data)
			if group {
				msg = model.NewGroupMessage(account, model.TGroupMessage{TMessage: data})
			}
			key, mapped, ok := mapMessage(msg, group, account)
			if !ok || key != e.thread || len(mapped.Attachments) == 0 {
				continue
			}
			raw, err := json.Marshal(mapped.Attachments)
			if err != nil {
				continue
			}
			res, err := s.db.ExecContext(ctx, "INSERT OR IGNORE INTO zalo_message_media VALUES(?,?,?,?)", account, e.thread, e.id, string(raw))
			if err != nil {
				continue
			}
			if n, _ := res.RowsAffected(); n > 0 {
				_, _ = s.db.ExecContext(ctx, "UPDATE zalo_messages SET body=? WHERE account=? AND thread=? AND id=?", mapped.Body, account, e.thread, e.id)
				s.revision.Add(1)
			}
		}
	}
}

func fileAttachment(id string, c model.Content) attachment {
	raw, preview := attachmentURLs(c, true)
	f := attachment{ID: id, Kind: "file", URL: raw, PreviewURL: preview}
	data := map[string]any(c.Other)
	if c.String != nil {
		_ = json.Unmarshal([]byte(*c.String), &data)
	}
	if c.Attachment != nil {
		f.Title = c.Attachment.Title
		if data == nil {
			data = map[string]any{"params": c.Attachment.Params}
		}
	}
	for i := 0; i < 3 && data != nil; i++ {
		for _, key := range []string{"fileName", "filename", "title"} {
			if name, ok := data[key].(string); ok && name != "" {
				f.Title = name
				break
			}
		}
		for _, key := range []string{"fileSize", "size"} {
			if n, e := strconv.ParseInt(fmt.Sprint(data[key]), 10, 64); e == nil && n > 0 {
				f.FileSize = n
				break
			}
		}
		nested := data["params"]
		data = nil
		switch v := nested.(type) {
		case string:
			_ = json.Unmarshal([]byte(v), &data)
		case map[string]any:
			data = v
		}
	}
	return f
}
