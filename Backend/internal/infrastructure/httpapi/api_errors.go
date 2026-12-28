package httpapi

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"regexp"
	"strings"
	"sync/atomic"
)

const requestIDHeader = "X-Request-ID"

var validRequestID = regexp.MustCompile(`^[A-Za-z0-9._:-]{1,128}$`)
var requestIDFallbackCounter atomic.Uint64

type apiError struct {
	Error apiErrorDetail `json:"error"`
}

type apiErrorDetail struct {
	Code      string `json:"code"`
	Message   string `json:"message"`
	RequestID string `json:"requestID"`
}

// ErrorEnvelopeHandler upgrades the legacy http.Error responses to a stable
// JSON contract without changing successful payloads or route implementations.
func ErrorEnvelopeHandler(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requestID := r.Header.Get(requestIDHeader)
		invalidRequestID := requestID != "" && !validRequestID.MatchString(requestID)
		if requestID == "" || invalidRequestID {
			requestID = newRequestID()
		}
		w.Header().Set(requestIDHeader, requestID)
		writer := &errorEnvelopeWriter{ResponseWriter: w}
		if invalidRequestID {
			http.Error(writer, "invalid request ID", http.StatusBadRequest)
		} else {
			next.ServeHTTP(writer, r)
		}
		writer.finish(requestID)
	})
}

func newRequestID() string {
	var raw [16]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return fmt.Sprintf("fallback-%d", requestIDFallbackCounter.Add(1))
	}
	raw[6] = (raw[6] & 0x0f) | 0x40
	raw[8] = (raw[8] & 0x3f) | 0x80
	return fmt.Sprintf("%08x-%04x-%04x-%04x-%012x",
		raw[0:4], raw[4:6], raw[6:8], raw[8:10], raw[10:16])
}

func WriteAPIErrorEnvelope(w http.ResponseWriter, status int, code, message string) {
	if status < 400 || status > 599 {
		status = http.StatusInternalServerError
	}
	if code == "" {
		code = apiErrorCode(status)
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(apiError{Error: apiErrorDetail{
		Code:      code,
		Message:   message,
		RequestID: w.Header().Get(requestIDHeader),
	}})
}

const maxErrorEnvelopeBytes = 64 * 1024

type errorEnvelopeWriter struct {
	http.ResponseWriter
	status int
	body   bytes.Buffer
	failed bool
}

func (w *errorEnvelopeWriter) Unwrap() http.ResponseWriter {
	return w.ResponseWriter
}

func (w *errorEnvelopeWriter) Flush() {
	if flusher, ok := w.ResponseWriter.(http.Flusher); ok {
		flusher.Flush()
	}
}

func (w *errorEnvelopeWriter) WriteHeader(status int) {
	if w.status != 0 {
		return
	}
	w.status = status
	w.failed = status >= 400
	if !w.failed {
		w.ResponseWriter.WriteHeader(status)
	}
}

func (w *errorEnvelopeWriter) Write(data []byte) (int, error) {
	if w.status == 0 {
		w.WriteHeader(http.StatusOK)
	}
	if w.failed {
		remaining := maxErrorEnvelopeBytes - w.body.Len()
		if remaining <= 0 {
			return len(data), nil
		}
		if len(data) > remaining {
			_, _ = w.body.Write(data[:remaining])
			return len(data), nil
		}
		return w.body.Write(data)
	}
	return w.ResponseWriter.Write(data)
}

func (w *errorEnvelopeWriter) finish(requestID string) {
	if w.status == 0 || !w.failed {
		return
	}
	contentType := w.Header().Get("Content-Type")
	if !strings.HasPrefix(contentType, "text/plain") {
		w.ResponseWriter.WriteHeader(w.status)
		_, _ = io.Copy(w.ResponseWriter, &w.body)
		return
	}
	message := strings.TrimSpace(w.body.String())
	message = strings.TrimSuffix(message, "\n")
	w.Header().Set("Content-Type", "application/json")
	w.Header().Del("X-Content-Type-Options")
	w.ResponseWriter.WriteHeader(w.status)
	_ = json.NewEncoder(w.ResponseWriter).Encode(apiError{Error: apiErrorDetail{
		Code:      apiErrorCode(w.status),
		Message:   message,
		RequestID: requestID,
	}})
}

func apiErrorCode(status int) string {
	switch status {
	case http.StatusBadRequest:
		return "invalid_request"
	case http.StatusUnauthorized:
		return "authentication_required"
	case http.StatusForbidden:
		return "forbidden"
	case http.StatusNotFound:
		return "not_found"
	case http.StatusConflict:
		return "conflict"
	case http.StatusGone:
		return "gone"
	case http.StatusTooManyRequests:
		return "rate_limited"
	case http.StatusNotImplemented:
		return "unsupported"
	case http.StatusBadGateway:
		return "upstream_error"
	case http.StatusServiceUnavailable:
		return "service_unavailable"
	case http.StatusGatewayTimeout:
		return "timeout"
	default:
		return "internal_error"
	}
}

// WriteSessionVerificationError keeps transient connection failures distinct
// from a rejected session without returning upstream error details.
func WriteSessionVerificationError(w http.ResponseWriter, err error, rejection string) {
	if IsTransientSessionVerificationError(err) {
		http.Error(w, "Session verification unavailable", http.StatusServiceUnavailable)
		return
	}
	http.Error(w, rejection, http.StatusUnauthorized)
}

// IsTransientSessionVerificationError reports whether a session verification
// error looks like a transient local/network/cancellation failure rather than
// a rejected credential.
func IsTransientSessionVerificationError(err error) bool {
	var networkError net.Error
	return errors.Is(err, context.DeadlineExceeded) ||
		errors.Is(err, context.Canceled) ||
		errors.Is(err, io.EOF) ||
		errors.Is(err, io.ErrUnexpectedEOF) ||
		errors.As(err, &networkError)
}

// LogSessionVerificationFailure records safe diagnostic metadata without
// logging upstream error text, URLs, or credential values.
func LogSessionVerificationFailure(requestID, category string, err error, cookieNames []string) {
	log.Printf("session verification failed request_id=%s category=%s error_type=%T cookie_names=%v", requestID, category, err, cookieNames)
}
