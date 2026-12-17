package messenger

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestAccountScopeAllowsPublicRoutesWithoutSession(t *testing.T) {
	state := &messengerRuntime{}
	handler := errorEnvelopeHandler(accountScopeHandler(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}), state))
	for _, path := range []string{"/v1/health", "/v1/login/native/steps", "/v1/login/native/cancel", "/v1/login/cookies"} {
		response := httptest.NewRecorder()
		handler.ServeHTTP(response, httptest.NewRequest(http.MethodPost, path, nil))
		if response.Code != http.StatusNoContent {
			t.Errorf("%s status = %d, want 204", path, response.Code)
		}
	}
}

func TestAccountScopeRequiresMatchingActiveAccount(t *testing.T) {
	state := &messengerRuntime{userID: 12345}
	handler := errorEnvelopeHandler(accountScopeHandler(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}), state))

	for _, test := range []struct {
		name       string
		accountID  string
		wantStatus int
		wantCode   string
	}{
		{name: "matching", accountID: "12345", wantStatus: http.StatusNoContent},
		{name: "missing", wantStatus: http.StatusBadRequest, wantCode: "invalid_request"},
		{name: "stale account", accountID: "98765", wantStatus: http.StatusConflict, wantCode: "conflict"},
	} {
		t.Run(test.name, func(t *testing.T) {
			request := httptest.NewRequest(http.MethodGet, "/v1/threads/page", nil)
			if test.accountID != "" {
				request.Header.Set(accountIDHeader, test.accountID)
			}
			response := httptest.NewRecorder()
			handler.ServeHTTP(response, request)
			if response.Code != test.wantStatus {
				t.Fatalf("status = %d, want %d: %s", response.Code, test.wantStatus, response.Body.String())
			}
			if test.wantCode != "" {
				var body apiError
				if err := json.Unmarshal(response.Body.Bytes(), &body); err != nil {
					t.Fatal(err)
				}
				if body.Error.Code != test.wantCode {
					t.Fatalf("error code = %q, want %q", body.Error.Code, test.wantCode)
				}
			}
		})
	}

	state.userID = 0
	request := httptest.NewRequest(http.MethodGet, "/v1/threads/page", nil)
	request.Header.Set(accountIDHeader, "12345")
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, request)
	if response.Code != http.StatusUnauthorized {
		t.Fatalf("signed-out status = %d, want 401", response.Code)
	}
}

func TestAccountScopeAddsValidatedIdentityToRequestContext(t *testing.T) {
	state := &messengerRuntime{userID: 12345}
	handler := accountScopeHandler(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(accountIDFromContext(r.Context())))
	}), state)
	request := httptest.NewRequest(http.MethodGet, "/v1/threads/page", nil)
	request.Header.Set(accountIDHeader, "12345")
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, request)
	if response.Code != http.StatusOK || response.Body.String() != "12345" {
		t.Fatalf("validated account context response = (%d, %q), want (200, 12345)", response.Code, response.Body.String())
	}
}
