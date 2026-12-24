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
	return doServiceRequest(ctx, sc, http.MethodGet, service, path, payload)
}

func servicePostRequest(ctx context.Context, sc session.Context, service, path string, payload any) (json.RawMessage, error) {
	return doServiceRequest(ctx, sc, http.MethodPost, service, path, payload)
}

func doServiceRequest(ctx context.Context, sc session.Context, method, service, path string, payload any) (json.RawMessage, error) {
	return doServiceRequestParams(ctx, sc, method, service, path, payload, false)
}

// Zalo Business auto-reply writes use encrypted query parameters and an empty POST body.
func serviceQueryPostParams(ctx context.Context, sc session.Context, service, path string, payload any, post bool) (json.RawMessage, error) {
	method := http.MethodGet
	if post {
		method = http.MethodPost
	}
	return doServiceRequestParams(ctx, sc, method, service, path, payload, true)
}

func doServiceRequestParams(ctx context.Context, sc session.Context, method, service, path string, payload any, queryParams bool) (json.RawMessage, error) {
	services := sc.GetZpwService(service)
	if len(services) == 0 && service == "voice_call" {
		services = []string{"https://voicecall-wpa.chat.zalo.me"}
	}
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
	q.Set("zpw_ver", strconv.FormatUint(uint64(sc.APIVersion()), 10))
	q.Set("zpw_type", strconv.FormatUint(uint64(sc.APIType()), 10))
	q.Set("nretry", "0")

	var bodyReader io.Reader
	if method == http.MethodPost && !queryParams {
		form := url.Values{}
		form.Set("params", params)
		bodyReader = strings.NewReader(form.Encode())
	} else {
		q.Set("params", params)
		if method == http.MethodPost {
			bodyReader = strings.NewReader("")
		}
	}
	u.RawQuery = q.Encode()

	req, err := http.NewRequestWithContext(ctx, method, u.String(), bodyReader)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", sc.UserAgent())
	req.Header.Set("Referer", "https://chat.zalo.me/")
	req.Header.Set("Origin", "https://chat.zalo.me")
	if method == http.MethodPost {
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	}
	client := &http.Client{Jar: sc.CookieJar(), Timeout: 30 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := client.Do(req)
	if err != nil {
		return nil, errors.New("service_request_failed")
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return nil, fmt.Errorf("status_%d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, (16<<20)+1))
	if err != nil || len(body) > 16<<20 {
		return nil, errors.New("invalid_service_response")
	}
	var outer responseEnvelope
	if json.Unmarshal(body, &outer) != nil {
		return nil, errors.New("invalid_service_json")
	}
	if outer.Code != 0 {
		return nil, fmt.Errorf("zalo_error_%d", outer.Code)
	}
	var encrypted string
	if json.Unmarshal(outer.Data, &encrypted) == nil && encrypted != "" {
		plain, e := openPayload(sc.SecretKey().Bytes(), encrypted)
		if e != nil {
			return nil, e
		}
		var inner responseEnvelope
		if json.Unmarshal(plain, &inner) != nil {
			return nil, errors.New("invalid_inner_json")
		}
		if inner.Code != 0 {
			return nil, fmt.Errorf("zalo_error_%d", inner.Code)
		}
		var wrapped string
		if json.Unmarshal(inner.Data, &wrapped) == nil && json.Valid([]byte(wrapped)) {
			return json.RawMessage(wrapped), nil
		}
		return inner.Data, nil
	}
	return outer.Data, nil
}
