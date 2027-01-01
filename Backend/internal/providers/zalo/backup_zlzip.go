package zalo

import (
	"archive/tar"
	"bufio"
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/md5"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/domain"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

var errInvalidBackupKey = errors.New("invalid backup key or unsupported container format")

// evpBytesToKey derives AES-256 key and IV using OpenSSL EVP_BytesToKey
// (MD5, 1 iteration, no salt) matching Zalo PC legacy V1 export container
// (zalolite re-notes/49).
func evpBytesToKey(password []byte, keyLen, ivLen int) (key, iv []byte) {
	var d, prev []byte
	for len(d) < keyLen+ivLen {
		h := md5.New()
		h.Write(prev)
		h.Write(password)
		prev = h.Sum(nil)
		d = append(d, prev...)
	}
	return d[:keyLen], d[keyLen : keyLen+ivLen]
}

// zaloBackupCipher returns the AES-256-CBC decryptor for Zalo PC .zl.zip
// exports (v2: SHA-256(keyStr) + IV "zie"+keyStr[:13]; v1: EVP_BytesToKey).
func zaloBackupCipher(keyStr string, v2 bool) (cipher.BlockMode, error) {
	if len(keyStr) < 13 {
		return nil, errors.New("backup key too short")
	}
	digest := sha256.Sum256([]byte(keyStr))
	if v2 {
		block, err := aes.NewCipher(digest[:])
		if err != nil {
			return nil, err
		}
		iv := []byte("zie" + keyStr[:13])
		return cipher.NewCBCDecrypter(block, iv), nil
	}
	key, iv := evpBytesToKey(digest[:], 32, aes.BlockSize)
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	return cipher.NewCBCDecrypter(block, iv), nil
}

type cbcStreamReader struct {
	r    io.Reader
	mode cipher.BlockMode
	buf  []byte
}

// readBackupLine bounds memory while allowing the importer to skip a malformed
// oversized row and continue with the next one.
func readBackupLine(r *bufio.Reader) ([]byte, bool, error) {
	const maxLine = 16 * 1024 * 1024
	var line []byte
	oversized := false
	for {
		part, err := r.ReadSlice('\n')
		if !oversized {
			if len(line)+len(part) > maxLine {
				oversized = true
				line = nil
			} else {
				line = append(line, part...)
			}
		}
		if err == bufio.ErrBufferFull {
			continue
		}
		return line, oversized, err
	}
}

func (c *cbcStreamReader) Read(p []byte) (int, error) {
	if len(c.buf) > 0 {
		n := copy(p, c.buf)
		c.buf = c.buf[n:]
		return n, nil
	}
	const chunk = 64 * 1024
	raw := make([]byte, chunk)
	n, err := io.ReadFull(c.r, raw)
	if err == io.EOF {
		return 0, io.EOF
	}
	if err == io.ErrUnexpectedEOF {
		err = nil
	} else if err != nil {
		return 0, err
	}
	usable := n - (n % aes.BlockSize)
	if usable == 0 {
		return 0, io.EOF
	}
	raw = raw[:usable]
	c.mode.CryptBlocks(raw, raw)
	copied := copy(p, raw)
	if copied < len(raw) {
		c.buf = append(c.buf, raw[copied:]...)
	}
	return copied, err
}

func validTarHeaderChecksum(hdr []byte) bool {
	if len(hdr) < 512 {
		return false
	}
	rawSum := strings.Trim(string(hdr[148:156]), "\x00 ")
	if rawSum == "" {
		return false
	}
	want, err := strconv.ParseInt(rawSum, 8, 64)
	if err != nil {
		return false
	}
	var sum int64
	for i := 0; i < 512; i++ {
		if i >= 148 && i < 156 {
			sum += ' '
		} else {
			sum += int64(hdr[i])
		}
	}
	return sum == want
}

func (s *state) importZlZipBackup(archivePath, keyStr, account string) (imported int, skipped int, err error) {
	return s.importZlZipBackupMedia(archivePath, keyStr, account, nil)
}

func (s *state) importZlZipBackupMedia(archivePath, keyStr, account string, linked *int) (imported int, skipped int, err error) {
	return s.importZlZipBackupContext(context.Background(), archivePath, keyStr, account, linked, nil)
}

func (s *state) importZlZipBackupContext(ctx context.Context, archivePath, keyStr, account string, linked *int, progress *backupImportProgress) (imported int, skipped int, err error) {
	s.importMu.Lock()
	defer s.importMu.Unlock()
	defer func() {
		if imported > 0 {
			s.revision.Add(1)
		}
	}()
	if err := ctx.Err(); err != nil {
		return 0, 0, err
	}
	f, err := os.Open(archivePath)
	if err != nil {
		return 0, 0, err
	}
	defer f.Close()

	// Validate the first tar header checksum with V2 first, then V1 fallback.
	var mode cipher.BlockMode
	first := make([]byte, 512)
	if _, err := io.ReadFull(f, first); err != nil {
		return 0, 0, errors.New("backup archive too small")
	}
	for _, v2 := range []bool{true, false} {
		probe := make([]byte, 512)
		copy(probe, first)
		m, e := zaloBackupCipher(keyStr, v2)
		if e != nil {
			continue
		}
		m.CryptBlocks(probe, probe)
		if validTarHeaderChecksum(probe) {
			mode, err = zaloBackupCipher(keyStr, v2)
			break
		}
	}
	if mode == nil || err != nil {
		return 0, 0, errInvalidBackupKey
	}
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		return 0, 0, err
	}

	tr := tar.NewReader(&cbcStreamReader{r: &backupProgressReader{ctx: ctx, reader: f, progress: progress}, mode: mode})
	media := newBackupMediaImport(s.importMediaRoot, account)
	defer media.cleanup()
	type backupRow struct {
		LocalPath json.RawMessage `json:"localPath"`
		UserID    json.RawMessage `json:"userId"`
		ToUID     json.RawMessage `json:"toUid"`
		FromUID   json.RawMessage `json:"fromUid"`
		MsgID     json.RawMessage `json:"msgId"`
		MsgType   json.RawMessage `json:"msgType"`
		SendDttm  json.RawMessage `json:"sendDttm"`
		Message   json.RawMessage `json:"message"`
		DName     json.RawMessage `json:"dName"`
		Quote     json.RawMessage `json:"quote"`
		QuoteMsg  json.RawMessage `json:"quoteMsg"`
	}
	rawStr := func(r json.RawMessage) string {
		s := strings.TrimSpace(string(r))
		if s == "" || s == "null" {
			return ""
		}
		var out string
		if json.Unmarshal(r, &out) == nil {
			return strings.TrimSpace(out)
		}
		return strings.Trim(s, `"`)
	}
	rawTS := func(r json.RawMessage) int64 {
		s := rawStr(r)
		if s == "" {
			return 0
		}
		if n, err := strconv.ParseInt(s, 10, 64); err == nil {
			if n > 0 && n < 100000000000 {
				return n * 1000
			}
			return n
		}
		if fv, err := strconv.ParseFloat(s, 64); err == nil {
			n := int64(fv)
			if n > 0 && n < 100000000000 {
				return n * 1000
			}
			return n
		}
		return 0
	}
	rawMsgBody := func(r json.RawMessage) string {
		s := strings.TrimSpace(string(r))
		if s == "" || s == "null" {
			return ""
		}
		var text string
		if json.Unmarshal(r, &text) == nil {
			return text
		}
		return s
	}

	type threadAgg struct {
		snippet string
		updated int64
		isGroup bool
		title   string
	}
	threadsAgg := make(map[string]*threadAgg)
	// Publish committed batches even when the user cancels the import.
	defer func() {
		if len(threadsAgg) == 0 {
			return
		}
		tx, beginErr := s.db.Begin()
		if beginErr != nil {
			if err == nil {
				err = beginErr
			}
			return
		}
		defer tx.Rollback()
		contacts := make(map[string][2]string)
		if cRows, qErr := tx.Query("SELECT id, title, avatar FROM zalo_contacts WHERE account=?", account); qErr == nil {
			for cRows.Next() {
				var cid, ctitle, cavatar string
				if cRows.Scan(&cid, &ctitle, &cavatar) == nil {
					contacts[cid] = [2]string{ctitle, cavatar}
				}
			}
			_ = cRows.Close()
		}
		for key, agg := range threadsAgg {
			title := agg.title
			var contactName, contactAvatar string
			if !agg.isGroup {
				cleanID := strings.TrimPrefix(key, "u-")
				if info, ok := contacts[cleanID]; ok {
					contactName, contactAvatar = info[0], info[1]
					if contactName != "" {
						title = contactName
					}
				}
			}
			_, execErr := tx.Exec(`INSERT INTO zalo_threads(account,id,title,avatar,snippet,updated,unread,is_group) VALUES(?,?,?,?,?,?,0,?)
 ON CONFLICT(account,id) DO UPDATE SET
  title=CASE WHEN title='' OR title=substr(id,3) THEN excluded.title ELSE title END,
  avatar=CASE WHEN avatar='' THEN excluded.avatar ELSE avatar END,
  snippet=CASE WHEN excluded.updated>=updated THEN excluded.snippet ELSE snippet END,
  updated=max(updated,excluded.updated)`, account, key, title, contactAvatar, agg.snippet, agg.updated, agg.isGroup)
			if execErr != nil {
				if err == nil {
					err = execErr
				}
				return
			}
		}
		if commitErr := tx.Commit(); commitErr != nil && err == nil {
			err = commitErr
		}
	}()

	for {
		if err := ctx.Err(); err != nil {
			return imported, skipped, err
		}
		hdr, err := tr.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			return imported, skipped, err
		}
		if err := media.extract(hdr, tr); err != nil {
			return imported, skipped, err
		}
		if !strings.HasSuffix(hdr.Name, "_zmessage.zdb") {
			_, _ = io.Copy(io.Discard, tr)
			continue
		}
		rows := bufio.NewReaderSize(tr, 64*1024)
		tx, err := s.db.Begin()
		if err != nil {
			return imported, skipped, err
		}
		var ftsCount int
		hasFTS := tx.QueryRow("SELECT count(*) FROM sqlite_master WHERE name='zalo_messages_fts'").Scan(&ftsCount) == nil && ftsCount > 0
		inBatch := 0
		for {
			raw, oversized, readErr := readBackupLine(rows)
			if readErr != nil && readErr != io.EOF {
				if ctx.Err() != nil {
					if commitErr := tx.Commit(); commitErr != nil {
						return imported, skipped, commitErr
					}
					return imported, skipped, ctx.Err()
				}
				tx.Rollback()
				return imported, skipped, readErr
			}
			if oversized {
				skipped++
			}
			if readErr == io.EOF && len(raw) == 0 {
				break
			}
			line := bytes.TrimSpace(raw)
			if len(line) == 0 {
				continue
			}
			var row backupRow
			if json.Unmarshal(line, &row) != nil {
				skipped++
				continue
			}
			userID := rawStr(row.UserID)
			toUID := rawStr(row.ToUID)
			msgID := rawStr(row.MsgID)
			fromUID := rawStr(row.FromUID)
			if userID == "" {
				userID = toUID
			}
			if msgID == "" || userID == "" {
				skipped++
				continue
			}
			isGroup := strings.HasPrefix(userID, "g") || strings.HasPrefix(userID, "group") || strings.HasPrefix(toUID, "g") || strings.HasPrefix(toUID, "group")
			cleanID := userID
			for _, p := range []string{"group_", "group-", "g_", "g-", "u_", "u-", "g", "u"} {
				if strings.HasPrefix(cleanID, p) {
					cleanID = strings.TrimPrefix(cleanID, p)
					break
				}
			}
			key := threadKey(cleanID, isGroup)
			if _, _, ok := parseThread(key); !ok {
				skipped++
				continue
			}
			ts := rawTS(row.SendDttm)
			body := rawMsgBody(row.Message)
			msgTypeRaw := rawStr(row.MsgType)
			kind := backupMediaKind(msgTypeRaw, msgTypeRaw)
			local := backupLocalPath(rawStr(row.LocalPath))
			if media.root != "" && (kind != "" || local != "") {
				if kind == "" {
					switch strings.Split(local, "/")[2] {
					case "picture", "photo", "image":
						kind = "image"
					case "video":
						kind = "video"
					case "file":
						kind = "file"
					}
				}
				name := ""
				if kind == "file" {
					name = backupMediaName(body)
				}
				media.rows = append(media.rows, backupMediaRow{thread: key, id: msgID, kind: kind, local: local, name: name, timestamp: ts})
			}
			var stickerAtt *attachment
			if msgTypeRaw == "10" || strings.HasPrefix(msgTypeRaw, "chat.sticker") || mobileStickerCodeRe.MatchString(strings.TrimSpace(body)) {
				if info, ok := parseZaloSticker(body, nil, ""); ok {
					// Avoid calling s.db inside an open tx (SetMaxOpenConns(1)).
					att := stickerAttachment(msgID, info)
					stickerAtt = &att
					body = ""
				}
			}
			if body == "" && stickerAtt == nil {
				body = "Zalo message"
			}
			dname := rawStr(row.DName)
			if dname == "" {
				dname = fromUID
			}
			outgoing := fromUID == account || fromUID == "0"
			var parsedReply *reply
			rawQuote := row.Quote
			if len(rawQuote) == 0 || string(rawQuote) == "null" {
				rawQuote = row.QuoteMsg
			}
			if len(rawQuote) > 0 && string(rawQuote) != "null" {
				var q model.TQuote
				if json.Unmarshal(rawQuote, &q) == nil {
					parsedReply = replyFromQuote(&q, account)
				}
			}
			res, execErr := tx.Exec("INSERT OR IGNORE INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES(?,?,?,?,?,?,?,?,0)", account, key, msgID, fromUID, dname, body, ts, outgoing)
			if execErr == nil {
				if parsedReply != nil {
					if rawRep, err := json.Marshal(parsedReply); err == nil {
						_, _ = tx.Exec("INSERT OR IGNORE INTO zalo_message_replies VALUES(?,?,?,?)", account, key, msgID, string(rawRep))
					}
				}
				if n, _ := res.RowsAffected(); n > 0 {
					if stickerAtt != nil {
						if rawAtt, err := json.Marshal([]attachment{*stickerAtt}); err == nil {
							_, _ = tx.Exec("INSERT OR REPLACE INTO zalo_message_media VALUES(?,?,?,?)", account, key, msgID, string(rawAtt))
						}
						body = "[Sticker]"
					} else {
						repaired, e := repairRichMessage(tx, account, key, msgID, body)
						if e != nil {
							tx.Rollback()
							return imported, skipped, e
						}
						if !repaired && hasFTS && strings.TrimSpace(body) != "" {
							if _, e := tx.Exec("INSERT INTO zalo_messages_fts(account,thread,id,body) VALUES(?,?,?,?)", account, key, msgID, body); e != nil {
								tx.Rollback()
								return imported, skipped, e
							}
						}
						if title, cards, ok := parseZaloRich(body); ok {
							body = title
							if len(cards) > 0 && cards[0].Title != "" {
								body = cards[0].Title
							} else if len(cards) > 0 && title == "" {
								if label := domain.MediaPreviewLabel(cards[0].Kind, cards[0].Title); label != "" {
									body = label
								}
							}
						}
					}
					imported++
					if ts > 0 {
						agg := threadsAgg[key]
						if agg == nil {
							agg = &threadAgg{isGroup: isGroup, title: cleanID}
							threadsAgg[key] = agg
						}
						if ts >= agg.updated {
							agg.updated = ts
							agg.snippet = body
							if !isGroup && !outgoing && dname != "" && dname != "0" {
								agg.title = dname
							}
						}
					}
				} else {
					// Duplicate row: never overwrite thread snippet with raw backup payload.
					skipped++
				}
			} else {
				skipped++
			}
			inBatch++
			if inBatch >= 5000 {
				if err := tx.Commit(); err != nil {
					return imported, skipped, err
				}
				tx, err = s.db.Begin()
				if err != nil {
					return imported, skipped, err
				}
				inBatch = 0
			}
		}
		if err := tx.Commit(); err != nil {
			return imported, skipped, err
		}
	}
	mediaCount, err := s.linkBackupMedia(ctx, account, media)
	if err != nil {
		return imported, skipped, err
	}
	if linked != nil {
		*linked = mediaCount
	}
	if imported == 0 && mediaCount > 0 {
		s.revision.Add(1)
	}
	return imported, skipped, nil
}

func (s *state) dataStorageStats(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	var messages, threads, reactions int64
	_ = s.db.QueryRowContext(r.Context(), "SELECT count(*) FROM zalo_messages WHERE account=?", account).Scan(&messages)
	_ = s.db.QueryRowContext(r.Context(), "SELECT count(*) FROM zalo_threads WHERE account=?", account).Scan(&threads)
	_ = s.db.QueryRowContext(r.Context(), "SELECT count(*) FROM zalo_message_reactions WHERE account=?", account).Scan(&reactions)
	var importedMediaBytes, importedMediaFiles int64
	mediaRoot := newBackupMediaImport(s.importMediaRoot, account).root
	if mediaRoot != "" {
		_ = filepath.WalkDir(mediaRoot, func(_ string, entry os.DirEntry, err error) error {
			if err != nil || entry == nil || !entry.Type().IsRegular() {
				return nil
			}
			if info, e := entry.Info(); e == nil {
				importedMediaBytes += info.Size()
				importedMediaFiles++
			}
			return nil
		})
	}
	httpapi.WriteJSON(w, map[string]any{
		"messages":           messages,
		"threads":            threads,
		"reactions":          reactions,
		"importedMediaBytes": importedMediaBytes,
		"importedMediaFiles": importedMediaFiles,
	})
}
