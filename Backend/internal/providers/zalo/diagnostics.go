package zalo

import (
	"encoding/json"
	"errors"
	"log"
	"strings"
	"time"

	"github.com/amrakk/zcago/errs"
	"github.com/amrakk/zcago/model"
)

// Diagnostics contain only counts and fixed category names. Never log SDK error
// strings directly: they can contain signed URLs, credentials or message data.
type messageCounts struct {
	Received   int64 `json:"received"`
	Decoded    int64 `json:"decoded"`
	Inserted   int64 `json:"inserted"`
	Duplicates int64 `json:"duplicates"`
	Rejected   int64 `json:"rejected"`
	SaveErrors int64 `json:"saveErrors"`
}
type syncDiagnostics struct {
	Sources       map[string]messageCounts `json:"sources"`
	ListenerError string                   `json:"listenerError,omitempty"`
	ListenerStage string                   `json:"listenerStage,omitempty"`
	ListenerField string                   `json:"listenerField,omitempty"`
	LastCloseCode int                      `json:"lastCloseCode,omitempty"`
	PreloadError  string                   `json:"preloadError,omitempty"`
	CloudError    string                   `json:"cloudError,omitempty"`
	HistoryError  string                   `json:"historyError,omitempty"`
	lastLog       time.Time
	lastSaveLog   time.Time
}

func errorCategory(err error) string {
	if err == nil {
		return "unknown"
	}
	s := strings.ToLower(err.Error())
	switch {
	case strings.Contains(s, "decrypt"), strings.Contains(s, "cipher"), strings.Contains(s, "padding"):
		return "decrypt"
	case strings.Contains(s, "json"), strings.Contains(s, "unmarshal"), strings.Contains(s, "decode"):
		return "decode"
	case strings.Contains(s, "timeout"), strings.Contains(s, "deadline"):
		return "timeout"
	case strings.Contains(s, "websocket"), strings.Contains(s, "connection"), strings.Contains(s, "closed"):
		return "connection"
	case strings.Contains(s, "context canceled"):
		return "canceled"
	default:
		return "other"
	}
}

// Only known SDK operation and schema names may enter diagnostics.
func listenerDetails(err error) (string, string) {
	stage, field := "unknown", ""
	var zca errs.ZCAError
	if errors.As(err, &zca) {
		switch zca.Op {
		case "listener.handleMessages", "listener.handleGroupMessages", "listener.handleOldMessages",
			"listener.handleWebSocketMessage", "listener.parseWebSocketMessage", "listener.decodeEventData",
			"listener.createWebSocketConnection", "listener.Start", "listener.extractEncryptionType":
			stage = zca.Op
		}
	}
	var typeErr *json.UnmarshalTypeError
	if errors.As(err, &typeErr) {
		parts := strings.Split(typeErr.Field, ".")
		switch last := parts[len(parts)-1]; last {
		case "msgId", "cliMsgId", "uidFrom", "idTo", "ts", "content", "status", "quote", "userId":
			field = last
		}
	}
	return stage, field
}

func (s *state) recordListenerError(err error) {
	s.listenerErrors.Add(1)
	category := errorCategory(err)
	stage, field := listenerDetails(err)
	s.mu.Lock()
	shouldLog := s.diagnostics.ListenerError != category || s.diagnostics.ListenerStage != stage || s.diagnostics.ListenerField != field || time.Since(s.diagnostics.lastLog) > 30*time.Second
	s.diagnostics.ListenerError, s.diagnostics.ListenerStage, s.diagnostics.ListenerField = category, stage, field
	if shouldLog {
		s.diagnostics.lastLog = time.Now()
	}
	s.mu.Unlock()
	if shouldLog {
		log.Printf("Zalo listener error category=%s stage=%s field=%s", category, stage, field)
	}
}

func (s *state) updateCounts(source string, update func(*messageCounts)) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.diagnostics.Sources == nil {
		s.diagnostics.Sources = make(map[string]messageCounts)
	}
	c := s.diagnostics.Sources[source]
	update(&c)
	s.diagnostics.Sources[source] = c
}

func (s *state) recordMessage(account string, m model.Message, group, historical bool, source string) error {
	s.updateCounts(source, func(c *messageCounts) { c.Received++; c.Decoded++ })
	inserted, err := s.saveMessage(account, m, group, historical)
	if err == nil && inserted && !historical && source == "realtime" {
		s.maybeKeywordReply(account, m, group)
	}
	s.updateCounts(source, func(c *messageCounts) {
		if err != nil {
			c.SaveErrors++
		} else if inserted {
			c.Inserted++
		} else {
			c.Duplicates++
		}
	})
	if err != nil {
		s.mu.Lock()
		shouldLog := time.Since(s.diagnostics.lastSaveLog) > 30*time.Second
		if shouldLog {
			s.diagnostics.lastSaveLog = time.Now()
		}
		s.mu.Unlock()
		if shouldLog {
			log.Printf("Zalo message save failed source=%s", source)
		}
	}
	return err
}

func (s *state) recordClose(code int) {
	s.mu.Lock()
	s.diagnostics.LastCloseCode = code
	s.mu.Unlock()
}

func (s *state) wakePreload() {
	s.mu.RLock()
	wake := s.preloadWake
	s.mu.RUnlock()
	if wake != nil {
		select {
		case wake <- struct{}{}:
		default:
		}
	}
}

func (s *state) wakeCloud() {
	s.mu.RLock()
	wake := s.cloudWake
	s.mu.RUnlock()
	if wake != nil {
		select {
		case wake <- struct{}{}:
		default:
		}
	}
}

func (s *state) recordCloudError(err error) {
	s.mu.Lock()
	if err == nil {
		s.diagnostics.CloudError = ""
	} else {
		s.diagnostics.CloudError = errorCategory(err)
	}
	s.mu.Unlock()
}

func (s *state) recordHistoryError(err error) {
	s.mu.Lock()
	if err == nil {
		s.diagnostics.HistoryError = ""
	} else {
		s.diagnostics.HistoryError = errorCategory(err)
	}
	s.mu.Unlock()
}
