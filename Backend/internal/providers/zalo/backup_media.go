package zalo

import (
	"archive/tar"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

const maxBackupMediaFile int64 = 1024 * 1024 * 1024
const maxBackupMediaTotal int64 = 20 * 1024 * 1024 * 1024
const maxBackupMediaEntries = 100000

type backupMediaRow struct {
	thread, id, kind, local, name string
	timestamp                     int64
}
type backupMediaFile struct{ relative, location string }
type backupMediaImport struct {
	root    string
	files   []backupMediaFile
	rows    []backupMediaRow
	bytes   int64
	seen    int
	created map[string]bool
	linked  map[string]bool
}

func backupMediaRelative(name string) (string, bool) {
	if len(name) > 1024 || strings.ContainsAny(name, "\\\x00") || strings.HasPrefix(name, "/") {
		return "", false
	}
	_, relative, ok := strings.Cut(name, "ZaloDownloads/")
	if !ok || !strings.HasPrefix(relative, "resource/") || path.Clean(relative) != relative {
		return "", false
	}
	parts := strings.Split(relative, "/")
	if len(parts) != 4 || parts[3] == "" {
		return "", false
	}
	for _, part := range parts {
		if part == "" || strings.HasPrefix(part, ".") {
			return "", false
		}
	}
	switch parts[2] {
	case "picture", "photo", "image", "video", "file":
		return relative, true
	}
	return "", false
}

func newBackupMediaImport(root, account string) *backupMediaImport {
	if root == "" || account == "" {
		return &backupMediaImport{}
	}
	hash := sha256.Sum256([]byte(account))
	return &backupMediaImport{root: filepath.Join(root, hex.EncodeToString(hash[:])), created: make(map[string]bool), linked: make(map[string]bool)}
}

// Copy regular resource entries to content-addressed files without overwriting.
func (m *backupMediaImport) extract(h *tar.Header, r io.Reader) error {
	relative, ok := backupMediaRelative(h.Name)
	if !ok || m.root == "" || (h.Typeflag != tar.TypeReg && h.Typeflag != tar.TypeRegA) || h.Size <= 0 || h.Size > maxBackupMediaFile {
		return nil
	}
	m.seen++
	if m.seen > maxBackupMediaEntries || h.Size > maxBackupMediaTotal-m.bytes {
		return errors.New("backup media exceeds import limit")
	}
	for _, dir := range []string{filepath.Dir(m.root), m.root} {
		if err := os.Mkdir(dir, 0700); err != nil && !os.IsExist(err) {
			return err
		}
		info, err := os.Lstat(dir)
		if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
			return errors.New("invalid backup media directory")
		}
	}
	resolved, err := filepath.EvalSymlinks(m.root)
	if err != nil {
		return errors.New("invalid backup media directory")
	}
	m.root = resolved
	f, err := os.CreateTemp(m.root, ".import-")
	if err != nil {
		return err
	}
	temp := f.Name()
	defer os.Remove(temp)
	hash := sha256.New()
	n, copyErr := io.CopyN(io.MultiWriter(f, hash), r, h.Size)
	closeErr := f.Close()
	if copyErr != nil {
		return copyErr
	}
	if closeErr != nil {
		return closeErr
	}
	m.bytes += n
	ext := strings.ToLower(path.Ext(relative))
	if len(ext) > 11 || strings.Trim(ext, ".abcdefghijklmnopqrstuvwxyz0123456789") != "" {
		ext = ""
	}
	dest := filepath.Join(m.root, hex.EncodeToString(hash.Sum(nil))+ext)
	if err := os.Link(temp, dest); err != nil {
		if !os.IsExist(err) {
			return err
		}
	} else {
		m.created[dest] = true
	}
	if info, err := os.Lstat(dest); err != nil || !info.Mode().IsRegular() {
		return errors.New("invalid imported media file")
	}
	m.files = append(m.files, backupMediaFile{relative, dest})
	return nil
}

func (m *backupMediaImport) cleanup() {
	for file := range m.created {
		if !m.linked[file] {
			_ = os.Remove(file)
		}
	}
}

func backupMediaKind(code, typ string) string {
	switch {
	case code == "2" || strings.HasPrefix(typ, "chat.photo"):
		return "image"
	case code == "18" || strings.HasPrefix(typ, "chat.video"):
		return "video"
	case code == "19" || typ == "chat.file" || typ == "chat.share.file":
		return "file"
	}
	return ""
}

func backupMediaName(body string) string {
	var meta map[string]any
	if json.Unmarshal([]byte(body), &meta) == nil {
		for _, key := range []string{"link_title", "fileName", "filename"} {
			if name, ok := meta[key].(string); ok && validBackupMediaName(name) {
				return name
			}
		}
	}
	name := strings.TrimSpace(strings.TrimPrefix(body, "[Tập tin]"))
	if validBackupMediaName(name) && strings.HasPrefix(body, "[Tập tin]") {
		return name
	}
	return ""
}

func validBackupMediaName(name string) bool {
	return name != "" && len(name) <= 255 && !strings.ContainsAny(name, "/\\\x00") && name != "." && name != ".."
}

func backupLocalPath(raw string) string {
	_, relative, ok := strings.Cut(strings.ReplaceAll(raw, "\\", "/"), "ZaloDownloads/")
	if !ok {
		return ""
	}
	normalized, ok := backupMediaRelative("ZaloDownloads/" + relative)
	if !ok {
		return ""
	}
	return normalized
}

// Match explicit paths first, then unique nearest time within the export window.
func (m *backupMediaImport) links() map[[2]string]string {
	links := make(map[[2]string]string)
	used := make([]bool, len(m.files))
	byPath := make(map[string]int, len(m.files))
	for i, f := range m.files {
		if _, exists := byPath[f.relative]; exists {
			byPath[f.relative] = -1
		} else {
			byPath[f.relative] = i
		}
	}
	for _, row := range m.rows {
		if row.local == "" {
			continue
		}
		if i, ok := byPath[row.local]; ok && i >= 0 && !used[i] && backupResourceThread(row.local) == row.thread {
			links[[2]string{row.thread, row.id}] = m.files[i].location
			used[i] = true
		}
	}
	pools := make(map[[2]string][]int)
	for i, row := range m.rows {
		pools[[2]string{row.thread, row.kind}] = append(pools[[2]string{row.thread, row.kind}], i)
	}
	for key, pool := range pools {
		sort.Slice(pool, func(i, j int) bool { return m.rows[pool[i]].timestamp < m.rows[pool[j]].timestamp })
		pools[key] = pool
	}
	order := make([]int, len(m.files))
	for i := range order {
		order[i] = i
	}
	sort.Slice(order, func(i, j int) bool { return m.files[order[i]].relative < m.files[order[j]].relative })
	for _, i := range order {
		if used[i] {
			continue
		}
		parts := strings.Split(m.files[i].relative, "/")
		if len(parts) != 4 {
			continue
		}
		thread := backupResourceThread(m.files[i].relative)
		kind := ""
		switch parts[2] {
		case "picture", "photo", "image":
			kind = "image"
		case "video":
			kind = "video"
		case "file":
			kind = "file"
		}
		sent, err := strconv.ParseInt(strings.SplitN(parts[3], "_", 2)[0], 10, 64)
		if err != nil || sent <= 0 {
			continue
		}
		best, distance, ambiguous := -1, int64(1<<62), false
		pool := pools[[2]string{thread, kind}]
		start := sort.Search(len(pool), func(i int) bool { return m.rows[pool[i]].timestamp >= sent-5000 })
		for _, j := range pool[start:] {
			row := m.rows[j]
			if row.timestamp > sent+180000 {
				break
			}
			if row.thread != thread || row.kind != kind || links[[2]string{row.thread, row.id}] != "" || row.timestamp <= 0 {
				continue
			}
			delta := row.timestamp - sent
			if delta < -5000 || delta > 180000 {
				continue
			}
			if delta < 0 {
				delta = -delta
			}
			if delta < distance {
				best, distance, ambiguous = j, delta, false
			} else if delta == distance {
				ambiguous = true
			}
		}
		if best >= 0 && !ambiguous {
			row := m.rows[best]
			links[[2]string{row.thread, row.id}] = m.files[i].location
		}
	}
	return links
}

func backupResourceThread(relative string) string {
	parts := strings.Split(relative, "/")
	if len(parts) != 4 {
		return ""
	}
	thread := parts[1]
	if strings.HasPrefix(thread, "g") {
		return "g-" + strings.TrimPrefix(thread, "g")
	}
	return "u-" + thread
}

func (s *state) linkBackupMedia(ctx context.Context, account string, m *backupMediaImport) (int, error) {
	links := m.links()
	if len(links) == 0 {
		return 0, nil
	}
	kinds := make(map[[2]string]backupMediaRow, len(m.rows))
	for _, row := range m.rows {
		kinds[[2]string{row.thread, row.id}] = row
	}
	tx, err := s.db.Begin()
	if err != nil {
		return 0, err
	}
	defer tx.Rollback()
	count := 0
	for key, file := range links {
		if err := ctx.Err(); err != nil {
			return 0, err
		}
		var existing string
		err := tx.QueryRow("SELECT coalesce(attachments,'[]') FROM zalo_message_media WHERE account=? AND thread=? AND message=?", account, key[0], key[1]).Scan(&existing)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return 0, err
		}
		var attachments []attachment
		_ = json.Unmarshal([]byte(existing), &attachments)
		row := kinds[key]
		kind := row.kind
		if kind == "file" && filepath.Ext(file) == "" {
			ext := strings.ToLower(filepath.Ext(row.name))
			if len(ext) > 1 && len(ext) <= 11 && strings.Trim(ext, ".abcdefghijklmnopqrstuvwxyz0123456789") == "" {
				withExt := file + ext
				if err := os.Link(file, withExt); err == nil {
					m.created[withExt] = true
				} else if !os.IsExist(err) {
					return 0, err
				}
				if info, err := os.Lstat(withExt); err != nil || !info.Mode().IsRegular() {
					return 0, errors.New("invalid imported media file")
				}
				file = withExt
				links[key] = file
			}
		}
		localURL := (&url.URL{Scheme: "file", Path: file}).String()
		replacement := attachment{ID: key[1], Kind: kind, URL: localURL, Title: row.name}
		found := false
		for i := range attachments {
			if attachments[i].Kind == kind {
				attachments[i].URL = localURL
				if attachments[i].Title == "" {
					attachments[i].Title = row.name
				}
				if attachments[i].PreviewURL == "" && kind == "image" {
					attachments[i].PreviewURL = localURL
				}
				found = true
				break
			}
		}
		if !found {
			attachments = append(attachments, replacement)
		}
		raw, err := json.Marshal(attachments)
		if err != nil {
			return 0, err
		}
		res, err := tx.Exec("INSERT OR REPLACE INTO zalo_message_media(account,thread,message,attachments) SELECT ?,?,?,? WHERE EXISTS(SELECT 1 FROM zalo_messages WHERE account=? AND thread=? AND id=?)", account, key[0], key[1], string(raw), account, key[0], key[1])
		if err != nil {
			return 0, err
		}
		n, _ := res.RowsAffected()
		count += int(n)
	}
	if err := tx.Commit(); err != nil {
		return 0, err
	}
	for _, file := range links {
		m.linked[file] = true
	}
	return count, nil
}
