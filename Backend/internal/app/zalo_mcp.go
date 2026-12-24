package app

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"time"
)

type mcpRequest struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id"`
	Method  string          `json:"method"`
	Params  json.RawMessage `json:"params"`
}

func zaloMCP(socket, account string, input io.Reader, output io.Writer) error {
	if socket == "" || account == "" {
		return fmt.Errorf("socket and account are required")
	}
	client := &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", socket)
		},
	}}
	defer client.CloseIdleConnections()
	scanner := bufio.NewScanner(input)
	scanner.Buffer(make([]byte, 4096), 1<<20)
	encoder := json.NewEncoder(output)
	for scanner.Scan() {
		var req mcpRequest
		if json.Unmarshal(scanner.Bytes(), &req) != nil || req.JSONRPC != "2.0" {
			continue
		}
		if len(req.ID) == 0 || bytes.Equal(req.ID, []byte("null")) {
			continue
		}
		var result any
		var rpcErr any
		switch req.Method {
		case "initialize":
			version := "2024-11-05"
			var p struct {
				ProtocolVersion string `json:"protocolVersion"`
			}
			_ = json.Unmarshal(req.Params, &p)
			if p.ProtocolVersion == "2025-03-26" || p.ProtocolVersion == "2025-06-18" || p.ProtocolVersion == version {
				version = p.ProtocolVersion
			}
			result = map[string]any{"protocolVersion": version, "capabilities": map[string]any{"tools": map[string]any{}}, "serverInfo": map[string]string{"name": "messenger-zalo", "version": "1.0"}}
		case "ping":
			result = map[string]any{}
		case "tools/list":
			tools := []map[string]any{}
			for _, spec := range []struct {
				name, desc string
				props      map[string]any
				required   []string
			}{
				{"list_shared_threads", "List explicitly shared Zalo conversations", map[string]any{}, nil},
				{"read_messages", "Read locally stored text from a shared conversation", map[string]any{"thread": map[string]string{"type": "string"}, "start": map[string]string{"type": "integer"}, "end": map[string]string{"type": "integer"}}, []string{"thread"}},
				{"search_messages", "Search locally stored text in a shared conversation", map[string]any{"thread": map[string]string{"type": "string"}, "query": map[string]string{"type": "string"}, "start": map[string]string{"type": "integer"}, "end": map[string]string{"type": "integer"}}, []string{"thread", "query"}},
			} {
				schema := map[string]any{"type": "object", "properties": spec.props, "additionalProperties": false}
				if len(spec.required) > 0 {
					schema["required"] = spec.required
				}
				tools = append(tools, map[string]any{"name": spec.name, "description": spec.desc, "inputSchema": schema, "annotations": map[string]bool{"readOnlyHint": true}})
			}
			result = map[string]any{"tools": tools}
		case "tools/call":
			var p struct {
				Name      string `json:"name"`
				Arguments struct {
					Thread string `json:"thread"`
					Query  string `json:"query"`
					Start  int64  `json:"start"`
					End    int64  `json:"end"`
				} `json:"arguments"`
			}
			if json.Unmarshal(req.Params, &p) != nil {
				rpcErr = map[string]any{"code": -32602, "message": "Invalid arguments"}
				break
			}
			q := url.Values{}
			switch p.Name {
			case "list_shared_threads":
			case "read_messages", "search_messages":
				if p.Arguments.Thread == "" || (p.Name == "search_messages" && p.Arguments.Query == "") {
					rpcErr = map[string]any{"code": -32602, "message": "Missing required argument"}
					break
				}
				q.Set("thread", p.Arguments.Thread)
				if p.Name == "search_messages" {
					q.Set("query", p.Arguments.Query)
				}
				if p.Arguments.Start > 0 {
					q.Set("start", strconv.FormatInt(p.Arguments.Start, 10))
				}
				if p.Arguments.End > 0 {
					q.Set("end", strconv.FormatInt(p.Arguments.End, 10))
				}
			default:
				rpcErr = map[string]any{"code": -32602, "message": "Unknown tool"}
			}
			if rpcErr != nil {
				break
			}
			httpReq, _ := http.NewRequest("GET", "http://localhost/v1/zalo/assistant/read?"+q.Encode(), nil)
			httpReq.Header.Set("X-Account-ID", account)
			resp, err := client.Do(httpReq)
			content := "Zalo app is unavailable or sharing is disabled."
			failed := true
			if err == nil {
				body, readErr := io.ReadAll(io.LimitReader(resp.Body, (2<<20)+1))
				resp.Body.Close()
				if resp.StatusCode == 200 && readErr == nil && len(body) <= 2<<20 && json.Valid(body) {
					content = string(body)
					failed = false
				}
			}
			result = map[string]any{"content": []any{map[string]string{"type": "text", "text": content}}, "isError": failed}
		default:
			rpcErr = map[string]any{"code": -32601, "message": "Method not found"}
		}
		response := map[string]any{"jsonrpc": "2.0", "id": req.ID}
		if rpcErr != nil {
			response["error"] = rpcErr
		} else {
			response["result"] = result
		}
		if err := encoder.Encode(response); err != nil {
			return err
		}
	}
	return scanner.Err()
}
