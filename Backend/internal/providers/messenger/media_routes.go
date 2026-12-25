package messenger

import (
	"context"
	"database/sql"
	"errors"
	messengermedia "messenger-native/backend/internal/providers/messenger/media"
	"net/http"
	"net/url"
	"strings"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waMediaTransport"
)

func registerMediaDownloadRoute(mux *http.ServeMux, state *messengerRuntime, db *sql.DB) {
	mux.HandleFunc("GET /v1/media/{attachmentID}", func(w http.ResponseWriter, r *http.Request) {
		attID := r.PathValue("attachmentID")
		isPreviewOnly := r.URL.Query().Get("variant") == "preview"
		var messageID, playableURL, previewURL, mimeType, directPath, mediaType, objectID, serverMediaType string
		var mediaKey, fileSHA256, fileEncSHA256, localData []byte
		var attachmentKind string
		var isEncrypted int
		var urlExpiresAt int64
		if err := db.QueryRowContext(r.Context(), `SELECT message_id, playable_url, preview_url, mime_type, direct_path, media_type, media_key, file_sha256, file_enc_sha256, is_encrypted, local_data, object_id, server_media_type, url_expires_at, attachment_kind FROM message_attachments WHERE attachment_id=?`, attID).Scan(&messageID, &playableURL, &previewURL, &mimeType, &directPath, &mediaType, &mediaKey, &fileSHA256, &fileEncSHA256, &isEncrypted, &localData, &objectID, &serverMediaType, &urlExpiresAt, &attachmentKind); err != nil {
			http.Error(w, "media is unavailable", http.StatusNotFound)
			return
		}
		if len(localData) > 0 {
			if isPreviewOnly && strings.HasPrefix(strings.ToLower(mimeType), "video/") {
				http.Error(w, "preview image is unavailable", http.StatusNotFound)
				return
			}
			writeMedia(w, localData, mimeType)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 60*time.Second)
		defer cancel()

		// Receiver-fetch stickers resolve dynamically via GraphQL before CDN download (mautrix-meta from-whatsapp.go).
		if strings.HasPrefix(playableURL, "receiver-fetch://") {
			receiverFetchID := strings.TrimPrefix(playableURL, "receiver-fetch://")
			state.mu.RLock()
			client, status := state.client, state.status
			state.mu.RUnlock()
			if client == nil || status != "connected" {
				http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
				return
			}
			rfMedia, err := client.FetchReceiverFetchMedia(ctx, receiverFetchID)
			if err != nil || rfMedia == nil || rfMedia.URL == "" {
				http.Error(w, "Messenger sticker download failed", http.StatusBadGateway)
				return
			}
			effectiveMIME := firstNonEmpty(rfMedia.MimeType, mimeType)
			_, _ = db.ExecContext(ctx, `UPDATE message_attachments SET playable_url=?, mime_type=CASE WHEN ?!='' THEN ? ELSE mime_type END WHERE attachment_id=?`, rfMedia.URL, effectiveMIME, effectiveMIME, attID)
			payload, remoteMIME, err := fetchMetaMedia(ctx, state, rfMedia.URL, effectiveMIME)
			if err != nil {
				http.Error(w, "Messenger media download failed", http.StatusBadGateway)
				return
			}
			writeMedia(w, payload, firstNonEmpty(effectiveMIME, remoteMIME))
			return
		}

		if isEncrypted != 0 && len(mediaKey) > 0 {
			if isPreviewOnly {
				http.Error(w, "preview image is unavailable", http.StatusNotFound)
				return
			}
			waType := waMediaTypeFromString(mediaType)
			effectiveDirectPath := directPath
			if effectiveDirectPath == "" && strings.HasPrefix(playableURL, "/") {
				effectiveDirectPath = playableURL
			} else if effectiveDirectPath == "" && playableURL != "" {
				if parsed, err := url.Parse(playableURL); err == nil {
					effectiveDirectPath = parsed.RequestURI()
				}
			}

			state.mu.RLock()
			waClient := state.waClient
			fbClient, status, userID := state.client, state.status, state.userID
			state.mu.RUnlock()
			if (waClient == nil || !waClient.IsConnected()) && fbClient != nil && status == "connected" && userID > 0 {
				state.historyMu.Lock()
				_, _ = getOrRegisterE2EEDevice(ctx, state, fbClient, userID)
				state.historyMu.Unlock()
				state.mu.RLock()
				waClient = state.waClient
				state.mu.RUnlock()
			}

			if waClient != nil && effectiveDirectPath != "" {
				integral := &waMediaTransport.WAMediaTransport_Integral{
					DirectPath:    &effectiveDirectPath,
					MediaKey:      mediaKey,
					FileSHA256:    fileSHA256,
					FileEncSHA256: fileEncSHA256,
				}
				payload, err := waClient.DownloadFB(ctx, integral, waType)
				if err != nil && (errors.Is(err, whatsmeow.ErrMediaDownloadFailedWith403) || errors.Is(err, whatsmeow.ErrMediaDownloadFailedWith404) || errors.Is(err, whatsmeow.ErrMediaDownloadFailedWith410)) && objectID != "" {
					if resignedPath, refreshErr := refreshE2EEAttachmentDirectPath(ctx, state, attID, messageID, objectID, firstNonEmpty(serverMediaType, mediaType, "file"), effectiveDirectPath); refreshErr == nil && resignedPath != "" {
						integral.DirectPath = &resignedPath
						payload, err = waClient.DownloadFB(ctx, integral, waType)
					}
				}
				if err == nil && len(payload) > 0 {
					writeMedia(w, payload, mimeType)
					return
				}
			}
			candidates := []string{playableURL, previewURL}
			if attachmentKind == "link" {
				candidates = []string{previewURL}
			}
			for _, candidate := range candidates {
				if !strings.HasPrefix(candidate, "https://") {
					continue
				}
				encryptedPayload, remoteMIME, err := fetchMetaMedia(ctx, state, candidate, mimeType)
				if err == nil && len(encryptedPayload) > 0 {
					if decrypted, decErr := messengermedia.DecryptWhatsAppMedia(encryptedPayload, mediaKey, fileSHA256, fileEncSHA256, waType); decErr == nil && len(decrypted) > 0 {
						writeMedia(w, decrypted, firstNonEmpty(mimeType, remoteMIME))
						return
					}
				}
			}
			http.Error(w, "encrypted Messenger media could not be decrypted", http.StatusBadGateway)
			return
		}

		// Lightspeed media: proactively refresh if near expiry, otherwise download and refresh once on 401/403/404/410.
		if isAttachmentURLExpired(urlExpiresAt, time.Now()) {
			if freshPlayable, freshPreview, refreshErr := refreshLightspeedAttachmentURL(ctx, state, attID, playableURL, previewURL); refreshErr == nil {
				playableURL = firstNonEmpty(freshPlayable, playableURL)
				previewURL = firstNonEmpty(freshPreview, previewURL)
			}
		}

		if isPreviewOnly {
			if previewURL == "" {
				http.Error(w, "preview image is unavailable", http.StatusNotFound)
				return
			}
			payload, remoteMIME, err := fetchMetaMedia(ctx, state, previewURL, "")
			if err != nil && isMediaExpiredHTTPStatus(err) {
				if _, freshPreview, refreshErr := refreshLightspeedAttachmentURL(ctx, state, attID, playableURL, previewURL); refreshErr == nil && freshPreview != "" {
					previewURL = freshPreview
					payload, remoteMIME, err = fetchMetaMedia(ctx, state, previewURL, "")
				}
			}
			if err != nil || len(payload) == 0 {
				http.Error(w, "Messenger preview download failed", http.StatusBadGateway)
				return
			}
			writeMedia(w, payload, remoteMIME)
			return
		}

		downloadFirstCandidate := func(pURL, prevURL string) ([]byte, string, error) {
			// Link destinations are never media download candidates.
			if attachmentKind == "link" {
				pURL = ""
			}
			var lastErr error
			seen := make(map[string]struct{}, 2)
			for _, candidate := range []string{pURL, prevURL} {
				if candidate == "" {
					continue
				}
				if _, dup := seen[candidate]; dup {
					continue
				}
				seen[candidate] = struct{}{}
				payload, remoteMIME, dlErr := fetchMetaMedia(ctx, state, candidate, mimeType)
				if dlErr == nil && len(payload) > 0 {
					return payload, remoteMIME, nil
				}
				lastErr = dlErr
			}
			if lastErr == nil {
				return nil, "", errors.New("media URL is unavailable")
			}
			return nil, "", lastErr
		}

		if playableURL == "" && previewURL == "" {
			http.Error(w, "media URL is unavailable", http.StatusNotFound)
			return
		}
		payload, remoteMIME, err := downloadFirstCandidate(playableURL, previewURL)
		if err != nil && isMediaExpiredHTTPStatus(err) {
			if freshPlayable, freshPreview, refreshErr := refreshLightspeedAttachmentURL(ctx, state, attID, playableURL, previewURL); refreshErr == nil {
				payload, remoteMIME, err = downloadFirstCandidate(freshPlayable, freshPreview)
			}
		}
		if err != nil {
			http.Error(w, "Messenger media download failed", http.StatusBadGateway)
			return
		}
		writeMedia(w, payload, firstNonEmpty(mimeType, remoteMIME))
	})
}

func registerMediaProxyRoute(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/media/proxy", func(w http.ResponseWriter, r *http.Request) {
		mediaURL := r.URL.Query().Get("url")
		if _, err := validateMetaMediaURL(mediaURL); err != nil {
			http.Error(w, "media URL is not allowed", http.StatusForbidden)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 60*time.Second)
		defer cancel()
		payload, mimeType, err := fetchMetaMedia(ctx, state, mediaURL, "")
		if err != nil {
			http.Error(w, "Messenger media download failed", http.StatusBadGateway)
			return
		}
		writeMedia(w, payload, mimeType)
	})
}
