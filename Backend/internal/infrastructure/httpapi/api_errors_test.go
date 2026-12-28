package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestErrorEnvelopeHandlerWrapsHTTPError(t *testing.T) {
	handler := ErrorEnvelopeHandler(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
	}))
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, httptest.NewRequest(http.MethodGet, "/v1/test", nil))

	if response.Code != http.StatusServiceUnavailable {
		t.Fatalf("status = %d, want %d", response.Code, http.StatusServiceUnavailable)
	}
	if response.Header().Get("Content-Type") != "application/json" {
		t.Fatalf("content type = %q, want application/json", response.Header().Get("Content-Type"))
	}
	requestID := response.Header().Get(requestIDHeader)
	if !validRequestID.MatchString(requestID) {
		t.Fatalf("generated request ID %q is invalid", requestID)
	}
	var result apiError
	if err := json.Unmarshal(response.Body.Bytes(), &result); err != nil {
		t.Fatalf("decode error envelope: %v", err)
	}
	if result.Error.Code != "service_unavailable" || result.Error.Message != "Messenger is not connected" || result.Error.RequestID != requestID {
		t.Fatalf("error = %#v", result.Error)
	}
}

func TestErrorEnvelopeHandlerEchoesRequestIDAndRejectsInvalidID(t *testing.T) {
	handler := ErrorEnvelopeHandler(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))

	request := httptest.NewRequest(http.MethodGet, "/v1/test", nil)
	request.Header.Set(requestIDHeader, "swift-request-123")
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, request)
	if response.Header().Get(requestIDHeader) != "swift-request-123" {
		t.Fatalf("echoed request ID = %q", response.Header().Get(requestIDHeader))
	}
	if response.Code != http.StatusNoContent {
		t.Fatalf("status = %d, want %d", response.Code, http.StatusNoContent)
	}

	request = httptest.NewRequest(http.MethodGet, "/v1/test", nil)
	request.Header.Set(requestIDHeader, "invalid request id")
	response = httptest.NewRecorder()
	handler.ServeHTTP(response, request)
	if response.Code != http.StatusBadRequest {
		t.Fatalf("invalid ID status = %d, want %d", response.Code, http.StatusBadRequest)
	}
	var result apiError
	if err := json.Unmarshal(response.Body.Bytes(), &result); err != nil {
		t.Fatalf("decode invalid ID response: %v", err)
	}
	if result.Error.Code != "invalid_request" || result.Error.RequestID == "" {
		t.Fatalf("invalid ID error = %#v", result.Error)
	}
}

func TestErrorEnvelopeHandlerPreservesSuccessAndStructuredErrors(t *testing.T) {
	for _, test := range []struct {
		name string
		code int
		body string
		want string
	}{
		{name: "success", code: http.StatusOK, body: `{"ok":true}`, want: `{"ok":true}`},
		{name: "structured error", code: http.StatusUnauthorized, body: `{"state":"invalid_pin"}`, want: `{"state":"invalid_pin"}`},
	} {
		t.Run(test.name, func(t *testing.T) {
			handler := ErrorEnvelopeHandler(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				w.Header().Set("Content-Type", "application/json")
				w.WriteHeader(test.code)
				_, _ = w.Write([]byte(test.body))
			}))
			response := httptest.NewRecorder()
			handler.ServeHTTP(response, httptest.NewRequest(http.MethodGet, "/v1/test", nil))
			if response.Code != test.code || response.Body.String() != test.body {
				t.Fatalf("response = %d %q, want %d %q", response.Code, response.Body.String(), test.code, test.body)
			}
		})
	}
}

func TestSessionVerificationErrors(t *testing.T) {
	for _, test := range []struct {
		err     error
		status  int
		message string
	}{
		{nil, 401, "Session rejected"},
		{errors.New("private upstream details"), 401, "Session rejected"},
		{context.DeadlineExceeded, 503, "Session verification unavailable"},
		{context.Canceled, 503, "Session verification unavailable"},
		{io.EOF, 503, "Session verification unavailable"},
		{io.ErrUnexpectedEOF, 503, "Session verification unavailable"},
		{fmt.Errorf("wrapped: %w", &net.DNSError{Err: "private upstream details"}), 503, "Session verification unavailable"},
	} {
		w := httptest.NewRecorder()
		WriteSessionVerificationError(w, test.err, "Session rejected")
		if w.Code != test.status || w.Body.String() != test.message+"\n" {
			t.Errorf("unexpected response: %d %q", w.Code, w.Body.String())
		}
	}
}

func TestAPIErrorCodeGoneAndUnsupported(t *testing.T) {
	if got := apiErrorCode(http.StatusGone); got != "gone" {
		t.Fatalf("apiErrorCode(410) = %q, want %q", got, "gone")
	}
	if got := apiErrorCode(http.StatusNotImplemented); got != "unsupported" {
		t.Fatalf("apiErrorCode(501) = %q, want %q", got, "unsupported")
	}
}
