package zalo

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	"net/url"
	"sort"
	"strconv"
	"sync"
	"time"

	"github.com/amrakk/zcago/session"
	"github.com/amrakk/zcago/listener"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

// Control polling is separate from message polling. Return only VoIP controls
// and the cursor needed for the next poll, never unrelated control contents.
type zaloControlQueue struct {
	LastID string   `json:"lastId"`
	IDs    []string `json:"ids"`
}
type zaloControlCursor struct {
	LastAction string                      `json:"lastActionId"`
	Other      string                      `json:"lastActionIdOther"`
	Queues     map[string]zaloControlQueue `json:"queues"`
}

func initialCallCursor() zaloControlCursor {
	queues := map[string]zaloControlQueue{}
	for _, id := range []string{"4", "5", "14", "17", "18", "19", "20"} {
		queues[id] = zaloControlQueue{LastID: "1", IDs: []string{}}
	}
	return zaloControlCursor{LastAction: "1", Other: "1", Queues: queues}
}

func validCursorNumber(s string) bool {
	if len(s) == 0 || len(s) > 20 {
		return false
	}
	_, err := strconv.ParseUint(s, 10, 64)
	return err == nil
}

func updateCallCursor(cursor zaloControlCursor, data map[string]json.RawMessage) zaloControlCursor {
	var reset string
	if json.Unmarshal(data["resetLastActionId"], &reset) == nil && validCursorNumber(reset) && reset != "0" {
		cursor.LastAction, cursor.Other = reset, "1"
		for id := range cursor.Queues {
			cursor.Queues[id] = zaloControlQueue{LastID: reset, IDs: []string{}}
		}
		return cursor
	}
	var last string
	if json.Unmarshal(data["lastActionId"], &last) == nil && validCursorNumber(last) && cursorNewer(last, cursor.LastAction) {
		cursor.LastAction = last
	}
	var statuses map[string]struct {
		LastID string            `json:"lastId"`
		IDs    []json.RawMessage `json:"ids"`
	}
	if json.Unmarshal(data["queueStatus"], &statuses) != nil {
		return cursor
	}
	for id, status := range statuses {
		q, ok := cursor.Queues[id]
		if !ok {
			continue
		}
		if validCursorNumber(status.LastID) && cursorNewer(status.LastID, q.LastID) {
			q.LastID = status.LastID
		}
		q.IDs = []string{}
		seen := map[string]bool{}
		for _, raw := range status.IDs {
			var val string
			if json.Unmarshal(raw, &val) != nil {
				val = string(raw)
			}
			if validCursorNumber(val) && !seen[val] && !cursorNewer(val, q.LastID) {
				q.IDs = append(q.IDs, val)
				seen[val] = true
			}
		}
		sort.Slice(q.IDs, func(i, j int) bool { return cursorNewer(q.IDs[i], q.IDs[j]) })
		if len(q.IDs) > 10 {
			q.IDs = q.IDs[:10]
		}
		sort.Slice(q.IDs, func(i, j int) bool { return cursorNewer(q.IDs[j], q.IDs[i]) })
		cursor.Queues[id] = q
	}
	return cursor
}
func cursorNewer(a, b string) bool {
	x, e1 := strconv.ParseUint(a, 10, 64)
	y, e2 := strconv.ParseUint(b, 10, 64)
	return e1 == nil && e2 == nil && x > y
}

func callControls(data map[string]json.RawMessage) []json.RawMessage {
	var controls []struct {
		Content json.RawMessage `json:"content"`
	}
	_ = json.Unmarshal(data["controls"], &controls)
	out := []json.RawMessage{}
	for _, item := range controls {
		rawContent := item.Content
		var wrapped string
		if json.Unmarshal(rawContent, &wrapped) == nil && json.Valid([]byte(wrapped)) {
			rawContent = json.RawMessage(wrapped)
		}
		var content map[string]json.RawMessage
		if json.Unmarshal(rawContent, &content) != nil {
			continue
		}
		var kind string
		_ = json.Unmarshal(content["act_type"], &kind)
		if kind != "voip" {
			continue
		}
		var act string
		_ = json.Unmarshal(content["act"], &act)
		log.Printf("zalo call control: act=%s", act)
		var raw string
		if json.Unmarshal(content["data"], &raw) == nil && json.Valid([]byte(raw)) {
			content["data"] = json.RawMessage(raw)
		}
		encoded, err := json.Marshal(content)
		if err == nil {
			out = append(out, encoded)
		}
	}
	return out
}

func pollCallControls(ctx context.Context, sc session.Context, cursor zaloControlCursor) (map[string]json.RawMessage, error) {
	queues, err := json.Marshal(cursor.Queues)
	if err != nil {
		return nil, err
	}
	params := cursor.LastAction + "," + cursor.Other + "," + base64.StdEncoding.EncodeToString(queues) + ",1"
	// The control endpoint is separate from the SDK's service map.
	u := url.URL{Scheme: "https", Host: "p4-ctl-chat.zaloapp.com", Path: "/"}
	query := u.Query()
	query.Set("zpw_ver", strconv.FormatUint(uint64(sc.APIVersion()), 10))
	query.Set("zpw_type", strconv.FormatUint(uint64(sc.APIType()), 10))
	query.Set("params", params)
	query.Set("ts", strconv.FormatInt(time.Now().Unix(), 10))
	u.RawQuery = query.Encode()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", sc.UserAgent())
	req.Header.Set("Referer", "https://chat.zalo.me/")
	client := &http.Client{Jar: sc.CookieJar(), Timeout: 35 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := client.Do(req)
	if err != nil {
		return nil, errors.New("control request failed")
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return nil, errors.New("control request rejected")
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, (8<<20)+1))
	if err != nil || len(body) > 8<<20 {
		return nil, errors.New("invalid control response")
	}
	var outer responseEnvelope
	if json.Unmarshal(body, &outer) != nil || outer.Code != 0 {
		return nil, errors.New("invalid control envelope")
	}
	raw := outer.Data
	var encrypted string
	if json.Unmarshal(raw, &encrypted) == nil && encrypted != "" {
		plain, err := openPayload(sc.SecretKey().Bytes(), encrypted)
		if err != nil {
			return nil, err
		}
		var inner responseEnvelope
		if json.Unmarshal(plain, &inner) != nil || inner.Code != 0 {
			return nil, errors.New("invalid control payload")
		}
		raw = inner.Data
	}
	var data map[string]json.RawMessage
	if json.Unmarshal(raw, &data) != nil {
		return nil, errors.New("invalid control data")
	}
	var nested map[string]json.RawMessage
	if json.Unmarshal(data["data"], &nested) == nil && nested != nil {
		data = nested
	}
	return data, nil
}

type voipAccountQueue struct {
	queue []json.RawMessage
	wake  chan struct{}
}

var voipQueuesStore sync.Map // *state -> map[string]*voipAccountQueue

func (s *state) voipAccountStateLocked(account string) *voipAccountQueue {
	var accounts map[string]*voipAccountQueue
	if raw, ok := voipQueuesStore.Load(s); ok {
		accounts = raw.(map[string]*voipAccountQueue)
	} else {
		m := make(map[string]*voipAccountQueue)
		actual, _ := voipQueuesStore.LoadOrStore(s, m)
		accounts = actual.(map[string]*voipAccountQueue)
	}
	q := accounts[account]
	if q == nil {
		q = &voipAccountQueue{wake: make(chan struct{}, 1)}
		accounts[account] = q
	}
	if q.wake == nil {
		q.wake = make(chan struct{}, 1)
	}
	return q
}

func (s *state) voipWakeChan(account string) chan struct{} {
	s.voipMu.Lock()
	defer s.voipMu.Unlock()
	return s.voipAccountStateLocked(account).wake
}

func (s *state) enqueueVoIPControl(account string, event listener.VoIPEvent) {
	data := json.RawMessage(bytes.TrimSpace(event.Data))
	if len(data) == 0 || !json.Valid(data) {
		data = json.RawMessage("{}")
	}
	payload := map[string]any{
		"act_type": "voip",
		"act":      event.Action,
		"data":     data,
	}
	encoded, err := json.Marshal(payload)
	if err != nil {
		return
	}
	log.Printf("zalo ws voip control: act=%s", event.Action)
	s.voipMu.Lock()
	q := s.voipAccountStateLocked(account)
	if len(q.queue) >= 64 {
		q.queue = append([]json.RawMessage(nil), q.queue[1:]...)
	}
	q.queue = append(q.queue, encoded)
	wake := q.wake
	s.voipMu.Unlock()
	select {
	case wake <- struct{}{}:
	default:
	}
}

func (s *state) drainVoIPControls(account string) []json.RawMessage {
	s.voipMu.Lock()
	defer s.voipMu.Unlock()
	raw, ok := voipQueuesStore.Load(s)
	if !ok {
		return nil
	}
	q := raw.(map[string]*voipAccountQueue)[account]
	if q == nil || len(q.queue) == 0 {
		return nil
	}
	out := q.queue
	q.queue = nil
	return out
}

func (s *state) callControlPoll(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	client := s.client
	hasListener := s.listener != nil
	s.mu.RUnlock()
	if client == nil || client.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	var in struct {
		Cursor *zaloControlCursor `json:"cursor"`
	}
	if !decode(w, r, &in) {
		return
	}
	cursor := initialCallCursor()
	if in.Cursor != nil {
		c := in.Cursor
		if !validCursorNumber(c.LastAction) || !validCursorNumber(c.Other) {
			http.Error(w, "Invalid cursor", 400)
			return
		}
		cursor.LastAction, cursor.Other = c.LastAction, c.Other
		for id, q := range c.Queues {
			if _, ok := cursor.Queues[id]; !ok || !validCursorNumber(q.LastID) || len(q.IDs) > 10 {
				http.Error(w, "Invalid queue", 400)
				return
			}
			for _, v := range q.IDs {
				if !validCursorNumber(v) {
					http.Error(w, "Invalid queue ID", 400)
					return
				}
			}
			cursor.Queues[id] = q
		}
	}
	if events := s.drainVoIPControls(account); len(events) > 0 {
		httpapi.WriteJSON(w, map[string]any{"cursor": cursor, "events": events})
		return
	}
	if hasListener {
		wake := s.voipWakeChan(account)
		timer := time.NewTimer(20 * time.Second)
		defer timer.Stop()
		select {
		case <-wake:
			events := s.drainVoIPControls(account)
			if events == nil {
				events = []json.RawMessage{}
			}
			httpapi.WriteJSON(w, map[string]any{"cursor": cursor, "events": events})
			return
		case <-timer.C:
			httpapi.WriteJSON(w, map[string]any{"cursor": cursor, "events": []json.RawMessage{}})
			return
		case <-r.Context().Done():
			return
		}
	}
	sc, err := client.GetContext()
	if err != nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	data, err := pollCallControls(r.Context(), sc, cursor)
	if err != nil {
		log.Printf("zalo call controls poll failed: %v", err)
		http.Error(w, "Call controls unavailable", 502)
		return
	}
	httpapi.WriteJSON(w, map[string]any{"cursor": updateCallCursor(cursor, data), "events": callControls(data)})
}
