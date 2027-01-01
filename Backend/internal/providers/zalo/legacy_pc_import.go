package zalo

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

// Zalo PC's legacy message databases use SQLCipher 4 and an XOR-encoded
// message column. The key is supplied by the user or the documented default.
const legacyPCDefaultKey = "de039414865b856ea650d3305b1f387f"

func legacyPCSources(root, account string) ([]string, int64, error) {
	invalid := errors.New("Invalid Zalo PC message directory")
	if account == "" || strings.Trim(account, "0123456789") != "" {
		return nil, 0, invalid
	}
	info, err := os.Lstat(root)
	if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return nil, 0, invalid
	}
	clean := filepath.Clean(root)
	candidates := []string{
		filepath.Join(clean, "Database", "_production", account, "Core", "Message"),
		filepath.Join(clean, "_production", account, "Core", "Message"),
		filepath.Join(clean, account, "Core", "Message"),
		filepath.Join(clean, "Core", "Message"),
	}
	if filepath.Base(clean) == "Message" {
		candidates = append([]string{clean}, candidates...)
	}
	if filepath.Base(clean) == "Core" {
		candidates = append([]string{filepath.Join(clean, "Message")}, candidates...)
	}
	var dir string
	for _, p := range candidates {
		st, e := os.Lstat(p)
		if e == nil && st.IsDir() && st.Mode()&os.ModeSymlink == 0 {
			dir = p
			break
		}
	}
	if dir == "" {
		return nil, 0, invalid
	}
	// Never follow a selected account's path into a different account directory.
	parts := strings.Split(filepath.ToSlash(dir), "/")
	for i, p := range parts {
		if p == "_production" && i+1 < len(parts) && parts[i+1] != account {
			return nil, 0, errors.New("History belongs to another account")
		}
	}
	realRoot, e := filepath.EvalSymlinks(clean)
	if e != nil {
		return nil, 0, invalid
	}
	realDir, e := filepath.EvalSymlinks(dir)
	if e != nil {
		return nil, 0, invalid
	}
	rel, e := filepath.Rel(realRoot, realDir)
	if e != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return nil, 0, invalid
	}
	expected, e := filepath.Rel(clean, dir)
	if e != nil || expected != rel {
		return nil, 0, invalid
	}
	entries, e := os.ReadDir(realDir)
	if e != nil {
		return nil, 0, invalid
	}
	var paths []string
	var total int64
	for _, entry := range entries {
		if !entry.Type().IsRegular() || !strings.EqualFold(filepath.Ext(entry.Name()), ".db") {
			continue
		}
		stem := strings.TrimSuffix(entry.Name(), filepath.Ext(entry.Name()))
		if _, ok := legacyThreadKey(stem, strings.HasPrefix(strings.ToLower(stem), "g")); !ok {
			continue
		}
		st, e := entry.Info()
		if e != nil || st.Size() < 4096 || st.Size() > 2<<30 {
			return nil, 0, invalid
		}
		total += st.Size()
		if total > 8<<30 || len(paths) >= 10000 {
			return nil, 0, invalid
		}
		paths = append(paths, filepath.Join(realDir, entry.Name()))
	}
	if len(paths) == 0 {
		return nil, 0, invalid
	}
	return paths, total, nil
}

func legacyPCCipherDSN(path, key string) string {
	q := url.Values{}
	q.Set("mode", "ro")
	q.Set("immutable", "1")
	q.Set("_pragma_key", key)
	q.Set("_pragma_cipher_page_size", "4096")
	return (&url.URL{Scheme: "file", Path: path, RawQuery: q.Encode()}).String()
}

func legacyPCNames(ctx context.Context, messagePath, key string) map[string]string {
	names := map[string]string{}
	path := filepath.Join(filepath.Dir(filepath.Dir(messagePath)), "Index.db")
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() < 4096 || info.Size() > 512<<20 {
		return names
	}
	db, err := sql.Open("sqlite3", legacyPCCipherDSN(path, key))
	if err != nil {
		return names
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	queries := []struct {
		sql   string
		group bool
	}{
		{"SELECT cast(userId as text),coalesce(nullif(zaloName,''),displayName,'') FROM friends_info LIMIT 200000", false},
		{"SELECT cast(userId as text),coalesce(nullif(zaloName,''),displayName,'') FROM friend LIMIT 200000", false},
		{"SELECT cast(userId as text),coalesce(displayName,'') FROM [group] LIMIT 200000", true},
	}
	for _, q := range queries {
		rows, e := db.QueryContext(ctx, q.sql)
		if e != nil {
			continue
		}
		for rows.Next() {
			var id, name string
			if rows.Scan(&id, &name) != nil || name == "" || len(name) > 1000 {
				continue
			}
			if k, ok := legacyThreadKey(id, q.group); ok {
				names[k] = name
			}
		}
		rows.Close()
	}
	return names
}

func decodeLegacyPCText(raw, key string) string {
	var text string
	if json.Unmarshal([]byte(raw), &text) == nil {
		raw = text
	}
	if key == "" {
		return raw
	}
	k := []rune(key)
	out := make([]rune, 0, len(raw))
	i := 0
	for _, r := range raw {
		v := r ^ k[i%len(k)]
		if v > 0x10ffff || v >= 0xd800 && v <= 0xdfff {
			v = r
		}
		out = append(out, v)
		i++
	}
	return string(out)
}

func legacyPCMessage(raw, key string, kind int, id string) importedHistoryRow {
	text := decodeLegacyPCText(raw, key)
	row := importedHistoryRow{Body: text}
	var value any
	if json.Unmarshal([]byte(text), &value) != nil {
		return row
	}
	if s, ok := value.(string); ok {
		row.Body = s
		return row
	}
	obj, ok := value.(map[string]any)
	if !ok {
		return row
	}
	str := func(keys ...string) string {
		for _, k := range keys {
			if s, ok := obj[k].(string); ok && s != "" {
				return s
			}
		}
		return ""
	}
	num := func(k string) int {
		switch v := obj[k].(type) {
		case float64:
			return int(v)
		case string:
			n, _ := strconv.Atoi(v)
			return n
		}
		return 0
	}
	var media []attachment
	switch {
	case kind == 4 || obj["catId"] != nil:
		sid := num("id")
		cid := num("catId")
		if sid > 0 {
			row.Body = "[Nhãn dán]"
			media = append(media, attachment{ID: strconv.Itoa(sid), Kind: "sticker", URL: stickerStaticURL(cid, sid, "")})
		}
	case kind == 2 || kind != 3 && kind != 18 && kind != 19 && (obj["oriUrl"] != nil || obj["thumbUrl"] != nil):
		row.Body = "[Hình ảnh]"
		media = append(media, attachment{ID: id, Kind: "image", URL: str("oriUrl", "normalUrl", "thumbUrl"), PreviewURL: str("thumbUrl")})
	case kind == 18:
		row.Body = "[Video]"
		media = append(media, attachment{ID: id, Kind: "video", URL: str("href", "oriUrl", "videoUrl"), PreviewURL: str("thumbUrl", "thumb")})
	case kind == 19:
		row.Body = "[Tệp]"
		media = append(media, attachment{ID: id, Kind: "file", URL: str("href", "url"), Title: str("title")})
	case kind == 3:
		row.Body = "[Tin nhắn thoại]"
		media = append(media, attachment{ID: id, Kind: "audio", URL: str("href", "url", "oriUrl")})
	default:
		if href := str("href"); safeHistoryLink(href) {
			row.Body = str("title", "description", "href")
			media = append(media, attachment{ID: id, Kind: "link", URL: href, Title: str("title"), PreviewURL: str("thumb")})
		} else if title := str("title", "description", "text"); title != "" {
			row.Body = title
		}
	}
	if len(media) > 0 {
		row.Attachments, _ = json.Marshal(media)
	}
	return row
}

func importLegacyPCFile(ctx context.Context, path, key string, names map[string]string, b *legacyBatch) error {
	db, err := sql.Open("sqlite3", legacyPCCipherDSN(path, key))
	if err != nil {
		return err
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	stem := strings.TrimSuffix(filepath.Base(path), filepath.Ext(path))
	group := strings.HasPrefix(strings.ToLower(stem), "g")
	title := stem
	if thread, ok := legacyThreadKey(stem, group); ok && names[thread] != "" {
		title = names[thread]
	}
	// SQLCipher verifies page authentication while reading. Never modify the source.
	rows, err := db.QueryContext(ctx, `SELECT coalesce(cast(msgId as text),''),coalesce(cast(cliMsgId as text),''),
 coalesce(cast(fromUid as text),''),coalesce(cast(dName as text),''),coalesce(cast(msgType as integer),0),
 coalesce(cast(sendDttm as integer),0),coalesce(cast(message as text),'') FROM message
 ORDER BY cast(sendDttm as integer),msgId`)
	if err != nil {
		return errors.New("Cannot read Zalo PC database with this key")
	}
	defer rows.Close()
	for rows.Next() {
		if err = ctx.Err(); err != nil {
			return err
		}
		var id, client, sender, name, raw string
		var kind int
		var ts int64
		if err = rows.Scan(&id, &client, &sender, &name, &kind, &ts, &raw); err != nil {
			return err
		}
		if id == "" {
			id = client
		}
		row := legacyPCMessage(raw, key, kind, id)
		if name == "" {
			if sender == "" || sender == "0" {
				name = "Tôi"
			} else {
				name = title
			}
		}
		row.Thread, row.ID, row.Sender, row.Name, row.TS, row.Outgoing = stem, id, sender, name, ts, sender == "" || sender == "0"
		if err = b.add(title, "", group, row); err != nil {
			return err
		}
	}
	return rows.Err()
}

func (s *state) importLegacyPC(ctx context.Context, path, key, account string, names map[string]string) (int, int, error) {
	b := &legacyBatch{ctx: ctx, db: s.db, account: account}
	defer func() {
		if b.tx != nil {
			_ = b.tx.Rollback()
		}
	}()
	err := importLegacyPCFile(ctx, path, key, names, b)
	if err == nil {
		if e := b.flush(); e != nil {
			b.imported -= b.count
			err = e
		}
	} else if b.tx != nil {
		_ = b.tx.Rollback()
		b.tx = nil
		b.imported -= b.count
	}
	if b.imported > 0 {
		s.revision.Add(1)
	}
	return b.imported, b.skipped, err
}
