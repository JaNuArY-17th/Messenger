package zalo

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/md5"
	"crypto/rsa"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/amrakk/zcago/model"
	"github.com/ulikunitz/xz"
	"messenger-native/backend/internal/infrastructure/database"
)

const maxPhoneBackup int64 = 1 << 30

type backupInfo struct {
	URL      string `json:"url"`
	Key      string `json:"encrypted_key"`
	Size     int64  `json:"file_size"`
	Checksum string `json:"checksum_code"`
}

type phoneBackupResult struct {
	imported       int
	skipped        int
	entriesTotal   int
	entriesMatched int
	detail         string
	err            error
}

func (s *state) importPhoneBackup(job *phoneSync, raw json.RawMessage) phoneBackupResult {
	var info backupInfo
	if json.Unmarshal(raw, &info) != nil || info.Size < 0 || info.Size > maxPhoneBackup {
		return phoneBackupResult{detail: "invalid_syncmsg_info", err: errPhoneBackup}
	}
	u, err := url.Parse(info.URL)
	if err != nil || !trustedCDN(u) {
		return phoneBackupResult{detail: "untrusted_cdn_url", err: errPhoneBackup}
	}
	enc, err := base64.StdEncoding.DecodeString(info.Key)
	if err != nil {
		return phoneBackupResult{detail: "invalid_encrypted_key", err: errPhoneBackup}
	}
	secret, err := rsa.DecryptPKCS1v15(nil, job.key, enc)
	if err != nil || len(secret) < 16 {
		return phoneBackupResult{detail: "rsa_decrypt_failed", err: errPhoneBackup}
	}
	key := []byte(strings.ToUpper(hex.EncodeToString(secret))[:32])
	defer clear(secret)
	defer clear(key)
	dir, err := os.MkdirTemp("", "messenger-zalo-sync-")
	if err != nil {
		return phoneBackupResult{detail: "temp_dir_failed", err: err}
	}
	defer os.RemoveAll(dir)
	encrypted := filepath.Join(dir, "backup.enc")
	if err = downloadPhoneBackup(job.ctx, job, info, encrypted); err != nil {
		return phoneBackupResult{detail: "download_failed", err: err}
	}
	plain := filepath.Join(dir, "backup.zdb")
	if err = decryptPhoneBackup(encrypted, plain, key); err != nil {
		return phoneBackupResult{detail: "aes_decrypt_failed", err: err}
	}
	f, err := os.Open(plain)
	if err != nil {
		return phoneBackupResult{detail: "open_plain_failed", err: err}
	}
	defer f.Close()
	entries, err := readZDBHeader(f)
	if err != nil {
		return phoneBackupResult{detail: "zdb_header_invalid", err: err}
	}
	reader, err := (xz.ReaderConfig{DictCap: 64 << 20}).NewReader(f)
	if err != nil {
		return phoneBackupResult{detail: "xz_reader_failed", err: err}
	}
	mapping := s.backupThreadMapping(job, entries)
	res := phoneBackupResult{entriesTotal: len(entries), entriesMatched: len(mapping)}
	for _, entry := range entries {
		if err = job.ctx.Err(); err != nil {
			res.err = err
			return res
		}
		target, ok := mapping[entry.name]
		path := filepath.Join(dir, "thread.db")
		out, e := os.OpenFile(path, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0600)
		if e != nil {
			res.err = e
			return res
		}
		_, e = io.CopyN(out, reader, entry.size)
		closeErr := out.Close()
		if e != nil || closeErr != nil {
			_ = os.Remove(path)
			res.detail = "xz_entry_read_failed"
			res.err = errPhoneBackup
			return res
		}
		if !ok {
			if inferred, found := inferThreadKeyFromBackupDB(job.ctx, path, job.account, entry.name); found {
				target = inferred
				ok = true
				res.entriesMatched++
			}
		}
		if !ok {
			_ = os.Remove(path)
			res.skipped++
			continue
		}
		count, miss, e := s.importPhoneThread(job, path, target)
		_ = os.Remove(path)
		res.imported += count
		res.skipped += miss
		if e != nil {
			res.detail = "thread_import_failed"
			res.err = e
			return res
		}
	}
	if res.entriesTotal > 0 && res.entriesMatched == 0 {
		res.detail = "no_entries_matched"
	}
	return res
}

func downloadPhoneBackup(ctx context.Context, job *phoneSync, info backupInfo, path string) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, info.URL, nil)
	if err != nil {
		return err
	}
	req.Header.Set("User-Agent", job.sc.UserAgent())
	client := &http.Client{Jar: job.sc.CookieJar(), Timeout: 4 * time.Minute, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := client.Do(req)
	if err != nil {
		return errPhoneBackup
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 || resp.ContentLength > maxPhoneBackup {
		return errPhoneBackup
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	fClosed := false
	defer func() {
		if !fClosed {
			_ = f.Close()
		}
	}()
	h256, hmd5 := sha256.New(), md5.New()
	n, err := io.Copy(io.MultiWriter(f, h256, hmd5), io.LimitReader(resp.Body, maxPhoneBackup+1))
	fClosed = true
	closeErr := f.Close()
	if err != nil || closeErr != nil || n > maxPhoneBackup || n == 0 || (info.Size > 0 && n != info.Size) {
		return errPhoneBackup
	}
	if info.Checksum != "" {
		got := ""
		switch len(info.Checksum) {
		case 32:
			got = hex.EncodeToString(hmd5.Sum(nil))
		case 64:
			got = hex.EncodeToString(h256.Sum(nil))
		default:
			return errPhoneBackup
		}
		if !strings.EqualFold(got, info.Checksum) {
			return errPhoneBackup
		}
	}
	return nil
}

func decryptPhoneBackup(input, output string, key []byte) error {
	f, err := os.Open(input)
	if err != nil {
		return err
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return err
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return err
	}
	const chunk = 65536
	buf := make([]byte, chunk)
	offset := -1
	for _, start := range []int64{0, 4} {
		if _, err = f.Seek(start, io.SeekStart); err != nil {
			continue
		}
		n, _ := io.ReadFull(f, buf)
		n = n / aes.BlockSize * aes.BlockSize
		if n == 0 {
			continue
		}
		cipher.NewCBCDecrypter(block, make([]byte, aes.BlockSize)).CryptBlocks(buf[:n], buf[:n])
		if bytes.HasPrefix(buf[:n], []byte("ZDB4.0")) {
			offset = int(start)
			break
		}
	}
	if offset < 0 {
		return errPhoneBackup
	}
	if _, err = f.Seek(int64(offset), io.SeekStart); err != nil {
		return err
	}
	out, err := os.OpenFile(output, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	defer out.Close()
	remaining := (st.Size() - int64(offset)) / aes.BlockSize * aes.BlockSize
	for remaining > 0 {
		n := int(min(int64(chunk), remaining))
		if _, err = io.ReadFull(f, buf[:n]); err != nil {
			return err
		}
		cipher.NewCBCDecrypter(block, make([]byte, aes.BlockSize)).CryptBlocks(buf[:n], buf[:n])
		if _, err = out.Write(buf[:n]); err != nil {
			return err
		}
		remaining -= int64(n)
	}
	clear(buf)
	return out.Close()
}

type zdbEntry struct {
	name string
	size int64
}

func readZDBHeader(r io.Reader) ([]zdbEntry, error) {
	header := make([]byte, 18)
	if _, err := io.ReadFull(r, header); err != nil || !bytes.HasPrefix(header, []byte("ZDB4.0")) {
		return nil, errPhoneBackup
	}
	count := binary.BigEndian.Uint32(header[14:18])
	if count > 100000 {
		return nil, errPhoneBackup
	}
	entries := make([]zdbEntry, 0, count)
	var total int64
	for range count {
		var b [4]byte
		if _, err := io.ReadFull(r, b[:]); err != nil {
			return nil, errPhoneBackup
		}
		n := binary.BigEndian.Uint32(b[:])
		if n == 0 || n > 4096 {
			return nil, errPhoneBackup
		}
		name := make([]byte, n)
		if _, err := io.ReadFull(r, name); err != nil {
			return nil, errPhoneBackup
		}
		text := strings.TrimRight(string(name), "\x00")
		if filepath.Base(text) != text || strings.ContainsAny(text, "\\/") || text == "." || text == ".." {
			return nil, errPhoneBackup
		}
		if _, err := io.ReadFull(r, b[:]); err != nil {
			return nil, errPhoneBackup
		}
		size := int64(binary.BigEndian.Uint32(b[:]))
		total += size
		if size > 256<<20 || total > 2<<30 {
			return nil, errPhoneBackup
		}
		entries = append(entries, zdbEntry{text, size})
	}
	return entries, nil
}

// Match backup names only after Zalo has translated the account's known IDs
// to noised IDs. Unknown names are skipped instead of guessing identities.
func (s *state) backupThreadMapping(job *phoneSync, entries []zdbEntry) map[string]string {
	result := map[string]string{}
	rows, err := s.db.QueryContext(job.ctx, "SELECT id FROM zalo_threads WHERE account=? UNION SELECT 'u-'||id FROM zalo_contacts WHERE account=?", job.account, job.account)
	if err != nil {
		return result
	}
	var users, groups []string
	seenUsers := map[string]bool{}
	seenGroups := map[string]bool{}
	for rows.Next() {
		var id string
		if rows.Scan(&id) == nil {
			value, typ, ok := parseThread(id)
			if ok {
				if typ == model.ThreadTypeGroup {
					if !seenGroups[value] {
						seenGroups[value] = true
						groups = append(groups, value)
					}
				} else if !seenUsers[value] {
					seenUsers[value] = true
					users = append(users, value)
				}
			}
		}
	}
	rows.Close()
	// Ensure all friends and groups are included even if syncContacts hasn't finished yet.
	s.mu.RLock()
	client := s.client
	s.mu.RUnlock()
	if client != nil {
		for page := 1; page <= 20; page++ {
			fr, err := client.GetAllFriends(job.ctx, model.OffsetPaginationOptions{Count: 200, Page: page})
			if err != nil || fr == nil || len(*fr) == 0 {
				break
			}
			for _, u := range *fr {
				if u.UserId != "" && !seenUsers[u.UserId] {
					seenUsers[u.UserId] = true
					users = append(users, u.UserId)
				}
			}
			if len(*fr) < 200 {
				break
			}
		}
		if gr, err := client.GetAllGroups(job.ctx); err == nil && gr != nil {
			for gid := range gr.GridVerMap {
				if gid != "" && !seenGroups[gid] {
					seenGroups[gid] = true
					groups = append(groups, gid)
				}
			}
		}
	}
	available := map[string]bool{}
	for _, e := range entries {
		available[e.name] = true
	}
	for len(users) > 0 || len(groups) > 0 {
		nu, ng := min(40, len(users)), min(40, len(groups))
		u, g := users[:nu], groups[:ng]
		users = users[nu:]
		groups = groups[ng:]
		nums := func(ids []string) []json.Number {
			out := make([]json.Number, 0, len(ids))
			for _, id := range ids {
				out = append(out, json.Number(id))
			}
			return out
		}
		fids := append([]string{job.account}, u...)
		raw, e := serviceRequest(job.ctx, job.sc, "profile", "/api/znoise", map[string]any{"fids": nums(fids), "gids": nums(g)})
		if e != nil {
			continue
		}
		var ids struct {
			Fids []json.RawMessage `json:"fids"`
			Gids []json.RawMessage `json:"gids"`
		}
		if json.Unmarshal(raw, &ids) != nil || len(ids.Fids) != len(fids) || len(ids.Gids) != len(g) {
			continue
		}
		str := func(v json.RawMessage) string {
			var t string
			if json.Unmarshal(v, &t) == nil {
				return t
			}
			return string(v)
		}
		own := str(ids.Fids[0])
		if _, e := strconv.ParseUint(own, 10, 64); e != nil {
			continue
		}
		for i, id := range u {
			name := fmt.Sprintf("3_%s_%s.db", own, str(ids.Fids[i+1]))
			if available[name] {
				result[name] = threadKey(id, false)
			}
		}
		for i, id := range g {
			noise := strings.TrimPrefix(str(ids.Gids[i]), "g")
			name := fmt.Sprintf("4_%s_%s.db", own, noise)
			if available[name] {
				result[name] = threadKey(id, true)
			}
		}
	}
	return result
}

// Import only tables with the required message columns. Unknown backup
// schemas remain untouched and are reported as partial.
func (s *state) importPhoneThread(job *phoneSync, path, target string) (int, int, error) {
	id, typ, ok := parseThread(target)
	if !ok {
		return 0, 1, nil
	}
	q := url.Values{}
	q.Set("mode", "ro")
	q.Set("immutable", "1")
	db, err := sql.Open("sqlite3", database.FileURI(path, q))
	if err != nil {
		return 0, 0, err
	}
	defer db.Close()
	tables, err := db.QueryContext(job.ctx, "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'")
	if err != nil {
		return 0, 1, nil
	}
	var names []string
	for tables.Next() {
		var name string
		if tables.Scan(&name) == nil {
			names = append(names, name)
		}
	}
	tables.Close()
	quote := func(s string) string { return `"` + strings.ReplaceAll(s, `"`, `""`) + `"` }
	normalize := func(s string) string { return strings.ToLower(strings.ReplaceAll(s, "_", "")) }
	imported, skipped := 0, 0
	matched := false
	for _, table := range names {
		rows, e := db.QueryContext(job.ctx, "PRAGMA table_info("+quote(table)+")")
		if e != nil {
			continue
		}
		cols := map[string]string{}
		for rows.Next() {
			var cid, notnull, pk int
			var name, kind string
			var def any
			if rows.Scan(&cid, &name, &kind, &notnull, &def, &pk) == nil {
				cols[normalize(name)] = name
			}
		}
		rows.Close()
		for canonical, aliases := range map[string][]string{
			"msgid":   {"globalmsgid"},
			"uidfrom": {"senderid"},
			"ts":      {"timestamp"},
			"content": {"msgcontent"},
		} {
			if cols[canonical] == "" {
				for _, alias := range aliases {
					if cols[alias] != "" {
						cols[canonical] = cols[alias]
						break
					}
				}
			}
		}
		if cols["msgid"] == "" || cols["uidfrom"] == "" || cols["ts"] == "" || cols["content"] == "" {
			continue
		}
		matched = true
		keys := []string{"msgid", "uidfrom", "ts", "content", "idto", "climsgid", "msgtype", "dname", "quote"}
		selects := []string{}
		for _, key := range keys {
			if col := cols[key]; col != "" {
				selects = append(selects, quote(col))
			} else {
				selects = append(selects, "NULL")
			}
		}
		rs, e := db.QueryContext(job.ctx, "SELECT "+strings.Join(selects, ",")+" FROM "+quote(table)+" LIMIT 1000001")
		if e != nil {
			return imported, skipped, e
		}
		count := 0
		for rs.Next() {
			count++
			if count > 1000000 {
				rs.Close()
				return imported, skipped, errPhoneBackup
			}
			vals := make([]any, len(keys))
			ptrs := make([]any, len(keys))
			for i := range vals {
				ptrs[i] = &vals[i]
			}
			if rs.Scan(ptrs...) != nil {
				skipped++
				continue
			}
			obj := map[string]json.RawMessage{}
			names := []string{"msgId", "uidFrom", "ts", "content", "idTo", "cliMsgId", "msgType", "dName", "quote"}
			for i, v := range vals {
				if v == nil {
					continue
				}
				if b, ok := v.([]byte); ok {
					v = string(b)
				}
				if i == 3 || i == 8 {
					if text, ok := v.(string); ok && json.Valid([]byte(text)) && (strings.HasPrefix(strings.TrimSpace(text), "{") || strings.HasPrefix(strings.TrimSpace(text), "[")) {
						obj[names[i]] = json.RawMessage(text)
						continue
					}
				}
				obj[names[i]], _ = json.Marshal(fmt.Sprint(v))
			}
			var sender string
			_ = json.Unmarshal(obj["uidFrom"], &sender)
			if sender == "0" || sender == job.account {
				obj["uidFrom"], _ = json.Marshal(job.account)
			} else if typ == model.ThreadTypeUser {
				obj["uidFrom"], _ = json.Marshal(id)
			}
			obj["idTo"], _ = json.Marshal(id)
			raw, _ := json.Marshal(obj)
			list := append(append([]byte{'['}, raw...), ']')
			msgs, _, _, e := decodePreloadMessages(list)
			if e != nil || len(msgs) != 1 {
				skipped++
				continue
			}
			group := typ == model.ThreadTypeGroup
			var m model.Message
			if group {
				m = model.NewGroupMessage(job.account, model.TGroupMessage{TMessage: msgs[0]})
			} else {
				m = model.NewUserMessage(job.account, msgs[0])
			}
			inserted, e := s.saveMessage(job.account, m, group, true)
			if e != nil {
				rs.Close()
				return imported, skipped, e
			}
			if inserted {
				imported++
			}
		}
		e = rs.Err()
		rs.Close()
		if e != nil {
			return imported, skipped, e
		}
	}
	if !matched {
		skipped++
	}
	return imported, skipped, nil
}

// inferThreadKeyFromBackupDB inspects an unmapped ZDB sqlite entry (e.g. a
// non-friend 1-1 chat or uncached group) for a valid numeric peer/group ID.
func inferThreadKeyFromBackupDB(ctx context.Context, path, account, entryName string) (string, bool) {
	isGroup := strings.HasPrefix(entryName, "4_")
	if !isGroup && !strings.HasPrefix(entryName, "3_") {
		return "", false
	}
	u := url.URL{Scheme: "file", Path: path}
	q := u.Query()
	q.Set("mode", "ro")
	q.Set("immutable", "1")
	u.RawQuery = q.Encode()
	db, err := sql.Open("sqlite3", u.String())
	if err != nil {
		return "", false
	}
	defer db.Close()
	tables, err := db.QueryContext(ctx, "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'")
	if err != nil {
		return "", false
	}
	var names []string
	for tables.Next() {
		var n string
		if tables.Scan(&n) == nil {
			names = append(names, n)
		}
	}
	tables.Close()
	quote := func(s string) string { return `"` + strings.ReplaceAll(s, `"`, `""`) + `"` }
	normalize := func(s string) string { return strings.ToLower(strings.ReplaceAll(s, "_", "")) }
	for _, table := range names {
		rows, e := db.QueryContext(ctx, "PRAGMA table_info("+quote(table)+")")
		if e != nil {
			continue
		}
		cols := map[string]string{}
		for rows.Next() {
			var cid, notnull, pk int
			var name, kind string
			var def any
			if rows.Scan(&cid, &name, &kind, &notnull, &def, &pk) == nil {
				cols[normalize(name)] = name
			}
		}
		rows.Close()
		col := ""
		if isGroup {
			col = cols["idto"]
		} else {
			if cols["uidfrom"] != "" {
				rs, e := db.QueryContext(ctx, "SELECT DISTINCT "+quote(cols["uidfrom"])+" FROM "+quote(table)+" LIMIT 20")
				if e == nil {
					for rs.Next() {
						var v string
						if rs.Scan(&v) == nil {
							v = strings.TrimSpace(v)
							if v != "" && v != "0" && v != account {
								if _, _, ok := parseThread(threadKey(v, false)); ok {
									rs.Close()
									return threadKey(v, false), true
								}
							}
						}
					}
					rs.Close()
				}
			}
			col = cols["idto"]
		}
		if col == "" {
			continue
		}
		rs, e := db.QueryContext(ctx, "SELECT DISTINCT "+quote(col)+" FROM "+quote(table)+" LIMIT 20")
		if e != nil {
			continue
		}
		for rs.Next() {
			var v string
			if rs.Scan(&v) == nil {
				v = strings.TrimSpace(strings.TrimPrefix(strings.TrimPrefix(v, "g-"), "g"))
				if v != "" && v != "0" && v != account {
					k := threadKey(v, isGroup)
					if _, _, ok := parseThread(k); ok {
						rs.Close()
						return k, true
					}
				}
			}
		}
		rs.Close()
	}
	return "", false
}
