package zalo

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/amrakk/zcago"
	"github.com/amrakk/zcago/config"
	"github.com/amrakk/zcago/model"
)

// The SDK does not expose preloadConversations. This adapter uses the authenticated
// session's conversation service and the same AES-CBC envelope as zcago.
func sealParams(key []byte, data []byte) (string, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return "", err
	}
	padding := aes.BlockSize - len(data)%aes.BlockSize
	plain := make([]byte, len(data)+padding)
	copy(plain, data)
	for i := len(data); i < len(plain); i++ {
		plain[i] = byte(padding)
	}
	cipher.NewCBCEncrypter(block, make([]byte, aes.BlockSize)).CryptBlocks(plain, plain)
	return base64.StdEncoding.EncodeToString(plain), nil
}

func openPayload(key []byte, encoded string) ([]byte, error) {
	// Zalo may percent-encode the base64 ciphertext. PathUnescape preserves '+'.
	decoded, err := url.PathUnescape(encoded)
	if err != nil {
		return nil, errors.New("invalid encrypted response")
	}
	data, err := base64.StdEncoding.DecodeString(decoded)
	if err != nil || len(data) == 0 || len(data)%aes.BlockSize != 0 {
		return nil, errors.New("invalid encrypted response")
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	cipher.NewCBCDecrypter(block, make([]byte, aes.BlockSize)).CryptBlocks(data, data)
	n := int(data[len(data)-1])
	if n < 1 || n > aes.BlockSize || n > len(data) {
		return nil, errors.New("invalid response padding")
	}
	for _, b := range data[len(data)-n:] {
		if int(b) != n {
			return nil, errors.New("invalid response padding")
		}
	}
	return data[:len(data)-n], nil
}

type responseEnvelope struct {
	Code int             `json:"error_code"`
	Data json.RawMessage `json:"data"`
}

// Decode each message independently so one changed field cannot discard a
// whole inbox. RawMessage preserves large numeric IDs without float rounding.
func decodePreloadMessages(raw json.RawMessage) ([]model.TMessage, int, int, error) {
	if len(raw) == 0 || string(raw) == "null" {
		return nil, 0, 0, nil
	}
	var items []json.RawMessage
	if err := json.Unmarshal(raw, &items); err != nil {
		return nil, 0, 0, errors.New("invalid message list")
	}
	result := make([]model.TMessage, 0, len(items))
	rejected := 0
	for _, item := range items {
		var fields map[string]json.RawMessage
		if json.Unmarshal(item, &fields) != nil || fields == nil {
			rejected++
			continue
		}
		for _, field := range []string{"msgId", "cliMsgId", "uidFrom", "idTo", "ts", "userId", "uin", "realMsgId", "actionId", "topOut", "topOutTimeOut", "topOutImprTimeOut"} {
			v := fields[field]
			if len(v) > 0 && v[0] >= '0' && v[0] <= '9' {
				fields[field], _ = json.Marshal(string(v))
			}
		}
		for _, field := range []string{"status", "ttl", "cmd", "st", "at"} {
			var value string
			if json.Unmarshal(fields[field], &value) == nil {
				if _, err := strconv.ParseInt(value, 10, 64); err == nil {
					fields[field] = json.RawMessage(value)
				}
			}
		}
		data, err := json.Marshal(fields)
		if err != nil {
			rejected++
			continue
		}
		var m model.TMessage
		if json.Unmarshal(data, &m) != nil || m.MsgID == "" {
			rejected++
			continue
		}
		result = append(result, m)
	}
	return result, len(items), rejected, nil
}

func preload(ctx context.Context, c zcago.API, local map[string]string) (preloadResult, error) {
	sc, err := c.GetContext()
	if err != nil || sc == nil {
		return preloadResult{}, errors.New("missing Zalo session")
	}
	services := sc.GetZpwService("conversation")
	if len(services) == 0 {
		return preloadResult{}, errors.New("missing conversation service")
	}
	base, err := url.Parse(services[0])
	if err != nil || base.Scheme != "https" || base.User != nil || (base.Port() != "" && base.Port() != "443") || !trustedZaloService(base.Hostname()) {
		return preloadResult{}, errors.New("invalid conversation service")
	}
	ids, err := json.Marshal(local)
	if err != nil {
		return preloadResult{}, err
	}
	payload, err := json.Marshal(map[string]string{"threadIdLocalMsgId": string(ids), "imei": sc.IMEI()})
	if err != nil {
		return preloadResult{}, err
	}
	encrypted, err := sealParams(sc.SecretKey().Bytes(), payload)
	if err != nil {
		return preloadResult{}, err
	}
	base.Path = strings.TrimRight(base.Path, "/") + "/api/preloadconvers/get-last-msgs"
	q := base.Query()
	q.Set("params", encrypted)
	q.Set("zpw_ver", strconv.FormatUint(uint64(sc.APIVersion()), 10))
	q.Set("zpw_type", strconv.FormatUint(uint64(sc.APIType()), 10))
	q.Set("nretry", "0")
	base.RawQuery = q.Encode()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, base.String(), nil)
	if err != nil {
		return preloadResult{}, err
	}
	req.Header.Set("User-Agent", sc.UserAgent())
	req.Header.Set("Origin", config.DefaultURL.String())
	req.Header.Set("Referer", config.DefaultURL.String()+"/")
	req.Header.Set("Accept", "application/json")
	client := &http.Client{Jar: sc.CookieJar(), Timeout: 30 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := client.Do(req)
	if err != nil {
		return preloadResult{}, errors.New("conversation request failed")
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return preloadResult{}, fmt.Errorf("conversation request status %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 16<<20+1))
	if err != nil || len(body) > 16<<20 {
		return preloadResult{}, errors.New("invalid conversation response")
	}
	return decodePreloadDetailed(body, sc.SecretKey().Bytes())
}

func trustedZaloService(host string) bool {
	host = strings.ToLower(host)
	for _, domain := range []string{"zalo.me", "zaloapp.com", "zalo.vn", "zadn.vn"} {
		if host == domain || strings.HasSuffix(host, "."+domain) {
			return true
		}
	}
	return false
}

type preloadMessage = struct {
	Message model.TMessage
	Group   bool
}

type preloadResult struct {
	Messages []preloadMessage
	Received int
	Rejected int
}

func decodePreload(body, key []byte) ([]preloadMessage, error) {
	result, err := decodePreloadDetailed(body, key)
	return result.Messages, err
}

func decodePreloadDetailed(body, key []byte) (preloadResult, error) {
	var result preloadResult
	var outer responseEnvelope
	if json.Unmarshal(body, &outer) != nil || outer.Code != 0 {
		return result, errors.New("invalid outer response")
	}
	var encoded string
	if json.Unmarshal(outer.Data, &encoded) != nil || encoded == "" {
		return result, errors.New("missing encrypted response")
	}
	plain, err := openPayload(key, encoded)
	if err != nil {
		return result, err
	}
	var inner responseEnvelope
	if json.Unmarshal(plain, &inner) != nil || inner.Code != 0 {
		return result, errors.New("invalid inner response")
	}
	data := inner.Data
	// Some responses wrap the decrypted data in a JSON string.
	var text string
	if json.Unmarshal(data, &text) == nil {
		data = json.RawMessage(text)
	}
	var fields map[string]json.RawMessage
	if json.Unmarshal(data, &fields) != nil || fields == nil {
		return result, errors.New("invalid conversation data")
	}
	found := false
	for _, part := range []struct {
		name  string
		group bool
	}{{"msgs", false}, {"pageMsgs", false}, {"groupMsgs", true}} {
		raw, ok := fields[part.name]
		if !ok || string(raw) == "null" {
			continue
		}
		found = true
		msgs, count, rejected, err := decodePreloadMessages(raw)
		if err != nil {
			return result, err
		}
		result.Received += count
		result.Rejected += rejected
		for _, m := range msgs {
			result.Messages = append(result.Messages, preloadMessage{m, part.group})
		}
	}
	if raw, ok := fields["allmsgs"]; ok && string(raw) != "null" {
		found = true
		var items []json.RawMessage
		if json.Unmarshal(raw, &items) != nil {
			return result, errors.New("invalid allmsgs list")
		}
		for _, item := range items {
			var marker struct {
				IsGroup json.RawMessage `json:"isGroup"`
				IDTo    json.RawMessage `json:"idTo"`
			}
			_ = json.Unmarshal(item, &marker)
			var isGroup bool
			if json.Unmarshal(marker.IsGroup, &isGroup) != nil {
				var n int
				_ = json.Unmarshal(marker.IsGroup, &n)
				isGroup = n != 0
			}
			var id string
			_ = json.Unmarshal(marker.IDTo, &id)
			isGroup = isGroup || strings.HasPrefix(id, "g")
			list := append(append([]byte{'['}, item...), ']')
			msgs, count, rejected, err := decodePreloadMessages(list)
			if err != nil {
				return result, err
			}
			result.Received += count
			result.Rejected += rejected
			for _, m := range msgs {
				result.Messages = append(result.Messages, preloadMessage{m, isGroup})
			}
		}
	}
	// Some responses contain only per-conversation snapshots. The enclosing
	// conversation supplies the destination when the message omits it.
	if raw, ok := fields["conversations"]; ok && string(raw) != "null" {
		found = true
		var conversations []struct {
			ID    json.RawMessage `json:"conv_id"`
			Last  json.RawMessage `json:"last_msgs"`
			Group json.RawMessage `json:"isGroup"`
		}
		if json.Unmarshal(raw, &conversations) != nil {
			return result, errors.New("invalid conversation list")
		}
		for _, conv := range conversations {
			var id string
			if json.Unmarshal(conv.ID, &id) != nil {
				id = string(conv.ID)
			}
			group := strings.HasPrefix(id, "g") && len(id) > 1
			var flag bool
			if json.Unmarshal(conv.Group, &flag) == nil && flag {
				group = true
			}
			var n int
			if json.Unmarshal(conv.Group, &n) == nil && n != 0 {
				group = true
			}
			id = strings.TrimPrefix(strings.TrimPrefix(strings.TrimPrefix(strings.TrimPrefix(id, "g-"), "u-"), "g"), "u")
			var items []json.RawMessage
			if len(conv.Last) == 0 || string(conv.Last) == "null" {
				continue
			}
			var wrapped string
			if json.Unmarshal(conv.Last, &wrapped) == nil {
				conv.Last = json.RawMessage(wrapped)
			}
			if json.Unmarshal(conv.Last, &items) != nil {
				result.Rejected++
				continue
			}
			for _, item := range items {
				var obj map[string]json.RawMessage
				if json.Unmarshal(item, &obj) != nil || obj == nil {
					result.Received++
					result.Rejected++
					continue
				}
				if len(obj["idTo"]) == 0 && id != "" {
					obj["idTo"], _ = json.Marshal(id)
				}
				item, _ = json.Marshal(obj)
				list := append(append([]byte{'['}, item...), ']')
				msgs, count, rejected, err := decodePreloadMessages(list)
				if err != nil {
					return result, err
				}
				result.Received += count
				result.Rejected += rejected
				for _, m := range msgs {
					result.Messages = append(result.Messages, preloadMessage{m, group})
				}
			}
		}
	}
	if !found {
		return result, errors.New("unrecognized conversation schema")
	}
	return result, nil
}

// One worker per authenticated session. WebSocket failures cannot block the
// initial HTTP preload. Reconnect and manual refresh wake the same worker.
func (s *state) preloadConversations(ctx context.Context, c zcago.API, account string, wake <-chan struct{}) {
	delay := 5 * time.Second
	for ctx.Err() == nil {
		s.mu.Lock()
		s.syncStatus = "loading"
		s.mu.Unlock()
		s.revision.Add(1)
		result, err := preload(ctx, c, map[string]string{})
		if ctx.Err() != nil {
			return
		}
		if err == nil {
			s.updateCounts("preload", func(c *messageCounts) {
				c.Received += int64(result.Received)
				c.Decoded += int64(len(result.Messages))
				c.Rejected += int64(result.Rejected)
			})
			saveErrors := 0
			for _, item := range result.Messages {
				if ctx.Err() != nil {
					return
				}
				var m model.Message
				if item.Group {
					m = model.NewGroupMessage(account, model.TGroupMessage{TMessage: item.Message})
				} else {
					m = model.NewUserMessage(account, item.Message)
				}
				inserted, saveErr := s.saveMessage(account, m, item.Group, true)
				skipped := errors.Is(saveErr, errInvalidMessage) || errors.Is(saveErr, errInvalidThread)
				s.updateCounts("preload", func(c *messageCounts) {
					if skipped {
						c.Rejected++
					} else if saveErr != nil {
						c.SaveErrors++
					} else if inserted {
						c.Inserted++
					} else {
						c.Duplicates++
					}
				})
				if saveErr != nil && !skipped {
					saveErrors++
				}
			}
			err = evaluatePreloadOutcome(result, saveErrors)
		}
		s.mu.Lock()
		if err == nil {
			s.syncStatus = "ready"
			s.diagnostics.PreloadError = ""
		} else {
			s.syncStatus = "preload_error"
			s.diagnostics.PreloadError = preloadErrorCategory(err)
		}
		s.mu.Unlock()
		s.revision.Add(1)
		if err == nil {
			go s.hydrateDirectProfiles(ctx, c, account)
			delay = 5 * time.Second
			select {
			case <-ctx.Done():
				return
			case <-wake:
			case <-time.After(60 * time.Second):
			}
		} else {
			logPreloadFailure(s, err)
			select {
			case <-ctx.Done():
				return
			case <-wake:
			case <-time.After(delay):
			}
			delay = min(delay*2, time.Minute)
		}
	}
}

func evaluatePreloadOutcome(result preloadResult, saveErrors int) error {
	if saveErrors > 0 {
		return errors.New("partial preload")
	}
	if result.Received > 0 && len(result.Messages) == 0 {
		return errors.New("partial preload")
	}
	return nil
}

func preloadErrorCategory(err error) string {
	switch err.Error() {
	case "partial preload":
		return "partial"
	case "empty preload unconfirmed":
		return "empty_unconfirmed"
	case "unrecognized conversation schema", "invalid conversation data", "invalid message list", "invalid allmsgs list", "invalid inner response", "invalid outer response":
		return "schema"
	case "missing encrypted response", "invalid encrypted response", "invalid response padding":
		return "decrypt"
	}
	return "request"
}

func logPreloadFailure(s *state, err error) {
	// The retry delay bounds repeated logs. Only a fixed category is emitted.
	log.Printf("Zalo conversation preload failed category=%s", preloadErrorCategory(err))
}

func (s *state) hydrateDirectProfiles(ctx context.Context, c zcago.API, account string) {
	rows, err := s.db.QueryContext(ctx, "SELECT id FROM zalo_threads WHERE account=? AND is_group=0 AND updated>0 AND (avatar='' OR title=substr(id,3))", account)
	if err != nil {
		return
	}
	var ids []string
	for rows.Next() {
		var key string
		if rows.Scan(&key) == nil {
			ids = append(ids, strings.TrimPrefix(key, "u-"))
		}
	}
	rows.Close()
	for len(ids) > 0 && ctx.Err() == nil {
		n := min(50, len(ids))
		profiles, err := c.GetUserInfo(ctx, ids[:n]...)
		ids = ids[n:]
		if err != nil || profiles == nil {
			continue
		}
		for id, p := range profiles.ChangedProfiles {
			if p.UserId == "" {
				p.UserId = id
			}
			_, _ = s.db.ExecContext(ctx, "UPDATE zalo_threads SET title=CASE WHEN ?<>'' THEN ? ELSE title END,avatar=CASE WHEN ?<>'' THEN ? ELSE avatar END WHERE account=? AND id=?", display(p), display(p), p.Avatar, p.Avatar, account, threadKey(p.UserId, false))
		}
		s.revision.Add(1)
	}
}
