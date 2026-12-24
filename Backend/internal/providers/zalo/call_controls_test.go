package zalo

import (
	"encoding/json"
	"testing"
)

func TestCallControlsFilterAndDecode(t *testing.T) {
	var data map[string]json.RawMessage
	if err := json.Unmarshal([]byte(`{"controls":[{"content":{"act_type":"voip","act":"request","data":"{\"callId\":123456789012345678}"}},{"content":{"act_type":"message","data":"private"}},{"content":null}]}`), &data); err != nil {
		t.Fatal(err)
	}
	events := callControls(data)
	if len(events) != 1 {
		t.Fatalf("unexpected events: %s", events)
	}
	var event struct {
		Data struct {
			CallID json.Number `json:"callId"`
		} `json:"data"`
	}
	if err := json.Unmarshal(events[0], &event); err != nil || event.Data.CallID.String() != "123456789012345678" {
		t.Fatalf("invalid event %s %v", events[0], err)
	}
}

func TestCallCursorAdvancesAndBoundsAcknowledgments(t *testing.T) {
	cursor := initialCallCursor()
	var data map[string]json.RawMessage
	if err := json.Unmarshal([]byte(`{"lastActionId":"100","queueStatus":{"4":{"lastId":"15","ids":["1","2","3","4","5","6","7","8","9","10","11","12","13","14","15","99","15"]},"unknown":{"lastId":"20"}}}`), &data); err != nil {
		t.Fatal(err)
	}
	cursor = updateCallCursor(cursor, data)
	if cursor.LastAction != "100" || cursor.Queues["4"].LastID != "15" || len(cursor.Queues["4"].IDs) != 10 || cursor.Queues["4"].IDs[9] != "15" {
		t.Fatalf("unexpected cursor %+v", cursor)
	}
	if _, ok := cursor.Queues["unknown"]; ok {
		t.Fatal("accepted unknown queue")
	}
	cursor = updateCallCursor(cursor, map[string]json.RawMessage{"resetLastActionId": json.RawMessage(`"7"`)})
	if cursor.LastAction != "7" || cursor.Queues["4"].LastID != "7" || len(cursor.Queues["4"].IDs) != 0 {
		t.Fatalf("reset failed %+v", cursor)
	}
}
