package zalo

import (
	"bytes"
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/amrakk/zcago/listener"
	"github.com/klauspost/compress/zstd"
)

//go:embed assets/sync_v2_helper.js
var syncV2HelperJS []byte

//go:embed assets/zproto_lib.js
var zprotoLibJS []byte

const (
	wsCmdSyncRequest      uint16 = 590
	wsCmdSyncMobileWakeUp uint16 = 592
)

type syncV2KeyPair struct {
	IKPub string `json:"ik_pub"`
	EKPub string `json:"ek_pub"`
}

func ensureSyncV2Scripts(dir string) (string, error) {
	helperPath := filepath.Join(dir, "sync_v2_helper.js")
	libPath := filepath.Join(dir, "zproto_lib.js")
	if err := os.WriteFile(helperPath, syncV2HelperJS, 0600); err != nil {
		return "", err
	}
	if err := os.WriteFile(libPath, zprotoLibJS, 0600); err != nil {
		return "", err
	}
	return helperPath, nil
}

func findNodeBinary() (string, error) {
	if p, err := exec.LookPath("node"); err == nil {
		return p, nil
	}
	for _, candidate := range []string{"/opt/homebrew/bin/node", "/usr/local/bin/node"} {
		if _, err := os.Stat(candidate); err == nil {
			return candidate, nil
		}
	}
	return "", errors.New("node_not_found")
}

func runSyncV2Helper(ctx context.Context, dir string, args ...string) ([]byte, error) {
	nodeBin, err := findNodeBinary()
	if err != nil {
		return nil, err
	}
	helperPath := filepath.Join(dir, "sync_v2_helper.js")
	if _, statErr := os.Stat(helperPath); statErr != nil {
		if helperPath, err = ensureSyncV2Scripts(dir); err != nil {
			return nil, err
		}
	}
	cmdArgs := append([]string{helperPath}, args...)
	cmd := exec.CommandContext(ctx, nodeBin, cmdArgs...)
	cmd.Dir = dir
	cmd.Env = append(os.Environ(), "SYNC_V2_DIR="+dir)
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		return nil, fmt.Errorf("sync_v2_helper_failed: %s", strings.TrimSpace(stderr.String()))
	}
	return stdout.Bytes(), nil
}

func syncV2GenerateKeys(ctx context.Context, dir string) (syncV2KeyPair, error) {
	out, err := runSyncV2Helper(ctx, dir, "gen-keys")
	if err != nil {
		return syncV2KeyPair{}, err
	}
	var keys syncV2KeyPair
	if err := json.Unmarshal(bytes.TrimSpace(out), &keys); err != nil || keys.IKPub == "" || keys.EKPub == "" {
		return syncV2KeyPair{}, errors.New("invalid_sync_v2_keys")
	}
	return keys, nil
}

func sendSyncV2WS(ctx context.Context, ln listener.Listener, syncID string, payload syncV2RequestBody) error {
	if ln == nil {
		return errors.New("listener_unavailable")
	}
	nowMs := time.Now().UnixMilli()
	wake := listener.WSPayload{
		Version: 1,
		CMD:     wsCmdSyncMobileWakeUp,
		SubCMD:  0,
		Data: map[string]any{
			"reqId":    fmt.Sprintf("req_592_%d", nowMs),
			"syncId":   syncID,
			"toDevice": 0,
		},
	}
	_ = ln.SendWS(ctx, wake, false)

	raw, err := json.Marshal(payload)
	if err != nil {
		return err
	}
	var dataMap map[string]any
	if err := json.Unmarshal(raw, &dataMap); err != nil {
		return err
	}
	req := listener.WSPayload{
		Version: 1,
		CMD:     wsCmdSyncRequest,
		SubCMD:  0,
		Data: map[string]any{
			"reqId": fmt.Sprintf("req_590_%d", nowMs),
			"data":  dataMap,
		},
	}
	return ln.SendWS(ctx, req, false)
}

const (
	syncV2MaxDecompressedBytes = 128 << 20
	syncV2MaxDecoderMemory     = 64 << 20
)

func decompressZstdIfNeeded(body []byte) []byte {
	if len(body) >= 4 && body[0] == 0x28 && body[1] == 0xb5 && body[2] == 0x2f && body[3] == 0xfd {
		dec, err := zstd.NewReader(bytes.NewReader(body), zstd.WithDecoderMaxMemory(syncV2MaxDecoderMemory))
		if err != nil {
			return body
		}
		defer dec.Close()
		plain, err := io.ReadAll(io.LimitReader(dec, syncV2MaxDecompressedBytes+1))
		if err == nil && len(plain) <= syncV2MaxDecompressedBytes {
			return plain
		}
	}
	return body
}

func (r *syncV2Registry) resolveSyncID(account, syncID string) (string, *syncV2RequestEntry, bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if syncID != "" {
		if e, ok := r.requests[syncID]; ok && e.account == account {
			return syncID, e, true
		}
		return "", nil, false
	}
	var newestID string
	var newest *syncV2RequestEntry
	for id, e := range r.requests {
		if e.account != account {
			continue
		}
		if newest == nil || e.created.After(newest.created) {
			newestID, newest = id, e
		}
	}
	if newest == nil {
		return "", nil, false
	}
	return newestID, newest, true
}

func (s *state) handleSyncV2BatchEvent(account string, raw json.RawMessage) {
	var ev struct {
		SyncID    string `json:"syncId"`
		SyncIDAlt string `json:"sync_id"`
		URL       string `json:"msgUrl"`
		URLAlt    string `json:"url"`
		IsLast    bool   `json:"isLast"`
		IsLastAlt bool   `json:"is_last"`
	}
	if json.Unmarshal(raw, &ev) != nil {
		return
	}
	batchURL := ev.URL
	if batchURL == "" {
		batchURL = ev.URLAlt
	}
	syncID := ev.SyncID
	if syncID == "" {
		syncID = ev.SyncIDAlt
	}
	isLast := ev.IsLast || ev.IsLastAlt
	if batchURL == "" {
		return
	}
	u, err := url.Parse(batchURL)
	if err != nil || !trustedCDN(u) {
		log.Printf("zalo sync_v2 rejected untrusted batch host=%s", safeURLHost(batchURL))
		return
	}
	resolvedID, _, ok := defaultSyncV2.resolveSyncID(account, syncID)
	if !ok {
		return
	}
	go s.importSyncV2Batch(account, resolvedID, batchURL, isLast)
}

func (s *state) importSyncV2Batch(account, syncID, batchURL string, isLast bool) {
	meta, err := s.importOneSyncV2Batch(account, syncID, batchURL)
	if err != nil {
		log.Printf("zalo sync_v2 batch failed sync=%s host=%s err=%v", shortSyncID(syncID), safeURLHost(batchURL), err)
		return
	}
	var pending []string
	var cleanupDir string
	defaultSyncV2.mu.Lock()
	if e, ok := defaultSyncV2.requests[syncID]; ok && e.account == account {
		if isLast {
			e.lastSeen = true
		}
		if meta > 0 && len(e.pendingURLs) > 0 {
			pending = e.pendingURLs
			e.pendingURLs = nil
		}
		if e.lastSeen && len(e.pendingURLs) == 0 && e.active == 0 && e.dir != "" {
			cleanupDir = e.dir
			e.dir = ""
			e.completedAt = time.Now()
		}
	}
	defaultSyncV2.mu.Unlock()
	for _, prev := range pending {
		if _, err := s.importOneSyncV2Batch(account, syncID, prev); err != nil {
			log.Printf("zalo sync_v2 replay failed sync=%s err=%v", shortSyncID(syncID), err)
		}
	}
	if len(pending) > 0 {
		defaultSyncV2.mu.Lock()
		if e, ok := defaultSyncV2.requests[syncID]; ok && e.account == account && e.lastSeen && len(e.pendingURLs) == 0 && e.active == 0 && e.dir != "" {
			cleanupDir = e.dir
			e.dir = ""
			e.completedAt = time.Now()
		}
		defaultSyncV2.mu.Unlock()
	}
	if cleanupDir != "" {
		_ = os.RemoveAll(cleanupDir)
	}
}

func (s *state) importOneSyncV2Batch(account, syncID, batchURL string) (int, error) {
	defaultSyncV2.mu.Lock()
	entry, ok := defaultSyncV2.requests[syncID]
	if !ok || entry.account != account || entry.dir == "" {
		defaultSyncV2.mu.Unlock()
		return 0, errors.New("sync_request_closed")
	}
	entry.active++
	dir := entry.dir
	partsMap := entry.partitions
	senders := entry.senders
	defaultSyncV2.mu.Unlock()
	defer func() {
		defaultSyncV2.mu.Lock()
		entry.active--
		defaultSyncV2.mu.Unlock()
	}()

	s.mu.RLock()
	c := s.client
	myName := s.name
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		return 0, errors.New("not_signed_in")
	}
	sc, err := c.GetContext()
	if err != nil {
		return 0, err
	}
	ctx, cancel := context.WithTimeout(s.ctx, 2*time.Minute)
	defer cancel()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, batchURL, nil)
	if err != nil {
		return 0, err
	}
	req.Header.Set("User-Agent", sc.UserAgent())
	httpClient := &http.Client{
		Jar:           sc.CookieJar(),
		Timeout:       2 * time.Minute,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	resp, err := httpClient.Do(req)
	if err != nil {
		return 0, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return 0, fmt.Errorf("http_%d", resp.StatusCode)
	}
	inPath := filepath.Join(dir, "batch_"+randomHex(6)+".bin")
	outPath := inPath + ".plain"
	defer os.Remove(inPath)
	defer os.Remove(outPath)
	inFile, err := os.OpenFile(inPath, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0600)
	if err != nil {
		return 0, err
	}
	written, copyErr := io.Copy(inFile, io.LimitReader(resp.Body, (128<<20)+1))
	closeErr := inFile.Close()
	if copyErr != nil || closeErr != nil || written > 128<<20 {
		return 0, errors.New("invalid_batch_size")
	}

	entry.mu.Lock()
	_, sessionStatErr := os.Stat(filepath.Join(dir, "sync_v2_session.bin"))
	hadSession := sessionStatErr == nil
	runOut, err := runSyncV2Helper(ctx, dir, "decrypt-batch", inPath, outPath)
	var plain []byte
	var readErr error
	if err == nil {
		plain, readErr = os.ReadFile(outPath)
	}
	entry.mu.Unlock()

	if err != nil {
		if !hadSession {
			defaultSyncV2.mu.Lock()
			if e, exists := defaultSyncV2.requests[syncID]; exists {
				e.pendingURLs = append(e.pendingURLs, batchURL)
			}
			defaultSyncV2.mu.Unlock()
		}
		return 0, err
	}
	if readErr != nil {
		return 0, readErr
	}
	records := splitSyncV2PlainRecords(plain)
	metaCount := 0
	for _, rec := range records {
		if rec.Kind == 1 {
			metaCount++
		}
	}
	var summary struct {
		Failed int `json:"failed"`
	}
	_ = json.Unmarshal(bytes.TrimSpace(runOut), &summary)
	if len(records) == 0 && summary.Failed > 0 && !hadSession {
		defaultSyncV2.mu.Lock()
		if e, exists := defaultSyncV2.requests[syncID]; exists {
			e.pendingURLs = append(e.pendingURLs, batchURL)
		}
		defaultSyncV2.mu.Unlock()
		return 0, nil
	}

	var rows []syncV2StoredRow
	for _, rec := range records {
		body := decompressZstdIfNeeded(rec.Body)
		parts, ok := parseSyncV2Chunk(body)
		if !ok {
			continue
		}
		for _, p := range parts {
			planned, exists := partsMap[p.ID]
			if !exists {
				continue
			}
			rows = append(rows, defaultSyncV2.toStoredRows(planned.ThreadID, planned.IsGroup, planned.GlobalID, p.Messages, senders, account, myName)...)
		}
	}
	imported, err := s.storeSyncV2Rows(ctx, account, rows)
	if err != nil {
		return metaCount, err
	}
	defaultSyncV2.mu.Lock()
	if e, exists := defaultSyncV2.requests[syncID]; exists {
		e.batches++
		e.imported += imported
		e.lastActivity = time.Now()
	}
	defaultSyncV2.mu.Unlock()
	log.Printf("zalo sync_v2 batch sync=%s bytes=%d meta=%d records=%d imported=%d failed=%d", shortSyncID(syncID), written, metaCount, len(records), imported, summary.Failed)
	return metaCount, nil
}
