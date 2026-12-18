package instagram

import (
	"net/http"
	"strings"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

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
