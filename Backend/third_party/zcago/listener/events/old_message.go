package events

import (
	"encoding/json"
)

type OldMessagesEventData struct {
	Msgs         []json.RawMessage `json:"msgs"`
	GroupMsgs    []json.RawMessage `json:"groupMsgs"`
	PageMsgs     []json.RawMessage `json:"pageMsgs"`
	HasMore      json.RawMessage   `json:"hasMore"`
	More         json.RawMessage   `json:"more"`
	LastActionID json.RawMessage   `json:"lastActionId"`
}
