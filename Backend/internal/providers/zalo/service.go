package zalo

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/amrakk/zcago/session"
)

// serviceRequest uses only service endpoints supplied by the authenticated
// session. Redirects are refused so credentials cannot leave the allowlist.
func serviceRequest(ctx context.Context, sc session.Context, service, path string, payload any) (json.RawMessage, error) {
	services := sc.GetZpwService(service)
	if len(services) == 0 {
		return nil, errors.New("missing service")
	}
	u, err := url.Parse(services[0])
	if err != nil || u.Scheme != "https" || u.User != nil || (u.Port() != "" && u.Port() != "443") || !trustedZaloService(u.Hostname()) {
		return nil, errors.New("invalid service")
	}
	raw, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	params, err := sealParams(sc.SecretKey().Bytes(), raw)
	if err != nil {
		return nil, err
	}
	u.Path = strings.TrimRight(u.Path, "/") + path
	q := u.Query()
	q.Set("params", params)
	q.Set("zpw_ver", strconv.FormatUint(uint64(sc.APIVersion()), 10))
	q.Set("zpw_type", strconv.FormatUint(uint64(sc.APIType()), 10))
	q.Set("nretry", "0")
	u.RawQuery = q.Encode()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", sc.UserAgent())
	req.Header.Set("Referer", "https://chat.zalo.me/")
	req.Header.Set("Origin", "https://chat.zalo.me")
	client := &http.Client{Jar: sc.CookieJar(), Timeout: 30 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := client.Do(req)
	if err != nil {
		return nil, errors.New("service request failed")
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return nil, fmt.Errorf("service status %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, (16<<20)+1))
	if err != nil || len(body) > 16<<20 {
		return nil, errors.New("invalid service response")
	}
	var outer responseEnvelope
	if json.Unmarshal(body, &outer) != nil || outer.Code != 0 {
		return nil, errors.New("service rejected request")
	}
	var encrypted string
	if json.Unmarshal(outer.Data, &encrypted) == nil && encrypted != "" {
		plain, e := openPayload(sc.SecretKey().Bytes(), encrypted)
		if e != nil {
			return nil, e
		}
		var inner responseEnvelope
		if json.Unmarshal(plain, &inner) != nil || inner.Code != 0 {
			return nil, errors.New("service rejected request")
		}
		var wrapped string
		if json.Unmarshal(inner.Data, &wrapped) == nil && json.Valid([]byte(wrapped)) {
			return json.RawMessage(wrapped), nil
		}
		return inner.Data, nil
	}
	return outer.Data, nil
}
