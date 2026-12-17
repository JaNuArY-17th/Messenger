package messenger

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"maunium.net/go/mautrix/bridgev2"
)

func TestWriteNativeLoginFailurePreservesStructuredSafeError(t *testing.T) {
	handler := errorEnvelopeHandler(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		err := fmt.Errorf("wrapped login failure: %w", bridgev2.RespError{
			ErrCode:    "FI.MAU.META_GOOGLE_RECAPTCHA",
			Err:        "Meta requires an unsupported web verification step",
			StatusCode: http.StatusBadRequest,
		})
		writeNativeLoginFailure(w, err, http.StatusUnauthorized, "Native sign-in failed.")
	}))
	request := httptest.NewRequest(http.MethodPost, "/v1/login/native/steps", nil)
	request.Header.Set(requestIDHeader, "login-check-123")
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, request)

	if response.Code != http.StatusBadRequest {
		t.Fatalf("status = %d, want %d", response.Code, http.StatusBadRequest)
	}
	var result apiError
	if err := json.Unmarshal(response.Body.Bytes(), &result); err != nil {
		t.Fatalf("decode error response: %v", err)
	}
	if result.Error.Code != "FI.MAU.META_GOOGLE_RECAPTCHA" || result.Error.Message != "Meta requires an unsupported web verification step" || result.Error.RequestID != "login-check-123" {
		t.Fatalf("error = %#v", result.Error)
	}
}

func TestWriteNativeLoginFailureDoesNotExposeUnknownError(t *testing.T) {
	const secretMarker = "sensitive-upstream-detail"
	handler := errorEnvelopeHandler(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		writeNativeLoginFailure(w, errors.New(secretMarker), http.StatusUnauthorized, "Native sign-in failed.")
	}))
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, httptest.NewRequest(http.MethodPost, "/v1/login/native/steps", nil))

	if strings.Contains(response.Body.String(), secretMarker) {
		t.Fatal("unknown login error leaked into the API response")
	}
	var result apiError
	if err := json.Unmarshal(response.Body.Bytes(), &result); err != nil {
		t.Fatalf("decode error response: %v", err)
	}
	if result.Error.Message != "Native sign-in failed." || result.Error.Code != "authentication_required" {
		t.Fatalf("fallback error = %#v", result.Error)
	}
}
