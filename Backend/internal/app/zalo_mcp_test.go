package app

import (
	"bytes"
	"encoding/json"
	"net"
	"net/http"
	"path/filepath"
	"strings"
	"testing"
)

func TestZaloMCPReadOnlyProtocol(t *testing.T) {
	socket := filepath.Join(t.TempDir(), "s.sock")
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	server := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "GET" || r.URL.Path != "/v1/zalo/assistant/read" || r.Header.Get("X-Account-ID") != "42" {
			t.Error("unexpected request")
			w.WriteHeader(400)
			return
		}
		if r.URL.Query().Get("thread") != "u-1" {
			t.Error("missing thread")
		}
		_, _ = w.Write([]byte(`{"messages":[{"body":"hello"}]}`))
	})}
	go server.Serve(listener)
	defer server.Close()
	input := strings.NewReader(`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/list"}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"read_messages","arguments":{"thread":"u-1"}}}
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"send_message","arguments":{}}}
`)
	var output bytes.Buffer
	if err := zaloMCP(socket, "42", input, &output); err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(strings.TrimSpace(output.String()), "\n")
	if len(lines) != 4 {
		t.Fatal(output.String())
	}
	for _, line := range lines {
		if !json.Valid([]byte(line)) {
			t.Fatal(line)
		}
	}
	if !strings.Contains(lines[1], "readOnlyHint") || !strings.Contains(lines[2], "hello") || !strings.Contains(lines[3], "-32602") {
		t.Fatal(output.String())
	}
}
