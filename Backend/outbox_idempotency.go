package main

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"time"
)

var errIdempotencyConflict = errors.New("clientRequestID was already used for a different payload")

type outboxPayloadFingerprint struct {
	Kind             string `json:"kind"`
	ThreadID         string `json:"threadID"`
	Body             string `json:"body"`
	ReplyToMessageID string `json:"replyToMessageID,omitempty"`
	Filename         string `json:"filename,omitempty"`
	MimeType         string `json:"mimeType,omitempty"`
	ContentSHA256    string `json:"contentSHA256,omitempty"`
}

func fingerprintOutboxPayload(payload outboxPayloadFingerprint) (string, error) {
	serialized, err := json.Marshal(payload)
	if err != nil {
		return "", err
	}
	digest := sha256.Sum256(serialized)
	return hex.EncodeToString(digest[:]), nil
}

func fingerprintAttachmentPayload(threadID, filename, mimeType string, contents []byte) (string, error) {
	contentHash := sha256.Sum256(contents)
	return fingerprintOutboxPayload(outboxPayloadFingerprint{
		Kind:          "attachment",
		ThreadID:      threadID,
		Body:          filename,
		Filename:      filename,
		MimeType:      mimeType,
		ContentSHA256: hex.EncodeToString(contentHash[:]),
	})
}

// insertOutboxRequest makes clientRequestID idempotent for the exact operation
// payload. Reusing the ID with different content is a conflict, never a send.
func insertOutboxRequest(
	ctx context.Context,
	db *sql.DB,
	requestID, threadID, body, payloadHash string,
) (inserted bool, existingState string, err error) {
	result, err := db.ExecContext(ctx,
		`INSERT OR IGNORE INTO outbox (request_id, thread_id, body, created_at, payload_hash) VALUES (?, ?, ?, ?, ?)`,
		requestID, threadID, body, time.Now().UnixMilli(), payloadHash)
	if err != nil {
		return false, "", err
	}
	created, err := result.RowsAffected()
	if err != nil {
		return false, "", err
	}
	if created > 0 {
		return true, "", nil
	}
	var storedThreadID, storedBody, storedPayloadHash string
	if err := db.QueryRowContext(ctx,
		`SELECT thread_id, body, payload_hash, state FROM outbox WHERE request_id=?`, requestID,
	).Scan(&storedThreadID, &storedBody, &storedPayloadHash, &existingState); err != nil {
		return false, "", err
	}
	if storedThreadID != threadID || storedBody != body || storedPayloadHash == "" || storedPayloadHash != payloadHash {
		return false, "", errIdempotencyConflict
	}
	return false, existingState, nil
}
