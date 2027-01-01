package zalo

import (
	"encoding/json"
	"testing"

	"github.com/amrakk/zcago/listener"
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

func TestEnqueueAndDrainVoIPControls(t *testing.T) {
	s := &state{}
	s.enqueueVoIPControl("1001", listener.VoIPEvent{
		Action: "answer",
		Data:   json.RawMessage(`{"callId":"999","status":0}`),
	})
	if other := s.drainVoIPControls("2002"); len(other) != 0 {
		t.Fatalf("expected no events for wrong account, got %d", len(other))
	}
	events := s.drainVoIPControls("1001")
	if len(events) != 1 {
		t.Fatalf("expected 1 voip event, got %d", len(events))
	}
	var parsed struct {
		ActType string `json:"act_type"`
		Act     string `json:"act"`
		Data    struct {
			CallID string `json:"callId"`
		} `json:"data"`
	}
	if err := json.Unmarshal(events[0], &parsed); err != nil {
		t.Fatal(err)
	}
	if parsed.ActType != "voip" || parsed.Act != "answer" || parsed.Data.CallID != "999" {
		t.Fatalf("unexpected voip payload %+v", parsed)
	}
	if second := s.drainVoIPControls("1001"); len(second) != 0 {
		t.Fatalf("expected queue to be drained, got %d", len(second))
	}
}

func TestVoIPControlsIsolateAccountsAndDefaultInvalidData(t *testing.T) {
	s := &state{}
	s.enqueueVoIPControl("1001", listener.VoIPEvent{Action: "ring", Data: json.RawMessage(`{"callId":"1"}`)})
	s.enqueueVoIPControl("2002", listener.VoIPEvent{Action: "end", Data: json.RawMessage(`{not-json`)})

	ev1 := s.drainVoIPControls("1001")
	ev2 := s.drainVoIPControls("2002")
	if len(ev1) != 1 || len(ev2) != 1 {
		t.Fatalf("expected 1 event per account, got %d and %d", len(ev1), len(ev2))
	}
	var parsed2 struct {
		Act  string          `json:"act"`
		Data json.RawMessage `json:"data"`
	}
	if err := json.Unmarshal(ev2[0], &parsed2); err != nil {
		t.Fatal(err)
	}
	if parsed2.Act != "end" || string(parsed2.Data) != "{}" {
		t.Fatalf("expected invalid data to default to {}, got %+v (%s)", parsed2, string(parsed2.Data))
	}
	if s.voipWakeChan("1001") == s.voipWakeChan("2002") {
		t.Fatal("expected per-account wake channels")
	}
}
