package zalo

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"messenger-native/backend/internal/domain"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

// Legacy Zalolite history has no account column. The caller must explicitly confirm
// the destination account before starting an import.
type legacyThread struct {
	ID       string          `json:"id"`
	Name     string          `json:"name"`
	Group    bool            `json:"is_group"`
	Avatar   string          `json:"avatar"`
	Messages []legacyMessage `json:"messages"`
}
type legacyMessage struct {
	ID            string `json:"id"`
	Sender        string `json:"sender"`
	Text          string `json:"text"`
	Outgoing      bool   `json:"is_outgoing"`
	TS            int64  `json:"ts"`
	StickerID     int    `json:"sticker_id"`
	StickerCate   int    `json:"sticker_cate_id"`
	StickerType   int    `json:"sticker_type"`
	WireStickerID int    `json:"stickerId"`
	WireCateID    int    `json:"cateId"`
	WireType      int    `json:"type"`
	Pinned        bool   `json:"is_pinned"`
	Starred       bool   `json:"is_starred"`
	Recalled      bool   `json:"recalled"`
	ReplyID       string `json:"reply_to_id"`
	ReplySender   string `json:"reply_to_sender"`
	ReplyText     string `json:"reply_to_text"`
	LinkURL       string `json:"link_url"`
	LinkTitle     string `json:"link_title"`
	LinkSource    string `json:"link_src"`
	LinkThumb     string `json:"link_thumb"`
}
type importedHistoryRow struct {
	Account      string          `json:"account"`
	Thread       string          `json:"threadID"`
	ThreadTitle  string          `json:"threadTitle"`
	ThreadAvatar string          `json:"threadAvatar"`
	ID           string          `json:"id"`
	Sender       string          `json:"senderID"`
	Name         string          `json:"senderName"`
	Body         string          `json:"body"`
	TS           int64           `json:"timestamp"`
	Outgoing     bool            `json:"outgoing"`
	Recalled     bool            `json:"recalled"`
	Attachments  json.RawMessage `json:"attachments"`
	Reply        *reply          `json:"replyTo,omitempty"`
	Pinned       bool            `json:"pinned,omitempty"`
	Starred      bool            `json:"starred,omitempty"`
}

func legacyThreadKey(id string, group bool) (string, bool) {
	id = strings.TrimSpace(id)
	for _, prefix := range []string{"group_", "group-", "g_", "g-", "u_", "u-"} {
		if strings.HasPrefix(id, prefix) {
			id = strings.TrimPrefix(id, prefix)
			break
		}
	}
	if len(id) > 0 && (id[0] == 'g' || id[0] == 'u') {
		id = id[1:]
	}
	key := threadKey(id, group)
	_, _, ok := parseThread(key)
	return key, ok
}
func legacyRow(thread string, m legacyMessage) importedHistoryRow {
	if m.ID == "" && m.TS > 0 {
		m.ID = "msg_" + strconv.FormatInt(m.TS, 10)
	}
	if m.StickerID == 0 {
		m.StickerID = m.WireStickerID
	}
	if m.StickerCate == 0 {
		m.StickerCate = m.WireCateID
	}
	if m.StickerType == 0 {
		m.StickerType = m.WireType
	}
	row := importedHistoryRow{Thread: thread, ID: m.ID, Sender: m.Sender, Name: m.Sender, Body: m.Text, TS: m.TS, Outgoing: m.Outgoing, Recalled: m.Recalled, Pinned: m.Pinned, Starred: m.Starred}
	if m.StickerID > 0 {
		a := attachment{ID: strconv.Itoa(m.StickerID), Kind: "sticker", URL: stickerStaticURL(m.StickerCate, m.StickerID, "")}
		row.Attachments, _ = json.Marshal([]attachment{a})
	} else if m.LinkURL != "" {
		if u, err := url.Parse(m.LinkURL); err == nil && (u.Scheme == "https" || u.Scheme == "http") && u.Host != "" && u.User == nil {
			kind := "link"
			if trustedImportedURL(m.LinkURL) {
				switch strings.ToLower(m.LinkSource) {
				case "video zalo":
					kind = "video"
				case "ảnh zalo", "hình ảnh zalo", "hình ảnh", "photo":
					kind = "image"
				case "tệp tin zalo":
					kind = "file"
				}
			}
			a := attachment{ID: m.ID, Kind: kind, URL: m.LinkURL, Title: m.LinkTitle}
			if trustedImportedURL(m.LinkThumb) {
				a.PreviewURL = m.LinkThumb
			}
			row.Attachments, _ = json.Marshal([]attachment{a})
		}
	}
	if m.ReplyID != "" {
		row.Reply = &reply{TargetID: m.ReplyID, SenderName: m.ReplySender, Snippet: m.ReplyText}
	}
	return row
}

type legacyBatch struct {
	ctx                      context.Context
	db                       *sql.DB
	account                  string
	tx                       *sql.Tx
	count, imported, skipped int
	ftsKnown, hasFTS         bool
}

func (b *legacyBatch) flush() error {
	if b.tx == nil {
		return nil
	}
	err := b.tx.Commit()
	b.tx = nil
	if err == nil {
		b.count = 0
	}
	return err
}
func (b *legacyBatch) add(title, avatar string, group bool, row importedHistoryRow) error {
	if row.Account != "" && row.Account != b.account {
		return errors.New("history belongs to another account")
	}
	key, ok := legacyThreadKey(row.Thread, group)
	if !ok || row.ID == "" || row.ID == "sendBubbleMessage" || len(row.ID) > 128 || row.TS <= 0 || len(row.Body) > 1<<20 {
		b.skipped++
		return nil
	}
	row.Thread = key
	if title == "" {
		title = row.ThreadTitle
	}
	if avatar == "" {
		avatar = row.ThreadAvatar
	}
	if row.TS < 100000000000 {
		row.TS *= 1000
	}
	snippet := row.Body
	if !row.Recalled && len(row.Attachments) == 0 && strings.HasPrefix(strings.TrimSpace(row.Body), "{") {
		if title, cards, ok := parseZaloRich(row.Body); ok {
			allow := !row.Outgoing || (len(cards) == 1 && (cards[0].ID == "zalo-photo-0" || cards[0].ID == "zalo-link-0" || cards[0].Kind == "zalo_contact" || cards[0].Kind == "zalo_call" || cards[0].Kind == "sticker"))
			if allow {
				if len(cards) == 1 && cards[0].Kind == "sticker" && cards[0].ID == "zalo-sticker-0" {
					cards[0].ID = row.ID
				}
				row.Body = title
				if len(cards) > 0 {
					row.Attachments, _ = json.Marshal(cards)
					if preview, _, _ := domain.InferMessagePreview(title, cards[0].Kind, cards[0].Title); preview != "" {
						snippet = preview
					}
				} else {
					snippet = title
				}
			}
		}
	}
	if b.tx == nil {
		var err error
		b.tx, err = b.db.BeginTx(context.WithoutCancel(b.ctx), nil)
		if err != nil {
			return err
		}
	}
	res, err := b.tx.ExecContext(b.ctx, "INSERT OR IGNORE INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES(?,?,?,?,?,?,?,?,?)", b.account, key, row.ID, row.Sender, row.Name, row.Body, row.TS, row.Outgoing, row.Recalled)
	if err != nil {
		return err
	}
	n, err := res.RowsAffected()
	if err != nil {
		return err
	}
	if n == 0 {
		b.skipped++
		return nil
	}
	if !row.Recalled && row.Body != "" {
		if !b.ftsKnown {
			var fts int
			if err = b.tx.QueryRowContext(b.ctx, "SELECT count(*) FROM sqlite_master WHERE name='zalo_messages_fts'").Scan(&fts); err != nil {
				return err
			}
			b.ftsKnown, b.hasFTS = true, fts != 0
		}
		if b.hasFTS {
			if _, err = b.tx.ExecContext(b.ctx, "INSERT INTO zalo_messages_fts(account,thread,id,body) VALUES(?,?,?,?)", b.account, key, row.ID, row.Body); err != nil {
				return err
			}
		}
	}
	if len(row.Attachments) > 0 && json.Valid(row.Attachments) && !row.Recalled {
		// Decode and re-encode known fields to discard unknown data from external files.
		var media []attachment
		if json.Unmarshal(row.Attachments, &media) == nil && len(media) > 0 {
			if len(media) > 128 {
				media = media[:128]
			}
			for i := range media {
				for _, p := range []*string{&media[i].URL, &media[i].PreviewURL, &media[i].PlayableURL} {
					if *p != "" && !trustedImportedURL(*p) && !(media[i].Kind == "link" && p == &media[i].URL && safeHistoryLink(*p)) {
						*p = ""
					}
				}
			}
			raw, _ := json.Marshal(media)
			if _, err = b.tx.ExecContext(b.ctx, "INSERT OR IGNORE INTO zalo_message_media VALUES(?,?,?,?)", b.account, key, row.ID, string(raw)); err != nil {
				return err
			}
		}
	}
	if row.Reply != nil && !row.Recalled {
		raw, _ := json.Marshal(row.Reply)
		if _, err = b.tx.ExecContext(b.ctx, "INSERT OR IGNORE INTO zalo_message_replies VALUES(?,?,?,?)", b.account, key, row.ID, string(raw)); err != nil {
			return err
		}
	}
	if (row.Pinned || row.Starred) && !row.Recalled {
		if _, err = b.tx.ExecContext(b.ctx, "INSERT OR IGNORE INTO zalo_message_flags(account,thread,message,starred,local_pinned) VALUES(?,?,?,?,?)", b.account, key, row.ID, row.Starred, row.Pinned); err != nil {
			return err
		}
	}
	if title == "" {
		title = strings.TrimPrefix(strings.TrimPrefix(key, "u-"), "g-")
	}
	if !trustedImportedURL(avatar) {
		avatar = ""
	}
	_, err = b.tx.ExecContext(b.ctx, `INSERT INTO zalo_threads(account,id,title,avatar,snippet,updated,unread,is_group) VALUES(?,?,?,?,?,?,0,?)
 ON CONFLICT(account,id) DO UPDATE SET
 title=CASE WHEN zalo_threads.title='' OR zalo_threads.title=substr(zalo_threads.id,3) THEN excluded.title ELSE zalo_threads.title END,
 avatar=CASE WHEN zalo_threads.avatar='' THEN excluded.avatar ELSE zalo_threads.avatar END,
 snippet=CASE WHEN excluded.updated>zalo_threads.updated THEN excluded.snippet ELSE zalo_threads.snippet END,
 updated=max(zalo_threads.updated,excluded.updated)`, b.account, key, title, avatar, snippet, row.TS, group)
	if err != nil {
		return err
	}
	b.imported++
	b.count++
	if b.count >= 500 {
		return b.flush()
	}
	return nil
}

func safeHistoryLink(raw string) bool {
	u, err := url.Parse(raw)
	return err == nil && (u.Scheme == "https" || u.Scheme == "http") && u.Host != "" && u.User == nil
}
func trustedImportedURL(raw string) bool {
	u, err := url.Parse(raw)
	return err == nil && trustedCDN(u)
}

func (s *state) importLegacyHistory(ctx context.Context, path, account string, progress *backupImportProgress) (int, int, error) {
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() > 2<<30 {
		return 0, 0, errors.New("invalid history file")
	}
	b := &legacyBatch{ctx: ctx, db: s.db, account: account}
	defer func() {
		if b.tx != nil {
			_ = b.tx.Rollback()
		}
	}()
	f, err := os.Open(path)
	if err != nil {
		return 0, 0, err
	}
	defer f.Close()
	var header [16]byte
	n, _ := f.Read(header[:])
	_, _ = f.Seek(0, io.SeekStart)
	if bytes.HasPrefix(header[:n], []byte("SQLite format 3")) {
		err = importZaloliteSQLite(ctx, path, b)
		if progress != nil && err == nil {
			progress.bytes.Add(info.Size())
		}
	} else if strings.EqualFold(filepath.Ext(path), ".jsonl") {
		reader := bufio.NewReaderSize(&backupProgressReader{ctx: ctx, reader: f, progress: progress}, 64*1024)
		for {
			line, oversized, e := readBackupLine(reader)
			if e != nil && e != io.EOF {
				err = e
				break
			}
			if oversized {
				b.skipped++
			} else if len(bytes.TrimSpace(line)) > 0 {
				var row importedHistoryRow
				if json.Unmarshal(line, &row) != nil {
					b.skipped++
				} else {
					group := strings.HasPrefix(row.Thread, "g-")
					if err = b.add("", "", group, row); err != nil {
						break
					}
				}
			}
			if e == io.EOF {
				break
			}
		}
	} else {
		if info.Size() > 128<<20 {
			return 0, 0, errors.New("JSON history exceeds 128 MiB")
		}
		var data []byte
		data, err = io.ReadAll(io.LimitReader(&backupProgressReader{ctx: ctx, reader: f, progress: progress}, (128<<20)+1))
		if err == nil {
			var threads []legacyThread
			if json.Unmarshal(data, &threads) != nil {
				var wrapper struct {
					Threads []legacyThread `json:"threads"`
				}
				if json.Unmarshal(data, &wrapper) != nil || wrapper.Threads == nil {
					return 0, 0, errors.New("unsupported history JSON")
				}
				threads = wrapper.Threads
			}
			for _, t := range threads {
				for _, m := range t.Messages {
					if err = ctx.Err(); err != nil {
						break
					}
					if err = b.add(t.Name, t.Avatar, t.Group, legacyRow(t.ID, m)); err != nil {
						break
					}
				}
				if err != nil {
					break
				}
			}
		}
	}
	if err == nil {
		if commitErr := b.flush(); commitErr != nil {
			b.imported -= b.count
			err = commitErr
		}
	} else if b.tx != nil {
		_ = b.tx.Rollback()
		b.tx = nil
		b.imported -= b.count
		b.count = 0
	}
	if b.imported > 0 {
		s.revision.Add(1)
	}
	return b.imported, b.skipped, err
}

func importZaloliteSQLite(ctx context.Context, path string, b *legacyBatch) error {
	db, err := sql.Open("sqlite3", archiveDSN(path, "ro"))
	if err != nil {
		return err
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	// Require Zalolite's schema and read only fixed columns.
	rows, err := db.QueryContext(ctx, `SELECT m.msg_id,m.thread_id,coalesce(t.name,''),coalesce(t.is_group,0),
 coalesce(m.sender_id,''),coalesce(m.sender_name,''),coalesce(m.text,''),coalesce(m.ts,0),
 coalesce(m.is_outgoing,0),coalesce(m.raw_json,'') FROM messages m
 LEFT JOIN threads t ON t.thread_id=m.thread_id ORDER BY m.ts,m.msg_id`)
	if err != nil {
		return errors.New("unsupported Zalolite SQLite schema")
	}
	defer rows.Close()
	for rows.Next() {
		if err = ctx.Err(); err != nil {
			return err
		}
		var id, thread, title, sender, name, body, raw string
		var group, outgoing bool
		var ts int64
		if err = rows.Scan(&id, &thread, &title, &group, &sender, &name, &body, &ts, &outgoing, &raw); err != nil {
			return err
		}
		var m legacyMessage
		_ = json.Unmarshal([]byte(raw), &m)
		row := legacyRow(thread, m)
		row.ID, row.Sender, row.Name, row.Body, row.TS, row.Outgoing = id, sender, name, body, ts, outgoing
		if err = b.add(title, "", group, row); err != nil {
			return err
		}
	}
	return rows.Err()
}

func (s *state) resolveSafeLegacyPath(rawPath string) (string, error) {
	invalid := errors.New("Invalid history source")
	clean := filepath.Clean(strings.TrimSpace(rawPath))
	if clean == "" || clean == "." || strings.ContainsRune(rawPath, 0) || !filepath.IsAbs(clean) {
		return "", invalid
	}
	linfo, err := os.Lstat(clean)
	if err != nil || linfo.Mode()&os.ModeSymlink != 0 || (!linfo.IsDir() && !linfo.Mode().IsRegular()) {
		return "", invalid
	}
	resolvedTarget, err := filepath.EvalSymlinks(clean)
	if err != nil {
		return "", invalid
	}
	for _, root := range s.allowedUploadRoots() {
		if isWithinDir(root, resolvedTarget) {
			return resolvedTarget, nil
		}
	}
	home, _ := os.UserHomeDir()
	if home != "" {
		resolvedHome := home
		if r, err := filepath.EvalSymlinks(home); err == nil {
			resolvedHome = r
		}
		if isWithinDir(resolvedHome, resolvedTarget) && !isForbiddenHomeSubpath(resolvedHome, resolvedTarget) {
			return resolvedTarget, nil
		}
	}
	if tmpDir := os.TempDir(); tmpDir != "" {
		resolvedTmp := tmpDir
		if r, err := filepath.EvalSymlinks(tmpDir); err == nil {
			resolvedTmp = r
		}
		if isWithinDir(resolvedTmp, resolvedTarget) {
			return resolvedTarget, nil
		}
	}
	return "", invalid
}

func (s *state) startLegacyImport(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Path           string `json:"path"`
		ConfirmAccount string `json:"confirmAccount"`
		Format         string `json:"format"`
		Key            string `json:"key"`
	}
	if !decode(w, r, &in) {
		return
	}
	account := httpapi.AccountID(r.Context())
	if account == "" || in.ConfirmAccount != account || !filepath.IsAbs(in.Path) {
		http.Error(w, "Confirm the destination account", 400)
		return
	}
	safePath, err := s.resolveSafeLegacyPath(in.Path)
	if err != nil {
		http.Error(w, err.Error(), 400)
		return
	}
	var paths []string
	var total int64
	key := ""
	if in.Format == "zalo-pc" {
		key = strings.TrimSpace(in.Key)
		if key == "" {
			key = legacyPCDefaultKey
		}
		if len(key) > 128 {
			http.Error(w, "Invalid key", 400)
			return
		}
		paths, total, err = legacyPCSources(safePath, account)
	} else if in.Format == "" {
		paths, total, err = legacySources(safePath, account)
	} else {
		http.Error(w, "Unsupported format", 400)
		return
	}
	if err != nil {
		http.Error(w, err.Error(), 400)
		return
	}
	var token [16]byte
	if _, err = rand.Read(token[:]); err != nil {
		http.Error(w, "Could not start import", 500)
		return
	}
	s.backupJobMu.Lock()
	if cur := s.getAccountBackupJobLocked(account); cur != nil && (cur.state == "running" || cur.state == "canceling") {
		s.backupJobMu.Unlock()
		http.Error(w, "A backup import is already running", 409)
		return
	}
	parent := s.ctx
	if parent == nil {
		parent = context.Background()
	}
	ctx, cancel := context.WithCancel(parent)
	job := &backupImportJob{id: hex.EncodeToString(token[:]), account: account, state: "running", keySource: "legacy", cancel: cancel}
	job.progress.total = total
	s.setAccountBackupJobLocked(account, job)
	result := job.snapshot()
	s.backupJobMu.Unlock()
	go func() {
		defer cancel()
		var imported, skipped int
		var importErr error
		var names map[string]string
		if in.Format == "zalo-pc" && len(paths) > 0 {
			names = legacyPCNames(ctx, paths[0], key)
		}
		for _, path := range paths {
			if importErr = ctx.Err(); importErr != nil {
				break
			}
			var n, skip int
			if in.Format == "zalo-pc" {
				n, skip, importErr = s.importLegacyPC(ctx, path, key, account, names)
				if info, e := os.Stat(path); e == nil && importErr == nil {
					job.progress.bytes.Add(info.Size())
				}
			} else {
				n, skip, importErr = s.importLegacyHistory(ctx, path, account, &job.progress)
			}
			imported += n
			skipped += skip
			if importErr != nil {
				break
			}
		}
		s.backupJobMu.Lock()
		defer s.backupJobMu.Unlock()
		job.imported, job.skipped = imported, skipped
		switch {
		case ctx.Err() != nil:
			job.state = "canceled"
		case importErr != nil:
			job.state = "failed"
			job.message = "Could not import the selected history file"
		case imported == 0 && skipped == 0:
			job.state = "failed"
			job.message = "No supported history records found"
		default:
			job.state = "completed"
			job.progress.bytes.Store(job.progress.total)
		}
	}()
	httpapi.WriteJSON(w, result)
}

func legacySources(path, account string) ([]string, int64, error) {
	invalid := errors.New("Invalid history source")
	info, err := os.Lstat(path)
	if err != nil || info.Mode()&os.ModeSymlink != 0 {
		return nil, 0, invalid
	}
	candidates := []string{path}
	if info.IsDir() {
		entries, e := os.ReadDir(path)
		if e != nil {
			return nil, 0, invalid
		}
		candidates = nil
		for _, entry := range entries {
			if entry.Type()&os.ModeSymlink != 0 || !entry.Type().IsRegular() {
				continue
			}
			switch strings.ToLower(filepath.Ext(entry.Name())) {
			case ".db", ".sqlite", ".sqlite3", ".jsonl":
				candidates = append(candidates, filepath.Join(path, entry.Name()))
			case ".json":
				if entry.Name() == "threads_cache.json" || entry.Name() == "export.json" {
					candidates = append(candidates, filepath.Join(path, entry.Name()))
				}
			}
		}
	}
	if len(candidates) == 0 || len(candidates) > 50 {
		return nil, 0, invalid
	}
	var total int64
	for _, candidate := range candidates {
		stat, e := os.Lstat(candidate)
		if e != nil || !stat.Mode().IsRegular() || stat.Size() == 0 || stat.Size() > 2<<30 {
			return nil, 0, invalid
		}
		base := filepath.Base(candidate)
		if strings.HasSuffix(base, "_history.db") {
			owner := strings.TrimSuffix(base, "_history.db")
			if owner != "" && strings.Trim(owner, "0123456789") == "" && owner != account {
				return nil, 0, errors.New("History belongs to another account")
			}
		}
		switch strings.ToLower(filepath.Ext(candidate)) {
		case ".db", ".sqlite", ".sqlite3", ".json", ".jsonl":
		default:
			return nil, 0, invalid
		}
		total += stat.Size()
		if total > 8<<30 {
			return nil, 0, invalid
		}
	}
	return candidates, total, nil
}
