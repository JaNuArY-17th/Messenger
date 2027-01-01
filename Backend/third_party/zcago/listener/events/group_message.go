package events

import (
	"encoding/json"

	"github.com/amrakk/zcago/model"
)

type GroupMessageEventData struct {
	GroupMsgs []groupMessageOrUndo `json:"groupMsgs"`
}

type groupMessageOrUndo struct {
	Message *model.TGroupMessage
	Undo    *model.TUndo
}

func (m *groupMessageOrUndo) UnmarshalJSON(data []byte) error {
	var tu model.TUndo
	if err := json.Unmarshal(data, &tu); err == nil && tu.MsgID != "" && tu.MsgType == "chat.undo" {
		m.Undo = &tu
		return nil
	}
	var tm model.TGroupMessage
	if err := json.Unmarshal(data, &tm); err == nil && tm.MsgID != "" {
		m.Message = &tm
		return nil
	}
	// Fallback: strip optional auxiliary metadata if a schema change caused decode failure.
	var fields map[string]json.RawMessage
	if json.Unmarshal(data, &fields) == nil && fields != nil {
		delete(fields, "propertyExt")
		delete(fields, "paramsExt")
		if stripped, err := json.Marshal(fields); err == nil {
			var fallback model.TGroupMessage
			if json.Unmarshal(stripped, &fallback) == nil && fallback.MsgID != "" {
				m.Message = &fallback
				return nil
			}
		}
	}

	return nil
}
