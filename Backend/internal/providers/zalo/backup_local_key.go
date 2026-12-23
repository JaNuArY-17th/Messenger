package zalo

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"unicode/utf16"
)

const localKeyReadLimit = 32 * 1024 * 1024

func readLevelDBVarint(b []byte, p *int) (uint64, bool) {
	var n uint64
	for shift := uint(0); shift < 64; shift += 7 {
		if *p >= len(b) {
			return 0, false
		}
		v := b[*p]
		*p++
		n |= uint64(v&127) << shift
		if v < 128 {
			return n, true
		}
	}
	return 0, false
}

func readLevelDBSpan(b []byte, p *int, n int) ([]byte, bool) {
	if n < 0 || *p > len(b)-n {
		return nil, false
	}
	out := b[*p : *p+n]
	*p += n
	return out, true
}

func readLevelDBSized(b []byte, p *int) ([]byte, bool) {
	n, ok := readLevelDBVarint(b, p)
	if !ok || n > uint64(len(b)) {
		return nil, false
	}
	return readLevelDBSpan(b, p, int(n))
}

func decodeSnappyRaw(b []byte) ([]byte, bool) {
	p := 0
	sizeU64, ok := readLevelDBVarint(b, &p)
	if !ok || sizeU64 > localKeyReadLimit {
		return nil, false
	}
	size := int(sizeU64)
	out := make([]byte, 0, size)
	for p < len(b) {
		tagSlice, ok := readLevelDBSpan(b, &p, 1)
		if !ok {
			return nil, false
		}
		tag := tagSlice[0]
		kind := tag & 3
		if kind == 0 {
			code := int(tag >> 2)
			var n int
			if code < 60 {
				n = code + 1
			} else {
				extra, ok := readLevelDBSpan(b, &p, code-59)
				if !ok {
					return nil, false
				}
				for i, v := range extra {
					n |= int(v) << (8 * i)
				}
				n++
			}
			if n < 0 || len(out)+n > size {
				return nil, false
			}
			lit, ok := readLevelDBSpan(b, &p, n)
			if !ok {
				return nil, false
			}
			out = append(out, lit...)
		} else {
			var n, offset int
			if kind == 1 {
				n = 4 + int((tag>>2)&7)
				ext, ok := readLevelDBSpan(b, &p, 1)
				if !ok {
					return nil, false
				}
				offset = (int(tag&224) << 3) | int(ext[0])
			} else {
				k := 2
				if kind == 3 {
					k = 4
				}
				raw, ok := readLevelDBSpan(b, &p, k)
				if !ok {
					return nil, false
				}
				for i, v := range raw {
					offset |= int(v) << (8 * i)
				}
				n = 1 + int(tag>>2)
			}
			if offset <= 0 || offset > len(out) || len(out)+n > size {
				return nil, false
			}
			for range n {
				out = append(out, out[len(out)-offset])
			}
		}
	}
	if len(out) != size {
		return nil, false
	}
	return out, true
}

type levelDBKV struct {
	key []byte
	val []byte
}

func readLevelDBEntries(b []byte) ([]levelDBKV, bool) {
	if len(b) < 4 {
		return nil, false
	}
	count := int(binary.LittleEndian.Uint32(b[len(b)-4:]))
	if count < 0 || 4+4*count > len(b) {
		return nil, false
	}
	end := len(b) - (4 + 4*count)
	p := 0
	var key []byte
	var rows []levelDBKV
	for p < end {
		sharedU, ok := readLevelDBVarint(b, &p)
		if !ok {
			return nil, false
		}
		nU, ok := readLevelDBVarint(b, &p)
		if !ok {
			return nil, false
		}
		vU, ok := readLevelDBVarint(b, &p)
		if !ok {
			return nil, false
		}
		shared, n, v := int(sharedU), int(nU), int(vU)
		if shared < 0 || shared > len(key) || n < 0 || v < 0 {
			return nil, false
		}
		keyPart, ok := readLevelDBSpan(b, &p, n)
		if !ok {
			return nil, false
		}
		key = append(key[:shared], keyPart...)
		val, ok := readLevelDBSpan(b, &p, v)
		if !ok || p > end || len(rows) >= 100000 {
			return nil, false
		}
		kCopy := make([]byte, len(key))
		copy(kCopy, key)
		vCopy := make([]byte, len(val))
		copy(vCopy, val)
		rows = append(rows, levelDBKV{key: kCopy, val: vCopy})
	}
	return rows, true
}

func readLevelDBBlock(b []byte, off, n int) ([]byte, bool) {
	if off < 0 || n < 0 || off > len(b)-n-1 {
		return nil, false
	}
	raw := b[off : off+n]
	switch b[off+n] {
	case 0:
		return raw, true
	case 1:
		return decodeSnappyRaw(raw)
	default:
		return nil, false
	}
}

var levelDBTableMagic = []byte{0x57, 0xfb, 0x80, 0x8b, 0x24, 0x75, 0x47, 0xdb}

func readLevelDBTable(b []byte) ([]levelDBKV, bool) {
	if len(b) < 48 || !bytes.Equal(b[len(b)-8:], levelDBTableMagic) {
		return nil, false
	}
	footer := b[len(b)-48:]
	p := 0
	if _, ok := readLevelDBVarint(footer, &p); !ok {
		return nil, false
	}
	if _, ok := readLevelDBVarint(footer, &p); !ok {
		return nil, false
	}
	offU, ok := readLevelDBVarint(footer, &p)
	if !ok {
		return nil, false
	}
	nU, ok := readLevelDBVarint(footer, &p)
	if !ok {
		return nil, false
	}
	idxBlk, ok := readLevelDBBlock(b, int(offU), int(nU))
	if !ok {
		return nil, false
	}
	idxRows, ok := readLevelDBEntries(idxBlk)
	if !ok {
		return nil, false
	}
	var rows []levelDBKV
	total := 0
	for _, entry := range idxRows {
		hp := 0
		hOff, ok := readLevelDBVarint(entry.val, &hp)
		if !ok {
			return nil, false
		}
		hN, ok := readLevelDBVarint(entry.val, &hp)
		if !ok {
			return nil, false
		}
		blk, ok := readLevelDBBlock(b, int(hOff), int(hN))
		if !ok {
			return nil, false
		}
		part, ok := readLevelDBEntries(blk)
		if !ok {
			return nil, false
		}
		for _, kv := range part {
			total += len(kv.key) + len(kv.val)
			if total > localKeyReadLimit {
				return nil, false
			}
		}
		rows = append(rows, part...)
	}
	return rows, true
}

func readLevelDBLogRows(b []byte) []levelDBKV {
	var rows []levelDBKV
	var pending []byte
	p := 0
	for p+7 <= len(b) {
		remain := 32768 - p%32768
		if remain < 7 {
			p += remain
			continue
		}
		n := int(binary.LittleEndian.Uint16(b[p+4 : p+6]))
		kind := b[p+6]
		if n+7 > remain || p+7+n > len(b) {
			break
		}
		chunk := b[p+7 : p+7+n]
		p += 7 + n
		switch kind {
		case 1:
			pending = append(pending[:0], chunk...)
		case 2:
			pending = append(pending[:0], chunk...)
			continue
		case 3, 4:
			if len(pending)+len(chunk) > localKeyReadLimit {
				pending = pending[:0]
				continue
			}
			pending = append(pending, chunk...)
			if kind == 3 {
				continue
			}
		default:
			continue
		}
		if len(pending) < 12 {
			pending = pending[:0]
			continue
		}
		count := int(binary.LittleEndian.Uint32(pending[8:12]))
		if count > 100000 {
			count = 100000
		}
		pos := 12
		for range count {
			tagSlice, ok := readLevelDBSpan(pending, &pos, 1)
			if !ok {
				break
			}
			tag := tagSlice[0]
			key, ok := readLevelDBSized(pending, &pos)
			if !ok {
				break
			}
			if tag == 1 {
				val, ok := readLevelDBSized(pending, &pos)
				if !ok {
					break
				}
				kCopy := make([]byte, len(key))
				copy(kCopy, key)
				vCopy := make([]byte, len(val))
				copy(vCopy, val)
				rows = append(rows, levelDBKV{key: kCopy, val: vCopy})
			} else if tag != 0 {
				break
			}
		}
		pending = pending[:0]
	}
	return rows
}

func extractBackupCredential(key, value []byte, account string) (string, bool) {
	if !bytes.Contains(key, []byte("_sync_cross_state_backup")) || len(value) == 0 {
		return "", false
	}
	encoding := value[0]
	raw := value[1:]
	var text string
	switch encoding {
	case 0:
		if len(raw)%2 != 0 {
			return "", false
		}
		u16 := make([]uint16, len(raw)/2)
		for i := range u16 {
			u16[i] = binary.LittleEndian.Uint16(raw[i*2 : i*2+2])
		}
		text = string(utf16.Decode(u16))
	case 1:
		text = string(raw)
	default:
		return "", false
	}
	var payload struct {
		Value struct {
			UserID any    `json:"userId"`
			UIN    string `json:"uin"`
		} `json:"value"`
	}
	if json.Unmarshal([]byte(text), &payload) != nil {
		return "", false
	}
	uid := ""
	switch v := payload.Value.UserID.(type) {
	case string:
		uid = v
	case float64:
		uid = fmt.Sprintf("%.0f", v)
	}
	if uid != account {
		return "", false
	}
	k := payload.Value.UIN
	if len(k) < 13 || len(k) > 256 {
		return "", false
	}
	return k, true
}

func zaloPCBackupKeyCandidates(account string) []string {
	home, err := os.UserHomeDir()
	if err != nil {
		return nil
	}
	dirs := []string{
		filepath.Join(home, "Library", "Application Support", "ZaloData", "Partitions", "zalo", "Local Storage", "leveldb"),
		filepath.Join(home, "Library", "Application Support", "ZaloData", "Local Storage", "leveldb"),
		filepath.Join(home, "Library", "Application Support", "ZaloPC", "Partitions", "zalo", "Local Storage", "leveldb"),
		filepath.Join(home, "Library", "Application Support", "ZaloPC", "Local Storage", "leveldb"),
		filepath.Join(home, "Library", "Application Support", "Zalo", "Local Storage", "leveldb"),
	}
	seen := map[string]bool{}
	var out []string
	for _, dir := range dirs {
		for _, k := range localKeyCandidatesInDir(dir, account) {
			if !seen[k] {
				seen[k] = true
				out = append(out, k)
			}
		}
	}
	return out
}

func localKeyCandidatesInDir(dir, account string) []string {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil
	}
	var paths []string
	for _, e := range entries {
		ext := strings.ToLower(filepath.Ext(e.Name()))
		if ext == ".ldb" || ext == ".log" {
			paths = append(paths, filepath.Join(dir, e.Name()))
		}
	}
	sort.Sort(sort.Reverse(sort.StringSlice(paths)))
	if len(paths) > 64 {
		paths = paths[:64]
	}
	seen := map[string]bool{}
	var keys []string
	for _, p := range paths {
		info, err := os.Lstat(p)
		if err != nil || !info.Mode().IsRegular() || info.Size() > localKeyReadLimit {
			continue
		}
		b, err := os.ReadFile(p)
		if err != nil {
			continue
		}
		var rows []levelDBKV
		if strings.EqualFold(filepath.Ext(p), ".ldb") {
			rows, _ = readLevelDBTable(b)
		} else {
			rows = readLevelDBLogRows(b)
		}
		for _, kv := range rows {
			if k, ok := extractBackupCredential(kv.key, kv.val, account); ok && !seen[k] {
				seen[k] = true
				keys = append(keys, k)
			}
		}
	}
	return keys
}
