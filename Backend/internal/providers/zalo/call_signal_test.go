package zalo

import (
	"encoding/json"
	"testing"
)

func TestCallSignalContracts(t *testing.T) {
	cases := []struct {
		command               int
		input, path, expected string
	}{
		{401, `{"calleeId":"123","callId":123456789012345678,"extendData":"media","session":"s","untrusted":"omit"}`, "/requestcall", `{"calleeId":"123","callId":123456789012345678,"codec":"","extendData":"media","rtcpAddress":"","rtpAddress":"","session":"s"}`},
		{401, `{"calleeId":"123","type":3}`, "/requestcall", `{"calleeId":"123","callId":0,"codec":"","typeRequest":3,"imei":"device"}`},
		{416, `{"calleeId":"123","extendData":"media"}`, "/request", `{"calleeId":"123","rtcpAddress":"","rtpAddress":"","codec":"[]","session":"","callId":0,"imei":"device","extendData":"media","subCommand":3}`},
		{402, `{"callerId":"1","session":"s","extendData":"x","imei":"spoofed"}`, "/answer", `{"callerId":"1","session_id":"s","extendData":"x","subCommand":3,"imei":"device"}`},
		{409, `{"toId":"2","callId":42}`, "/endcall", `{"uidTo":"2","callId":42,"status":3,"imei":"device"}`},
		{12436, `{"groupId":"7","partners":["1"]}`, "/group/answer", `{"calleeId":"","callId":0,"callType":5,"hostCall":"","data":"","partners":["1"],"groupId":"7"}`},
		{12097, `{"callState":2,"audioState":1,"videoState":0}`, "/group/ping", `{"callId":0,"hostCall":"","userId":"","callstate":2,"audiostate":1,"videostate":0,"params":""}`},
	}
	for _, tc := range cases {
		var input map[string]json.RawMessage
		if err := json.Unmarshal([]byte(tc.input), &input); err != nil {
			t.Fatal(err)
		}
		path, body, err := buildCallSignal(tc.command, input, "device")
		if err != nil || path != tc.path {
			t.Fatalf("%d: %s %v", tc.command, path, err)
		}
		var expected map[string]json.RawMessage
		if err := json.Unmarshal([]byte(tc.expected), &expected); err != nil {
			t.Fatal(err)
		}
		got, _ := json.Marshal(body)
		want, _ := json.Marshal(expected)
		if string(got) != string(want) {
			t.Fatalf("%d: got %s want %s", tc.command, got, want)
		}
	}
}

func TestCallSignalRejectsUnknownOrMissingTarget(t *testing.T) {
	for _, tc := range []struct {
		cmd   int
		input map[string]json.RawMessage
	}{
		{99999, map[string]json.RawMessage{}},
		{401, map[string]json.RawMessage{}},
		{416, nil},
	} {
		if _, _, err := buildCallSignal(tc.cmd, tc.input, "device"); err == nil {
			t.Fatalf("accepted command %d", tc.cmd)
		}
	}
}

func TestDecodeCallSignalResponse(t *testing.T) {
	for _, input := range []string{`{"id":123,"ratio":1.25}`, `"{\"id\":123,\"ratio\":1.25}"`} {
		result, err := decodeCallSignalResponse(json.RawMessage(input))
		if err != nil || string(result["ratio"]) != "1.25" {
			t.Fatalf("valid response %s: %v", input, err)
		}
	}
	for _, input := range []string{"", "null", "{}", "[]", `"invalid"`} {
		if _, err := decodeCallSignalResponse(json.RawMessage(input)); err == nil {
			t.Fatalf("accepted invalid response %s", input)
		}
	}
}
