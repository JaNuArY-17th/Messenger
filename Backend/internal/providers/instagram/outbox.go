package instagram

import (
	"context"
	"database/sql"
	"net/http"
	"strings"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

type sendReservation struct {
	Created   bool
	State     string
	MessageID string
}

// reserveInstagramSend atomically claims a client requestID for an account and
// verifies payload equivalence when the same requestID is replayed.
func (s *runtimeState) reserveInstagramSend(ctx context.Context, account, requestID, threadID, fingerprint string) (sendReservation, bool, error) {
	res, err := s.db.ExecContext(ctx, "INSERT OR IGNORE INTO instagram_sends(account,request_id,thread_id,body,state,created_at) VALUES(?,?,?,?, 'pending',?)",
		account, requestID, threadID, fingerprint, time.Now().UnixMilli())
	if err != nil {
		return sendReservation{}, false, err
	}
	count, _ := res.RowsAffected()
	if count > 0 {
		return sendReservation{Created: true}, false, nil
	}
	var existingThread, existingBody, state, messageID string
	err = s.db.QueryRowContext(ctx, "SELECT thread_id,body,state,message_id FROM instagram_sends WHERE account=? AND request_id=?", account, requestID).Scan(&existingThread, &existingBody, &state, &messageID)
	if err != nil || existingThread != threadID || existingBody != fingerprint {
		return sendReservation{}, true, nil
	}
	return sendReservation{Created: false, State: state, MessageID: messageID}, false, nil
}

func pruneOldInstagramSends(ctx context.Context, db *sql.DB) {
	if db == nil {
		return
	}
	cutoff := time.Now().Add(-30 * 24 * time.Hour).UnixMilli()
	_, _ = db.ExecContext(ctx, "DELETE FROM instagram_sends WHERE state IN ('sent','confirmed','not_sent','upload_failed') AND created_at>0 AND created_at<?", cutoff)
}

type uncertainSend struct {
	RequestID string `json:"clientRequestID"`
	ThreadID  string `json:"threadID"`
	Body      string `json:"body"`
	CreatedAt int64  `json:"createdAt"`
}

func (s *runtimeState) outbox(w http.ResponseWriter, r *http.Request) {
	account := s.account()
	rows, err := s.db.QueryContext(r.Context(), "SELECT request_id,thread_id,body,created_at FROM instagram_sends WHERE account=? AND (state='uncertain' OR (state='pending' AND created_at<?)) ORDER BY created_at DESC LIMIT 100", account, time.Now().Add(-2*time.Minute).UnixMilli())
	if err != nil {
		fail(w)
		return
	}
	defer rows.Close()
	items := []uncertainSend{}
	for rows.Next() {
		var item uncertainSend
		if err = rows.Scan(&item.RequestID, &item.ThreadID, &item.Body, &item.CreatedAt); err != nil {
			fail(w)
			return
		}
		if text, _, ok := strings.Cut(item.Body, "\x00"); ok {
			item.Body = text
		}
		if strings.HasPrefix(item.Body, "media:") {
			item.Body = "Media"
		}
		if strings.HasPrefix(item.Body, "sticker:") {
			item.Body = "Sticker"
		}
		items = append(items, item)
	}
	if rows.Err() != nil {
		fail(w)
		return
	}
	httpapi.WriteJSON(w, items)
}

func (s *runtimeState) resolveSend(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var input struct {
		Delivered *bool `json:"delivered"`
	}
	if !decode(w, r, &input) {
		return
	}
	if !validID(id) || input.Delivered == nil {
		http.Error(w, "Invalid resolution", 400)
		return
	}
	state := "not_sent"
	if *input.Delivered {
		state = "confirmed"
	}
	result, err := s.db.ExecContext(r.Context(), "UPDATE instagram_sends SET state=? WHERE account=? AND request_id=? AND (state='uncertain' OR (state='pending' AND created_at<?))", state, s.account(), id, time.Now().Add(-2*time.Minute).UnixMilli())
	if err != nil {
		fail(w)
		return
	}
	count, err := result.RowsAffected()
	if err != nil || count == 0 {
		http.Error(w, "Send not found", 404)
		return
	}
	httpapi.WriteJSON(w, map[string]string{"state": state})
}
