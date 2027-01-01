package zalo

import (
	"encoding/json"
	"errors"
	"net/http"
	"strings"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

// These commands correspond to the zcall-v2 sendSignal protocol. Only the
// listed fields are forwarded. The service host comes from the signed-in session.
type callSignalSpec struct {
	path   string
	fields map[string]string
}

var callSignalSpecs = map[int]callSignalSpec{
	407:   {"/ringring", map[string]string{"callerId": "\"\"", "callId": "0", "status": "0"}},
	408:   {"/answerack", map[string]string{"calleeId": "\"\"", "callId": "0", "status": "0"}},
	405:   {"/cancel", map[string]string{"callerId": "\"\"", "callId": "0", "callType": "1", "status": "0"}},
	409:   {"/endcall", map[string]string{"uidTo": "\"\"", "callId": "0", "status": "3"}},
	411:   {"/holdreq", map[string]string{"toId": "\"\""}},
	412:   {"/holdresp", map[string]string{"toId": "\"\""}},
	413:   {"/unholdreq", map[string]string{"toId": "\"\""}},
	414:   {"/unholdresp", map[string]string{"toId": "\"\""}},
	406:   {"/logendcall", map[string]string{"call_id": "0", "partner_id": "\"\"", "status": "0", "logdata": "\"\"", "duration": "0", "role": "0"}},
	12006: {"/conf", map[string]string{"calleeId": "\"\"", "callId": "0", "isOnCam": "0", "isOnMic": "1", "data": "\"\""}},
	12064: {"/requestsharescreen", map[string]string{"uidTo": "\"\"", "callId": "0", "status": "0"}},
	12433: {"/group/requestcall", map[string]string{"groupId": "\"\"", "callId": "0", "typeRequest": "5", "data": "\"\"", "partners": "[]"}},
	12434: {"/group/request", map[string]string{"calleeId": "\"\"", "callId": "0", "callType": "5", "data": "\"\"", "session": "\"\"", "partners": "[]", "groupId": "\"\""}},
	12435: {"/group/adduser", groupCallFields()},
	12436: {"/group/answer", groupCallFields()},
	12437: {"/group/cancel", groupCallFields()},
	12438: {"/group/endcall", groupCallFields()},
	12439: {"/group/ringring", map[string]string{"calleeId": "\"\"", "callId": "0", "callType": "5", "hostCall": "\"\"", "data": "\"\"", "partners": "[]"}},
	12445: {"/group/state", map[string]string{"callId": "0", "hostCall": "\"\"", "callType": "5"}},
	12446: {"/group/finish", map[string]string{"callId": "0", "callType": "5", "data": "\"\"", "duration": "0", "hostCall": "\"\"", "partners": "[]", "status": "0", "joinTime": "0"}},
	12447: {"/group/notify", map[string]string{"callId": "0", "hostCall": "\"\"", "callType": "5", "status": "0", "data": "\"\""}},
	12097: {"/group/ping", groupStateFields()},
	12098: {"/group/broadcast", groupStateFields()},
	12043: {"/group/join", map[string]string{"userId": "\"\"", "callId": "0", "hostCall": "\"\"", "status": "0", "srcJoinCall": "0", "audiostate": "0", "videostate": "0", "data": "\"\""}},
	12044: {"/group/sharescreen", map[string]string{"userId": "\"\"", "callId": "0", "hostCall": "\"\"", "status": "0", "audiostate": "0", "videostate": "0", "data": "\"\""}},
}

func groupCallFields() map[string]string {
	return map[string]string{"calleeId": "\"\"", "callId": "0", "callType": "5", "hostCall": "\"\"", "data": "\"\"", "partners": "[]", "groupId": "\"\""}
}
func groupStateFields() map[string]string {
	return map[string]string{"callId": "0", "hostCall": "\"\"", "userId": "\"\"", "callstate": "0", "audiostate": "0", "videostate": "0", "params": "\"\""}
}

func buildCallSignal(command int, input map[string]json.RawMessage, imei string) (string, map[string]json.RawMessage, error) {
	if input == nil {
		return "", nil, errors.New("missing signal")
	}
	set := func(out map[string]json.RawMessage, key, source, fallback string) {
		if v, ok := input[source]; ok && string(v) != "null" {
			out[key] = v
		} else {
			out[key] = json.RawMessage(fallback)
		}
	}
	imeiJSON, _ := json.Marshal(imei)
	out := map[string]json.RawMessage{}
	switch command {
	case 401, 416:
		var callee string
		_ = json.Unmarshal(input["calleeId"], &callee)
		if strings.TrimSpace(callee) == "" {
			return "", nil, errors.New("missing callee")
		}
		if command == 401 {
			for k, v := range map[string]string{"calleeId": "\"\"", "callId": "0", "codec": "\"\""} {
				set(out, k, k, v)
			}
			if ext := input["extendData"]; len(ext) > 0 && string(ext) != "null" && string(ext) != `""` {
				out["extendData"] = ext
				for k := range map[string]bool{"rtcpAddress": true, "rtpAddress": true, "session": true} {
					set(out, k, k, `""`)
				}
			} else {
				set(out, "typeRequest", "type", "1")
				out["imei"] = imeiJSON
			}
			return "/requestcall", out, nil
		}
		for k, v := range map[string]string{"calleeId": `""`, "rtcpAddress": `""`, "rtpAddress": `""`, "codec": `"[]"`, "session": `""`, "callId": "0"} {
			set(out, k, k, v)
		}
		out["imei"] = imeiJSON
		if ext, ok := input["extendData"]; ok && string(ext) != "null" {
			out["extendData"] = ext
			out["subCommand"] = json.RawMessage("3")
		}
		return "/request", out, nil
	case 402:
		for _, k := range []string{"callerId", "callId", "status", "codec", "rtcpAddress", "rtpAddress"} {
			if v, ok := input[k]; ok && string(v) != "null" {
				out[k] = v
			}
		}
		out["imei"] = imeiJSON
		if v, ok := input["session_id"]; ok && string(v) != "null" && string(v) != `""` {
			out["session_id"] = v
		} else if v := input["session"]; len(v) > 0 && string(v) != "null" && string(v) != `""` {
			out["session_id"] = v
		}
		if v, ok := input["extendData"]; ok && string(v) != "null" {
			out["extendData"] = v
			out["subCommand"] = json.RawMessage("3")
		}
		return "/answer", out, nil
	}
	spec, ok := callSignalSpecs[command]
	if !ok {
		return "", nil, errors.New("unsupported signal")
	}
	for key, fallback := range spec.fields {
		source := key
		switch {
		case command == 405 && key == "callerId":
			if _, ok := input["toId"]; ok {
				source = "toId"
			}
		case command == 409 && key == "uidTo":
			if _, ok := input["toId"]; ok {
				source = "toId"
			}
		case command == 406:
			switch key {
			case "call_id":
				source = "callId"
			case "partner_id":
				source = "partnerId"
			case "logdata":
				source = "data"
			}
		case key == "callstate":
			source = "callState"
		case key == "audiostate":
			source = "audioState"
		case key == "videostate":
			source = "videoState"
		}
		set(out, key, source, fallback)
	}
	switch command {
	case 407, 408, 405, 409, 406:
		out["imei"] = imeiJSON
	}
	if command == 407 || command == 408 || command == 405 {
		out["status"] = json.RawMessage("0")
	}
	if command == 409 {
		out["status"] = json.RawMessage("3")
	}
	return spec.path, out, nil
}

// Internal bridge for a call engine. No call is initiated by opening the UI.
func (s *state) callSignal(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	client := s.client
	s.mu.RUnlock()
	if client == nil || client.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	var in struct {
		Command int                        `json:"command"`
		Payload map[string]json.RawMessage `json:"payload"`
	}
	if !decode(w, r, &in) {
		return
	}
	sc, err := client.GetContext()
	if err != nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	path, body, err := buildCallSignal(in.Command, in.Payload, sc.IMEI())
	if err != nil {
		http.Error(w, "Invalid call signal", 400)
		return
	}
	raw, err := serviceRequest(r.Context(), sc, "voice_call", "/api/voicecall"+path, body)
	if err != nil {
		http.Error(w, "Call signaling failed", 502)
		return
	}
	object, err := decodeCallSignalResponse(raw)
	if err != nil {
		http.Error(w, "Invalid call signaling response", http.StatusBadGateway)
		return
	}
	httpapi.WriteJSON(w, object)
}

// Zalo may wrap the signaling object in a JSON string.
func decodeCallSignalResponse(raw json.RawMessage) (map[string]json.RawMessage, error) {
	var wrapped string
	if json.Unmarshal(raw, &wrapped) == nil {
		raw = json.RawMessage(wrapped)
	}
	var object map[string]json.RawMessage
	if json.Unmarshal(raw, &object) != nil || len(object) == 0 {
		return nil, errors.New("invalid call signaling response")
	}
	return object, nil
}
