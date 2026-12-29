package messenger

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"hash/maphash"
	"io"
	msgstore "messenger-native/backend/internal/providers/messenger/storage/messages"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/types"
	"go.mau.fi/mautrix-meta/pkg/messagix/useragent"
)

const (
	maxMediaDownloadBytes = 100 * 1024 * 1024
	mediaExpiryBuffer     = 5 * time.Minute
)

type mediaHTTPStatusError struct {
	StatusCode int
}

func (e mediaHTTPStatusError) Error() string {
	return fmt.Sprintf("Messenger media download failed with HTTP %d", e.StatusCode)
}

func isMediaExpiredHTTPStatus(err error) bool {
	var statusErr mediaHTTPStatusError
	if errors.As(err, &statusErr) {
		return statusErr.StatusCode == http.StatusUnauthorized ||
			statusErr.StatusCode == http.StatusForbidden ||
			statusErr.StatusCode == http.StatusNotFound ||
			statusErr.StatusCode == http.StatusGone
	}
	return false
}

var cdnMediaHTTPClient = &http.Client{
	Timeout: 60 * time.Second,
	CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
		return http.ErrUseLastResponse
	},
}

func addMediaCDNHeaders(hdr http.Header, mimeHint string) {
	hdr.Set("Accept", "*/*")
	family := strings.Split(strings.ToLower(strings.TrimSpace(mimeHint)), "/")[0]
	switch family {
	case "image":
		hdr.Set("Accept", "image/avif,image/webp,*/*")
		hdr.Set("Sec-Fetch-Dest", "image")
	case "video":
		hdr.Set("Sec-Fetch-Dest", "video")
	case "audio":
		hdr.Set("Sec-Fetch-Dest", "audio")
	default:
		hdr.Set("Sec-Fetch-Dest", "empty")
	}
	hdr.Set("Sec-Fetch-Mode", "no-cors")
	hdr.Set("Sec-Fetch-Site", "cross-site")
	hdr.Set("User-Agent", useragent.UserAgent)
	hdr.Set("sec-ch-ua", useragent.SecCHUserAgent)
	hdr.Set("sec-ch-ua-platform", useragent.SecCHPlatform)
	hdr.Del("Referer")
}

func requiresAuthenticatedMediaCookies(host string) bool {
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	for _, domain := range []string{"facebook.com", "messenger.com", "instagram.com"} {
		if host == domain || strings.HasSuffix(host, "."+domain) {
			return true
		}
	}
	return false
}

func downloadCDNMediaURL(ctx context.Context, rawURL, mimeHint string) ([]byte, string, error) {
	parsedURL, err := validateMetaMediaURL(rawURL)
	if err != nil {
		return nil, "", err
	}
	for redirectCount := 0; redirectCount <= 5; redirectCount++ {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, parsedURL.String(), nil)
		if err != nil {
			return nil, "", fmt.Errorf("prepare media request: %w", err)
		}
		addMediaCDNHeaders(req.Header, mimeHint)
		resp, err := cdnMediaHTTPClient.Do(req)
		if err != nil {
			return nil, "", fmt.Errorf("Messenger media download failed: %w", err)
		}
		if resp.StatusCode >= 300 && resp.StatusCode < 400 {
			locationRaw := resp.Header.Get("Location")
			_ = resp.Body.Close()
			if redirectCount == 5 {
				return nil, "", errors.New("Messenger media redirected too many times")
			}
			location, parseErr := url.Parse(locationRaw)
			if parseErr != nil || locationRaw == "" {
				return nil, "", errors.New("Messenger media redirect is invalid")
			}
			parsedURL = parsedURL.ResolveReference(location)
			parsedURL, err = validateMetaMediaURL(parsedURL.String())
			if err != nil {
				return nil, "", err
			}
			continue
		}
		payload, readErr := io.ReadAll(io.LimitReader(resp.Body, maxMediaDownloadBytes+1))
		_ = resp.Body.Close()
		if resp.StatusCode < 200 || resp.StatusCode >= 300 {
			return nil, "", mediaHTTPStatusError{StatusCode: resp.StatusCode}
		}
		if readErr != nil {
			return nil, "", fmt.Errorf("read media body: %w", readErr)
		}
		if len(payload) > maxMediaDownloadBytes {
			return nil, "", errors.New("Messenger media exceeded size limit")
		}
		return payload, resp.Header.Get("Content-Type"), nil
	}
	return nil, "", errors.New("Messenger media download failed")
}

func fetchMetaMedia(ctx context.Context, state *messengerRuntime, rawURL, mimeHint string) ([]byte, string, error) {
	parsedURL, err := validateMetaMediaURL(rawURL)
	if err != nil {
		return nil, "", err
	}
	payload, contentType, err := downloadCDNMediaURL(ctx, parsedURL.String(), mimeHint)
	if err == nil {
		return payload, contentType, nil
	}
	if !isMediaExpiredHTTPStatus(err) || !requiresAuthenticatedMediaCookies(parsedURL.Hostname()) || state == nil {
		return nil, "", err
	}

	// Only use messagix authenticated HTTP client for non-CDN Meta hosts when anonymous CDN fetch gets 401/403.
	state.mu.RLock()
	client, status := state.client, state.status
	state.mu.RUnlock()
	if client == nil || status != "connected" {
		return nil, "", err
	}
	headers := make(http.Header)
	addMediaCDNHeaders(headers, mimeHint)
	for redirectCount := 0; redirectCount <= 5; redirectCount++ {
		response, body, requestErr := client.GetHTTP().MakeRequestOnceNoRedirect(ctx, parsedURL.String(), http.MethodGet, headers, nil, types.NONE)
		if response != nil {
			client.GetCookies().UpdateFromResponse(response)
		}
		if requestErr != nil || response == nil {
			return nil, "", err
		}
		if response.StatusCode >= 300 && response.StatusCode < 400 {
			if redirectCount == 5 {
				return nil, "", errors.New("Messenger media redirected too many times")
			}
			locationRaw := response.Header.Get("Location")
			location, parseErr := url.Parse(locationRaw)
			if parseErr != nil || locationRaw == "" {
				return nil, "", errors.New("Messenger media redirect is invalid")
			}
			parsedURL = parsedURL.ResolveReference(location)
			parsedURL, validateErr := validateMetaMediaURL(parsedURL.String())
			if validateErr != nil {
				return nil, "", validateErr
			}
			if !requiresAuthenticatedMediaCookies(parsedURL.Hostname()) {
				return downloadCDNMediaURL(ctx, parsedURL.String(), mimeHint)
			}
			continue
		}
		if response.StatusCode < 200 || response.StatusCode >= 300 {
			return nil, "", mediaHTTPStatusError{StatusCode: response.StatusCode}
		}
		if len(body) > maxMediaDownloadBytes {
			return nil, "", errors.New("Messenger media exceeded size limit")
		}
		return body, response.Header.Get("Content-Type"), nil
	}
	return nil, "", err
}

// Allocate a wake-up channel only when a second request has to wait.
// Network I/O runs outside mu, so canceled waiters can leave immediately.
type mediaRefreshLock struct {
	mu   sync.Mutex
	held bool
	wake chan struct{}
}

func (l *mediaRefreshLock) acquire(ctx context.Context) error {
	for {
		l.mu.Lock()
		if err := ctx.Err(); err != nil {
			l.mu.Unlock()
			return err
		}
		if !l.held {
			l.held = true
			l.mu.Unlock()
			return nil
		}
		if l.wake == nil {
			l.wake = make(chan struct{})
		}
		wake := l.wake
		l.mu.Unlock()
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-wake:
		}
	}
}

func (l *mediaRefreshLock) release() {
	l.mu.Lock()
	l.held = false
	if l.wake != nil {
		close(l.wake)
		l.wake = nil
	}
	l.mu.Unlock()
}

var mediaLockSeed = maphash.MakeSeed()

// Bound memory across long sessions. Collisions only serialize unrelated refreshes.
func (s *messengerRuntime) mediaLockForKey(key string) *mediaRefreshLock {
	return &s.mediaRefreshLocks[maphash.String(mediaLockSeed, key)%uint64(len(s.mediaRefreshLocks))]
}

func isAttachmentURLExpired(expiresAtMS int64, now time.Time) bool {
	if expiresAtMS <= 0 {
		return false
	}
	return now.Add(mediaExpiryBuffer).UnixMilli() >= expiresAtMS
}

func refreshLightspeedAttachmentURL(ctx context.Context, state *messengerRuntime, attachmentID, previousPlayable, previousPreview string) (string, string, error) {
	if state == nil || state.db == nil {
		return "", "", errors.New("backend storage unavailable")
	}
	state.mu.RLock()
	client, status := state.client, state.status
	state.mu.RUnlock()
	if client == nil || status != "connected" {
		return "", "", errors.New("Messenger is not connected")
	}

	var messageID, threadID string
	var msgTimestamp int64
	if err := state.db.QueryRowContext(ctx, `SELECT m.id, m.thread_id, m.timestamp FROM message_attachments a JOIN messages m ON m.id = a.message_id WHERE a.attachment_id=?`, attachmentID).Scan(&messageID, &threadID, &msgTimestamp); err != nil {
		return "", "", err
	}
	if messageID == "" || threadID == "" {
		return "", "", errors.New("attachment message reference is incomplete")
	}

	lock := state.mediaLockForKey("ls:" + threadID)
	if err := lock.acquire(ctx); err != nil {
		return "", "", err
	}
	defer lock.release()

	// Another concurrent image request in the same thread may have already refreshed this attachment.
	var curPlayable, curPreview string
	var curExpires int64
	if err := state.db.QueryRowContext(ctx, `SELECT playable_url, preview_url, url_expires_at FROM message_attachments WHERE attachment_id=?`, attachmentID).Scan(&curPlayable, &curPreview, &curExpires); err == nil {
		if (curPlayable != "" && curPlayable != previousPlayable && !isAttachmentURLExpired(curExpires, time.Now())) ||
			(curPreview != "" && curPreview != previousPreview && !isAttachmentURLExpired(curExpires, time.Now())) {
			return curPlayable, curPreview, nil
		}
	}

	targetThreadKey, err := strconv.ParseInt(threadID, 10, 64)
	if err != nil || targetThreadKey <= 0 {
		return "", "", errors.New("invalid thread ID")
	}
	fetchThreadKey := targetThreadKey
	if hasCutovers, tblErr := msgstore.TableExistsInDB(ctx, state.db, "thread_cutovers"); tblErr == nil && hasCutovers {
		var openIDStr string
		if scanErr := state.db.QueryRowContext(ctx, `SELECT open_thread_id FROM thread_cutovers WHERE e2ee_thread_id=?`, threadID).Scan(&openIDStr); scanErr == nil && openIDStr != "" {
			if parsedOpen, parseErr := strconv.ParseInt(openIDStr, 10, 64); parseErr == nil && parsedOpen > 0 {
				fetchThreadKey = parsedOpen
			}
		}
	}

	if _, _, err := executeLightspeedHistoryFetch(ctx, state, client, fetchThreadKey, msgTimestamp+1, messageID, targetThreadKey); err != nil {
		return "", "", err
	}
	var newPlayable, newPreview string
	if err := state.db.QueryRowContext(ctx, `SELECT playable_url, preview_url FROM message_attachments WHERE attachment_id=?`, attachmentID).Scan(&newPlayable, &newPreview); err != nil {
		return "", "", err
	}
	if newPlayable == "" && newPreview == "" {
		return "", "", errors.New("refreshed media URL not found")
	}
	return newPlayable, newPreview, nil
}

func refreshE2EEAttachmentDirectPath(ctx context.Context, state *messengerRuntime, attachmentID, messageID, objectID, serverMediaType, previousDirectPath string) (string, error) {
	if state == nil || state.db == nil {
		return "", errors.New("backend storage unavailable")
	}
	if objectID == "" || serverMediaType == "" {
		return "", errors.New("encrypted attachment lacks object_id or server_media_type for resign")
	}
	state.mu.RLock()
	client, status, userID := state.client, state.status, state.userID
	state.mu.RUnlock()
	if client == nil || status != "connected" || userID <= 0 {
		return "", errors.New("Messenger is not connected")
	}
	var threadID string
	var msgTimestamp int64
	if err := state.db.QueryRowContext(ctx, `SELECT thread_id, timestamp FROM messages WHERE id=?`, messageID).Scan(&threadID, &msgTimestamp); err != nil {
		return "", err
	}

	lock := state.mediaLockForKey("e2ee:" + threadID)
	if err := lock.acquire(ctx); err != nil {
		return "", err
	}
	defer lock.release()

	var currentPath string
	if err := state.db.QueryRowContext(ctx, `SELECT direct_path FROM message_attachments WHERE attachment_id=?`, attachmentID).Scan(&currentPath); err == nil {
		if currentPath != "" && currentPath != previousDirectPath {
			return currentPath, nil
		}
	}

	state.historyMu.Lock()
	device, err := readHistoryDevice(ctx, state.db, userID)
	state.historyMu.Unlock()
	if err != nil || device == nil || device.ID == "" {
		return "", errors.New("encrypted history device is not enrolled")
	}
	resignedPath, err := client.GetSecureHistoryClient().ResignAttachmentPath(ctx, device, threadID, messageID, objectID, serverMediaType, time.UnixMilli(msgTimestamp))
	if err != nil {
		return "", err
	}
	if _, err := state.db.ExecContext(ctx, `UPDATE message_attachments SET direct_path=? WHERE attachment_id=?`, resignedPath, attachmentID); err != nil && !errors.Is(err, sql.ErrNoRows) {
		return "", err
	}
	return resignedPath, nil
}
