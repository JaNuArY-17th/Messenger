package telegram

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"

	"messenger-native/backend/internal/infrastructure/httpapi"
	"messenger-native/backend/internal/provider"

	"go.mau.fi/mautrix-telegram/pkg/gotd/tg"
	"go.mau.fi/mautrix-telegram/pkg/gotd/tgerr"
	_ "modernc.org/sqlite"
)

type fakeClient struct {
	configured     bool
	apiID          int
	apiHash        string
	needPassword   bool
	qrStatus       string
	qrUser         *AuthUser
	self           AuthUser
	lastSendReq    SendMessageRequest
	lastEditReq    EditMessageRequest
	lastForwardReq ForwardRequest
	lastTTL        int
	lastMuted      bool
	lastPinned     bool
	lastArchived   bool
	lastTopicClose bool
	lastPollReq    CreatePollRequest
	lastVote       []int
	lastCallback   string
	deletedMsgID   int64
	deletedSchedID int64
	avatarCalls    int
	avatarMissing  bool
}

func (f *fakeClient) Close() error { return nil }
func (f *fakeClient) Configure(apiID int, apiHash string) error {
	f.apiID, f.apiHash, f.configured = apiID, apiHash, true
	return nil
}
func (f *fakeClient) HasCredentials() bool { return f.configured }
func (f *fakeClient) SendCode(_ context.Context, _ string) (string, error) {
	return "hash-123", nil
}
func (f *fakeClient) SignIn(_ context.Context, phone, code, _ string) (AuthUser, error) {
	if f.needPassword {
		return AuthUser{}, ErrPasswordRequired
	}
	if code != "12345" {
		return AuthUser{}, ErrNotAuthenticated
	}
	f.self = AuthUser{AccountID: "42", Username: "alice", DisplayName: "Alice", Phone: phone, IsPremium: true}
	return f.self, nil
}
func (f *fakeClient) CheckPassword(_ context.Context, password string) (AuthUser, error) {
	if password != "secret" {
		return AuthUser{}, ErrNotAuthenticated
	}
	f.self = AuthUser{AccountID: "42", Username: "alice", DisplayName: "Alice", Phone: "+15551234", IsPremium: true}
	return f.self, nil
}
func (f *fakeClient) StartQRLogin(_ context.Context) (string, int64, error) {
	return "tg://login?token=abc", 1800000000, nil
}
func (f *fakeClient) PollQRLogin(_ context.Context) (string, *AuthUser, string, int64, error) {
	if f.qrStatus == "connected" && f.qrUser != nil {
		return "connected", f.qrUser, "", 0, nil
	}
	return "awaiting_qr", nil, "tg://login?token=abc", 1800000000, nil
}
func (f *fakeClient) CancelAuth()                   {}
func (f *fakeClient) LogOut(_ context.Context) error { f.self = AuthUser{}; return nil }
func (f *fakeClient) GetSelf(_ context.Context) (AuthUser, error) {
	if f.self.AccountID == "" {
		return AuthUser{}, ErrNotAuthenticated
	}
	return f.self, nil
}
func (f *fakeClient) GetInbox(_ context.Context, folderID int, _ int, _ string) (InboxResponse, error) {
	threads := []Thread{
		{ID: "-1001", Title: "Go Devs", Type: "supergroup", IsForum: true, UnreadCount: 3, FolderIDs: []int{2}},
		{ID: "99", Title: "Bob", Type: "dm", Username: "bob", UnreadCount: 1},
	}
	if folderID == 2 {
		threads = threads[:1]
	}
	return InboxResponse{
		Threads: threads,
		Folders: []Folder{{ID: 2, Title: "Work", Emoji: "💼"}},
		HasMore: false,
	}, nil
}
func (f *fakeClient) Search(_ context.Context, q string, _ int) (SearchResponse, error) {
	return SearchResponse{
		Threads:  []Thread{{ID: "99", Title: "Bob", Type: "dm"}},
		Messages: []Message{{ID: 10, ThreadID: "99", Text: "match " + q}},
	}, nil
}
func (f *fakeClient) ResolveUsername(_ context.Context, u string) (Thread, error) {
	return Thread{ID: "-100555", Title: "Channel " + u, Type: "channel", Username: u, IsBroadcast: true, IsVerified: true}, nil
}
func (f *fakeClient) GetSavedMessages(_ context.Context) (Thread, error) {
	return Thread{ID: "42", Title: "Saved Messages", Type: "saved"}, nil
}
func (f *fakeClient) GetFolders(_ context.Context) ([]Folder, error) {
	return []Folder{{ID: 2, Title: "Work", Emoji: "💼", IncludeGroups: true}}, nil
}
func (f *fakeClient) GetMessages(_ context.Context, threadID string, topicID int64, _ int, _, _ int64) (MessagesResponse, error) {
	return MessagesResponse{
		Messages: []Message{
			{
				ID:         7,
				ThreadID:   threadID,
				SenderID:   "99",
				SenderName: "Bob",
				Timestamp:  1700000000,
				Text:       "hello",
				TopicID:    topicID,
				Media:      &Media{Kind: "voice", MimeType: "audio/ogg", Duration: 5, Waveform: []byte{1, 2, 3}},
				Reactions:  []Reaction{{Emoji: "👍", Count: 2, Chosen: true}},
				Buttons:    [][]InlineButton{{{Text: "OK", Data: "ok_1"}}},
			},
		},
		HasMore:      false,
		NextBeforeID: 7,
	}, nil
}
func (f *fakeClient) SendMessage(_ context.Context, threadID string, req SendMessageRequest) (Message, error) {
	f.lastSendReq = req
	return Message{ID: 101, ThreadID: threadID, SenderID: "42", IsOutgoing: true, Text: req.Text, TopicID: req.TopicID, HasSpoiler: req.Spoiler, IsSilent: req.Silent}, nil
}
func (f *fakeClient) SendMedia(_ context.Context, threadID string, req SendMediaRequest) (Message, error) {
	return Message{ID: 102, ThreadID: threadID, SenderID: "42", IsOutgoing: true, Text: req.Caption, TopicID: req.TopicID, HasSpoiler: req.Spoiler, IsSilent: req.Silent, Media: &Media{Kind: req.Kind, MimeType: req.MimeType, FileName: req.FileName, Size: int64(len(req.Data))}}, nil
}
func (f *fakeClient) EditMessage(_ context.Context, threadID string, msgID int64, req EditMessageRequest) (Message, error) {
	f.lastEditReq = req
	return Message{ID: msgID, ThreadID: threadID, Text: req.Text, HasSpoiler: req.Spoiler, IsOutgoing: true}, nil
}
func (f *fakeClient) DeleteMessage(_ context.Context, _ string, msgID int64, _ bool) error {
	f.deletedMsgID = msgID
	return nil
}
func (f *fakeClient) ReactMessage(_ context.Context, _ string, _ int64, _ ReactRequest) error {
	return nil
}
func (f *fakeClient) PinMessage(_ context.Context, _ string, _ int64, _ PinMessageRequest) error {
	return nil
}
func (f *fakeClient) ForwardMessages(_ context.Context, threadID string, req ForwardRequest) ([]Message, error) {
	f.lastForwardReq = req
	return []Message{{ID: 201, ThreadID: threadID, ForwardFrom: req.FromThreadID}}, nil
}
func (f *fakeClient) MarkRead(_ context.Context, _ string, _ ReadRequest) error     { return nil }
func (f *fakeClient) SendTyping(_ context.Context, _ string, _ TypingRequest) error { return nil }
func (f *fakeClient) DownloadMedia(_ context.Context, _ string, _ int64) (MediaDownload, error) {
	return MediaDownload{Data: []byte("fake-bytes"), MimeType: "image/png", FileName: "test.png"}, nil
}
func (f *fakeClient) DownloadAvatar(_ context.Context, peerID string, _ int64) (MediaDownload, error) {
	f.avatarCalls++
	if f.avatarMissing || peerID == "missing" {
		return MediaDownload{}, ErrNotFound
	}
	return MediaDownload{Data: []byte{0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10}, MimeType: "image/jpeg", FileName: "avatar.jpg"}, nil
}
func (f *fakeClient) SetMuted(_ context.Context, _ string, muted bool) error       { f.lastMuted = muted; return nil }
func (f *fakeClient) SetPinned(_ context.Context, _ string, pinned bool) error     { f.lastPinned = pinned; return nil }
func (f *fakeClient) SetArchived(_ context.Context, _ string, archived bool) error { f.lastArchived = archived; return nil }
func (f *fakeClient) GetMembers(_ context.Context, _ string) ([]Member, error) {
	return []Member{{ID: "42", Name: "Alice", Role: "creator"}}, nil
}
func (f *fakeClient) GetStickerPacks(_ context.Context) ([]StickerPack, error) {
	return []StickerPack{{ID: "p1", Title: "Cats", ShortName: "cats", Count: 12, Stickers: []Sticker{{ID: "s1", Emoji: "🐱", IsAnimated: true}}}}, nil
}
func (f *fakeClient) GetTopics(_ context.Context, threadID string) ([]ForumTopic, error) {
	return []ForumTopic{{ID: 1, ThreadID: threadID, Title: "General", IconEmoji: "💬"}}, nil
}
func (f *fakeClient) CreateTopic(_ context.Context, threadID string, req CreateTopicRequest) (ForumTopic, error) {
	return ForumTopic{ID: 5, ThreadID: threadID, Title: req.Title, IconEmoji: req.IconEmoji}, nil
}
func (f *fakeClient) SetTopicClosed(_ context.Context, _ string, _ int64, closed bool) error {
	f.lastTopicClose = closed
	return nil
}
func (f *fakeClient) GetScheduledMessages(_ context.Context, threadID string) ([]ScheduledMessage, error) {
	return []ScheduledMessage{{ID: 30, ThreadID: threadID, Text: "later", ScheduleDate: 1800000000}}, nil
}
func (f *fakeClient) DeleteScheduledMessage(_ context.Context, _ string, msgID int64) error {
	f.deletedSchedID = msgID
	return nil
}
func (f *fakeClient) SendScheduledNow(_ context.Context, threadID string, msgID int64) (Message, error) {
	return Message{ID: msgID, ThreadID: threadID, Text: "later", IsOutgoing: true}, nil
}
func (f *fakeClient) SetTTL(_ context.Context, _ string, seconds int) error { f.lastTTL = seconds; return nil }
func (f *fakeClient) CreatePoll(_ context.Context, threadID string, req CreatePollRequest) (Message, error) {
	f.lastPollReq = req
	opts := make([]PollOption, len(req.Options))
	for i, o := range req.Options {
		opts[i] = PollOption{Index: i, Text: o}
	}
	return Message{ID: 50, ThreadID: threadID, Poll: &Poll{ID: "poll-1", Question: req.Question, Options: opts, IsQuiz: req.IsQuiz}}, nil
}
func (f *fakeClient) VotePoll(_ context.Context, _ string, _ int64, idx []int) (Poll, error) {
	f.lastVote = idx
	return Poll{ID: "poll-1", TotalVoters: 1}, nil
}
func (f *fakeClient) GetComments(_ context.Context, threadID string, _ int64) ([]Message, error) {
	return []Message{{ID: 88, ThreadID: threadID, Text: "nice post"}}, nil
}
func (f *fakeClient) GetBotCommands(_ context.Context, _ string) ([]BotCommand, error) {
	return []BotCommand{{Command: "start", Description: "Start bot"}}, nil
}
func (f *fakeClient) InvokeCallback(_ context.Context, _ string, _ int64, data string) (CallbackResponse, error) {
	f.lastCallback = data
	return CallbackResponse{Message: "done", Alert: false}, nil
}

func newTestServer(t *testing.T) (*runtimeState, *fakeClient, *httptest.Server) {
	t.Helper()
	dbPath := filepath.Join(t.TempDir(), "telegram.db")
	db, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if err := initTelegramSchema(db); err != nil {
		t.Fatal(err)
	}
	fake := &fakeClient{}
	state := newRuntimeState(context.Background(), db, fake)
	srv := httptest.NewServer(state.handler())
	t.Cleanup(srv.Close)
	return state, fake, srv
}

func doReq(t *testing.T, method, url string, body any, acct string) *http.Response {
	t.Helper()
	var r io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
		r = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, url, r)
	if err != nil {
		t.Fatal(err)
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if acct != "" {
		req.Header.Set(httpapi.AccountIDHeader, acct)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	return resp
}

func TestRuntimeMetadata(t *testing.T) {
	r := Runtime{}
	if r.ID() != provider.Telegram {
		t.Fatalf("expected telegram id, got %q", r.ID())
	}
	if len(r.Capabilities()) == 0 {
		t.Fatal("expected non-empty capabilities")
	}
}

func TestAuthAndAccountScope(t *testing.T) {
	_, fake, srv := newTestServer(t)

	// Health public
	resp := doReq(t, http.MethodGet, srv.URL+"/v1/health", nil, "")
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("health status %d", resp.StatusCode)
	}
	var health HealthResponse
	if err := json.NewDecoder(resp.Body).Decode(&health); err != nil {
		t.Fatal(err)
	}
	if health.Status != "ready" || health.ProtocolVersion != 1 {
		t.Fatalf("unexpected health: %+v", health)
	}

	// Protected route signed out -> 401
	resp = doReq(t, http.MethodGet, srv.URL+"/v1/telegram/inbox", nil, "")
	resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", resp.StatusCode)
	}

	// Configure credentials + phone -> code -> password -> connected
	fake.needPassword = true
	resp = doReq(t, http.MethodPost, srv.URL+"/v1/telegram/auth/config", AuthConfigRequest{APIID: 12345, APIHash: "abcdef"}, "")
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("config status %d", resp.StatusCode)
	}
	resp = doReq(t, http.MethodPost, srv.URL+"/v1/telegram/auth/phone", AuthPhoneRequest{Phone: "+15551234"}, "")
	var st StatusResponse
	_ = json.NewDecoder(resp.Body).Decode(&st)
	resp.Body.Close()
	if st.AuthStep != "awaiting_code" || !st.HasAPICredentials {
		t.Fatalf("unexpected phone status: %+v", st)
	}
	resp = doReq(t, http.MethodPost, srv.URL+"/v1/telegram/auth/code", AuthCodeRequest{Code: "12345"}, "")
	_ = json.NewDecoder(resp.Body).Decode(&st)
	resp.Body.Close()
	if st.AuthStep != "awaiting_password" {
		t.Fatalf("expected awaiting_password, got %+v", st)
	}
	resp = doReq(t, http.MethodPost, srv.URL+"/v1/telegram/auth/password", AuthPasswordRequest{Password: "secret"}, "")
	_ = json.NewDecoder(resp.Body).Decode(&st)
	resp.Body.Close()
	if !st.Authenticated || !st.Connected || st.AuthStep != "connected" || st.AccountID != "42" || !st.IsPremium {
		t.Fatalf("unexpected connected status: %+v", st)
	}

	// Missing X-Account-ID -> 400, mismatch -> 409
	resp = doReq(t, http.MethodGet, srv.URL+"/v1/telegram/revision", nil, "")
	resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("expected 400, got %d", resp.StatusCode)
	}
	resp = doReq(t, http.MethodGet, srv.URL+"/v1/telegram/revision", nil, "wrong")
	resp.Body.Close()
	if resp.StatusCode != http.StatusConflict {
		t.Fatalf("expected 409, got %d", resp.StatusCode)
	}

	// Logout clears session
	resp = doReq(t, http.MethodPost, srv.URL+"/v1/logout", nil, "42")
	_ = json.NewDecoder(resp.Body).Decode(&st)
	resp.Body.Close()
	if st.Authenticated || st.AuthStep != "idle" {
		t.Fatalf("expected logged out status, got %+v", st)
	}
}

func TestQRLoginAndCancel(t *testing.T) {
	_, fake, srv := newTestServer(t)
	_ = doReq(t, http.MethodPost, srv.URL+"/v1/telegram/auth/config", AuthConfigRequest{APIID: 1, APIHash: "h"}, "")

	resp := doReq(t, http.MethodPost, srv.URL+"/v1/telegram/auth/qr/start", nil, "")
	var qr QRLoginResponse
	_ = json.NewDecoder(resp.Body).Decode(&qr)
	resp.Body.Close()
	if qr.Status != "awaiting_qr" || qr.QRURL == "" {
		t.Fatalf("unexpected qr start: %+v", qr)
	}

	fake.qrStatus = "connected"
	fake.qrUser = &AuthUser{AccountID: "77", Username: "qruser", DisplayName: "QR User"}
	resp = doReq(t, http.MethodPost, srv.URL+"/v1/telegram/auth/qr/poll", nil, "")
	var st StatusResponse
	_ = json.NewDecoder(resp.Body).Decode(&st)
	resp.Body.Close()
	if !st.Authenticated || !st.Connected || st.AuthStep != "connected" || st.AccountID != "77" {
		t.Fatalf("expected connected status, got %+v", st)
	}

	resp = doReq(t, http.MethodPost, srv.URL+"/v1/telegram/auth/cancel", nil, "")
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("cancel status %d", resp.StatusCode)
	}
}

func TestChatAndExclusiveRoutes(t *testing.T) {
	state, fake, srv := newTestServer(t)
	state.applyAuthenticatedUser(AuthUser{AccountID: "42", Username: "alice", DisplayName: "Alice"})
	const acct = "42"

	// Inbox + folder filter
	resp := doReq(t, http.MethodGet, srv.URL+"/v1/telegram/inbox?folderId=2", nil, acct)
	var inbox InboxResponse
	_ = json.NewDecoder(resp.Body).Decode(&inbox)
	resp.Body.Close()
	if len(inbox.Threads) != 1 || inbox.Threads[0].Type != "supergroup" || !inbox.Threads[0].IsForum {
		t.Fatalf("unexpected inbox: %+v", inbox)
	}

	// Search & resolve
	resp = doReq(t, http.MethodGet, srv.URL+"/v1/telegram/search?q=hi", nil, acct)
	var sr SearchResponse
	_ = json.NewDecoder(resp.Body).Decode(&sr)
	resp.Body.Close()
	if len(sr.Messages) != 1 || sr.Messages[0].Text != "match hi" {
		t.Fatalf("unexpected search: %+v", sr)
	}
	resp = doReq(t, http.MethodGet, srv.URL+"/v1/telegram/resolve?username=@news", nil, acct)
	var resolved Thread
	_ = json.NewDecoder(resp.Body).Decode(&resolved)
	resp.Body.Close()
	if resolved.Username != "news" || resolved.Type != "channel" || !resolved.IsVerified {
		t.Fatalf("unexpected resolve: %+v", resolved)
	}

	// Messages, send, edit, delete, react, pin, forward, read, typing, media
	resp = doReq(t, http.MethodGet, srv.URL+"/v1/telegram/threads/-1001/messages?topicId=5", nil, acct)
	var mr MessagesResponse
	_ = json.NewDecoder(resp.Body).Decode(&mr)
	resp.Body.Close()
	if len(mr.Messages) != 1 || mr.Messages[0].Media == nil || mr.Messages[0].Media.Kind != "voice" || len(mr.Messages[0].Buttons) != 1 {
		t.Fatalf("unexpected messages: %+v", mr)
	}
	resp = doReq(t, http.MethodPost, srv.URL+"/v1/telegram/threads/-1001/send", SendMessageRequest{Text: "yo", TopicID: 5, Silent: true, Spoiler: true}, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || !fake.lastSendReq.Silent || !fake.lastSendReq.Spoiler || fake.lastSendReq.TopicID != 5 {
		t.Fatalf("unexpected send: status=%d req=%+v", resp.StatusCode, fake.lastSendReq)
	}
	resp = doReq(t, http.MethodPost, srv.URL+"/v1/telegram/threads/-1001/messages/101/edit", EditMessageRequest{Text: "edited", Spoiler: true}, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || fake.lastEditReq.Text != "edited" {
		t.Fatalf("unexpected edit: %d", resp.StatusCode)
	}
	resp = doReq(t, http.MethodDelete, srv.URL+"/v1/telegram/threads/-1001/messages/101?revoke=true", nil, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || fake.deletedMsgID != 101 {
		t.Fatalf("unexpected delete: %d %d", resp.StatusCode, fake.deletedMsgID)
	}
	for _, tc := range []struct {
		method string
		path   string
		body   any
	}{
		{http.MethodPost, "/v1/telegram/threads/-1001/messages/7/react", ReactRequest{Emoji: "🔥"}},
		{http.MethodPost, "/v1/telegram/threads/-1001/messages/7/pin", PinMessageRequest{Silent: true}},
		{http.MethodPost, "/v1/telegram/threads/-1001/forward", ForwardRequest{FromThreadID: "99", MessageIDs: []int64{7}, DropAuthor: true}},
		{http.MethodPost, "/v1/telegram/threads/-1001/read", ReadRequest{MaxMessageID: 7, TopicID: 5}},
		{http.MethodPost, "/v1/telegram/threads/-1001/typing", TypingRequest{Action: "typing", TopicID: 5}},
		{http.MethodPost, "/v1/telegram/threads/-1001/mute", MuteRequest{Muted: true}},
		{http.MethodPost, "/v1/telegram/threads/-1001/pin", PinThreadRequest{Pinned: true}},
		{http.MethodPost, "/v1/telegram/threads/-1001/archive", ArchiveRequest{Archived: true}},
	} {
		resp = doReq(t, tc.method, srv.URL+tc.path, tc.body, acct)
		resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("%s %s returned %d", tc.method, tc.path, resp.StatusCode)
		}
	}
	if !fake.lastMuted || !fake.lastPinned || !fake.lastArchived || !fake.lastForwardReq.DropAuthor {
		t.Fatal("expected thread actions and forward dropAuthor to propagate")
	}

	// Media download
	resp = doReq(t, http.MethodGet, srv.URL+"/v1/telegram/threads/-1001/media/7", nil, acct)
	data, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(data) != "fake-bytes" || resp.Header.Get("Content-Type") != "image/png" {
		t.Fatalf("unexpected media: %q %s", data, resp.Header.Get("Content-Type"))
	}

	// Members & stickers
	for _, p := range []string{"/v1/telegram/threads/-1001/members", "/v1/telegram/stickers"} {
		resp = doReq(t, http.MethodGet, srv.URL+p, nil, acct)
		resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("%s status %d", p, resp.StatusCode)
		}
	}

	// Exclusive routes
	resp = doReq(t, http.MethodGet, srv.URL+"/v1/telegram/saved", nil, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("saved status %d", resp.StatusCode)
	}
	resp = doReq(t, http.MethodGet, srv.URL+"/v1/telegram/folders", nil, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("folders status %d", resp.StatusCode)
	}
	resp = doReq(t, http.MethodGet, srv.URL+"/v1/telegram/threads/-1001/topics", nil, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("topics status %d", resp.StatusCode)
	}
	resp = doReq(t, http.MethodPost, srv.URL+"/v1/telegram/threads/-1001/topics", CreateTopicRequest{Title: "Design", IconEmoji: "🎨"}, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("create topic status %d", resp.StatusCode)
	}
	resp = doReq(t, http.MethodPost, srv.URL+"/v1/telegram/threads/-1001/topics/5/close", CloseTopicRequest{Closed: true}, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || !fake.lastTopicClose {
		t.Fatalf("close topic failed: %d", resp.StatusCode)
	}
	resp = doReq(t, http.MethodGet, srv.URL+"/v1/telegram/threads/-1001/scheduled", nil, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("scheduled status %d", resp.StatusCode)
	}
	resp = doReq(t, http.MethodDelete, srv.URL+"/v1/telegram/threads/-1001/scheduled/30", nil, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || fake.deletedSchedID != 30 {
		t.Fatalf("delete scheduled failed: %d", resp.StatusCode)
	}
	resp = doReq(t, http.MethodPost, srv.URL+"/v1/telegram/threads/-1001/scheduled/30/send-now", nil, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("send-now failed: %d", resp.StatusCode)
	}
	resp = doReq(t, http.MethodPut, srv.URL+"/v1/telegram/threads/-1001/ttl", TTLRequest{Seconds: 86400}, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || fake.lastTTL != 86400 {
		t.Fatalf("ttl failed: %d %d", resp.StatusCode, fake.lastTTL)
	}
	resp = doReq(t, http.MethodPost, srv.URL+"/v1/telegram/threads/-1001/polls", CreatePollRequest{Question: "Q?", Options: []string{"A", "B"}, IsQuiz: true}, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || !fake.lastPollReq.IsQuiz {
		t.Fatalf("create poll failed: %d", resp.StatusCode)
	}
	resp = doReq(t, http.MethodPost, srv.URL+"/v1/telegram/threads/-1001/messages/50/poll-vote", PollVoteRequest{OptionIndices: []int{1}}, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || len(fake.lastVote) != 1 || fake.lastVote[0] != 1 {
		t.Fatalf("poll vote failed: %d", resp.StatusCode)
	}
	resp = doReq(t, http.MethodGet, srv.URL+"/v1/telegram/threads/-1001/messages/50/comments", nil, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("comments failed: %d", resp.StatusCode)
	}
	resp = doReq(t, http.MethodGet, srv.URL+"/v1/telegram/threads/99/bot-commands", nil, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("bot commands failed: %d", resp.StatusCode)
	}
	resp = doReq(t, http.MethodPost, srv.URL+"/v1/telegram/threads/99/messages/7/callback", CallbackRequest{Data: "ok_1"}, acct)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || fake.lastCallback != "ok_1" {
		t.Fatalf("callback failed: %d", resp.StatusCode)
	}
}

func TestWriteClientErrorMapping(t *testing.T) {
	cases := []struct {
		name       string
		err        error
		wantStatus int
		wantRetry  string
	}{
		{"flood wait", tgerr.New(420, "FLOOD_WAIT_30"), http.StatusTooManyRequests, "30"},
		{"flood premium wait", tgerr.New(420, "FLOOD_PREMIUM_WAIT_15"), http.StatusTooManyRequests, "15"},
		{"slowmode wait", tgerr.New(420, "SLOWMODE_WAIT_10"), http.StatusTooManyRequests, "10"},
		{"invalid code", tgerr.New(400, "PHONE_CODE_INVALID"), http.StatusBadRequest, ""},
		{"session revoked", tgerr.New(401, "SESSION_REVOKED"), http.StatusUnauthorized, ""},
		{"channel private", tgerr.New(403, "CHANNEL_PRIVATE"), http.StatusForbidden, ""},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			rec := httptest.NewRecorder()
			writeClientError(rec, tc.err)
			if rec.Code != tc.wantStatus {
				t.Fatalf("got status %d, want %d", rec.Code, tc.wantStatus)
			}
			if got := rec.Header().Get("Retry-After"); got != tc.wantRetry {
				t.Fatalf("got Retry-After %q, want %q", got, tc.wantRetry)
			}
		})
	}
}

func TestStoragePersistenceAndSessionRotation(t *testing.T) {
	dbPath := filepath.Join(t.TempDir(), "telegram.db")
	db, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if err := initTelegramSchema(db); err != nil {
		t.Fatal(err)
	}

	acct := "42"
	store := &dbSessionStorage{db: db, accountID: func() string { return acct }}
	if err := store.StoreSession(context.Background(), []byte("session-v1")); err != nil {
		t.Fatal(err)
	}
	if err := store.StoreSession(context.Background(), []byte("session-v2")); err != nil {
		t.Fatal(err)
	}
	got, err := store.LoadSession(context.Background())
	if err != nil || string(got) != "session-v2" {
		t.Fatalf("got session %q err=%v", got, err)
	}
	store.Clear()
	if err := deleteSessionRecord(db, acct); err != nil {
		t.Fatal(err)
	}
	got, err = store.LoadSession(context.Background())
	if err != nil || len(got) != 0 {
		t.Fatalf("expected cleared session after logout, got %q err=%v", got, err)
	}

	if err := upsertPeer(db, acct, storedPeer{ThreadID: "-10099", PeerType: "channel", PeerID: 99, AccessHash: 123456}); err != nil {
		t.Fatal(err)
	}
	peers, err := loadPeers(db, acct)
	if err != nil || len(peers) != 1 || peers[0].AccessHash != 123456 {
		t.Fatalf("unexpected peers: %+v err=%v", peers, err)
	}

	if err := upsertMessage(db, acct, Message{ID: 10, ThreadID: "-10099", SenderID: "1", Text: "hi", Timestamp: 1}); err != nil {
		t.Fatal(err)
	}
	if err := deleteMessageRecord(db, acct, "-10099", 10); err != nil {
		t.Fatal(err)
	}
	var count int
	_ = db.QueryRow(`SELECT count(*) FROM telegram_messages WHERE account_id=? AND msg_id=10`, acct).Scan(&count)
	if count != 0 {
		t.Fatalf("expected deleted message row, got count=%d", count)
	}

	if err := upsertScheduled(db, acct, "-10099", []ScheduledMessage{{ID: 55, ThreadID: "-10099", Text: "later", ScheduleDate: 1900000000}}); err != nil {
		t.Fatal(err)
	}
	if err := deleteScheduledRecord(db, acct, "-10099", 55); err != nil {
		t.Fatal(err)
	}
	_ = db.QueryRow(`SELECT count(*) FROM telegram_scheduled WHERE account_id=? AND msg_id=55`, acct).Scan(&count)
	if count != 0 {
		t.Fatalf("expected deleted scheduled row, got count=%d", count)
	}
}

func TestGotdHelpers(t *testing.T) {
	if got := utf16Len("hi 😀"); got != 5 {
		t.Fatalf("utf16Len(hi 😀) = %d, want 5", got)
	}
	if isMutedNow(100, 200) {
		t.Fatal("expired mute should be false")
	}
	if !isMutedNow(300, 200) {
		t.Fatal("future mute should be true")
	}
	if got := peerIDToThreadID(&tg.PeerChannel{ChannelID: 77}); got != "-10077" {
		t.Fatalf("peerIDToThreadID channel = %q", got)
	}
	if id := extractSentMessageID(&tg.UpdateShortSentMessage{ID: 88}); id != 88 {
		t.Fatalf("extractSentMessageID short = %d", id)
	}
	if id := extractSentMessageID(&tg.Updates{Updates: []tg.UpdateClass{&tg.UpdateMessageID{ID: 99}}}); id != 99 {
		t.Fatalf("extractSentMessageID updates = %d", id)
	}

	gc := newGotdClient(0, "", nil)
	rc := tg.ReactionCount{Reaction: &tg.ReactionEmoji{Emoticon: "🔥"}, Count: 2}
	rc.SetChosenOrder(1)
	msg := gc.mapMessage("1", &tg.Message{
		ID:        1,
		Message:   "x",
		Reactions: tg.MessageReactions{Results: []tg.ReactionCount{rc}},
	})
	if len(msg.Reactions) != 1 || !msg.Reactions[0].Chosen {
		t.Fatalf("expected Chosen reaction, got %+v", msg.Reactions)
	}

	// Round-2 helpers: selectLargestPhotoSize, isSafeInlineMIME, validateCreatePollRequest, mapEntities, Range download
	sizes := []tg.PhotoSizeClass{
		&tg.PhotoSizeEmpty{Type: "e"},
		&tg.PhotoStrippedSize{Type: "i"},
		&tg.PhotoSize{Type: "m", W: 320, H: 240},
		&tg.PhotoSizeProgressive{Type: "x", W: 800, H: 600},
		&tg.PhotoPathSize{Type: "j"},
	}
	if got := selectLargestPhotoSize(sizes); got != "x" {
		t.Fatalf("selectLargestPhotoSize = %q, want x", got)
	}
	if isSafeInlineMIME("text/html") || isSafeInlineMIME("image/svg+xml") || !isSafeInlineMIME("image/png") {
		t.Fatal("isSafeInlineMIME mismatch")
	}
	badIdx := 5
	if err := validateCreatePollRequest(CreatePollRequest{Question: "Q", Options: []string{"A", "B"}, CorrectOptionIndex: &badIdx}); err == nil {
		t.Fatal("expected out of range correctOptionIndex error")
	}
	if ents := mapEntities([]tg.MessageEntityClass{
		&tg.MessageEntityURL{Offset: 0, Length: 5},
		&tg.MessageEntityBotCommand{Offset: 6, Length: 6},
		&tg.MessageEntityMentionName{Offset: 13, Length: 4},
	}); len(ents) != 3 {
		t.Fatalf("mapEntities = %+v", ents)
	}
}

func TestDownloadMediaRangeAndStatusQRExpiresAt(t *testing.T) {
	state, _, srv := newTestServer(t)
	state.applyAuthenticatedUser(AuthUser{AccountID: "42", Username: "alice", DisplayName: "Alice"})

	req, _ := http.NewRequest(http.MethodGet, srv.URL+"/v1/telegram/threads/-1001/media/7", nil)
	req.Header.Set(httpapi.AccountIDHeader, "42")
	req.Header.Set("Range", "bytes=0-3")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusPartialContent || string(body) != "fake" {
		t.Fatalf("range download status=%d body=%q", resp.StatusCode, body)
	}
	if resp.Header.Get("X-Content-Type-Options") != "nosniff" {
		t.Fatal("missing nosniff header")
	}

	state.mu.Lock()
	state.qrExpiresAt = 1800000123
	state.mu.Unlock()
	if st := state.statusSnapshot(); st.QRExpiresAt != 1800000123 {
		t.Fatalf("QRExpiresAt = %d, want 1800000123", st.QRExpiresAt)
	}
}

func TestAvatarURLHelpersAndDownloadRoute(t *testing.T) {
	if got := avatarURLForUser(&tg.User{ID: 7, Photo: &tg.UserProfilePhotoEmpty{}}); got != "" {
		t.Fatalf("empty user photo = %q, want empty", got)
	}
	if got := avatarURLForUser(&tg.User{ID: 7, Photo: &tg.UserProfilePhoto{PhotoID: 991}}); got != "/v1/telegram/avatars/7?v=991" {
		t.Fatalf("user photo URL = %q", got)
	}
	if got := avatarURLForChat(55, false, &tg.ChatPhotoEmpty{}); got != "" {
		t.Fatalf("empty chat photo = %q, want empty", got)
	}
	if got := avatarURLForChat(55, false, &tg.ChatPhoto{PhotoID: 222}); got != "/v1/telegram/avatars/-55?v=222" {
		t.Fatalf("chat photo URL = %q", got)
	}
	if got := avatarURLForChat(88, true, &tg.ChatPhoto{PhotoID: 333}); got != "/v1/telegram/avatars/-10088?v=333" {
		t.Fatalf("channel photo URL = %q", got)
	}

	state, fc, srv := newTestServer(t)
	state.applyAuthenticatedUser(AuthUser{
		AccountID:   "42",
		Username:    "alice",
		DisplayName: "Alice",
		AvatarURL:   "/v1/telegram/avatars/42?v=555",
	})
	if st := state.statusSnapshot(); st.AvatarURL != "/v1/telegram/avatars/42?v=555" {
		t.Fatalf("status AvatarURL = %q", st.AvatarURL)
	}

	// Missing X-Account-ID must be rejected by AccountScope.
	unauthReq, _ := http.NewRequest(http.MethodGet, srv.URL+"/v1/telegram/avatars/42?v=555", nil)
	unauthResp, err := http.DefaultClient.Do(unauthReq)
	if err != nil {
		t.Fatal(err)
	}
	unauthResp.Body.Close()
	if unauthResp.StatusCode != http.StatusBadRequest {
		t.Fatalf("unauthenticated avatar status = %d, want 400", unauthResp.StatusCode)
	}

	// First request hits DownloadAvatar and populates cache.
	req, _ := http.NewRequest(http.MethodGet, srv.URL+"/v1/telegram/avatars/42?v=555", nil)
	req.Header.Set(httpapi.AccountIDHeader, "42")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || len(body) == 0 {
		t.Fatalf("avatar status=%d len=%d", resp.StatusCode, len(body))
	}
	if resp.Header.Get("X-Content-Type-Options") != "nosniff" {
		t.Fatal("missing nosniff header")
	}
	if resp.Header.Get("Cache-Control") != "private, max-age=3600" {
		t.Fatalf("Cache-Control = %q", resp.Header.Get("Cache-Control"))
	}

	// Second request with same photoID hits in-memory cache.
	req2, _ := http.NewRequest(http.MethodGet, srv.URL+"/v1/telegram/avatars/42?v=555", nil)
	req2.Header.Set(httpapi.AccountIDHeader, "42")
	resp2, err := http.DefaultClient.Do(req2)
	if err != nil {
		t.Fatal(err)
	}
	resp2.Body.Close()
	if resp2.StatusCode != http.StatusOK || fc.avatarCalls != 1 {
		t.Fatalf("expected cache hit: status=%d calls=%d", resp2.StatusCode, fc.avatarCalls)
	}

	// Missing avatar returns 404.
	reqMiss, _ := http.NewRequest(http.MethodGet, srv.URL+"/v1/telegram/avatars/missing", nil)
	reqMiss.Header.Set(httpapi.AccountIDHeader, "42")
	respMiss, err := http.DefaultClient.Do(reqMiss)
	if err != nil {
		t.Fatal(err)
	}
	respMiss.Body.Close()
	if respMiss.StatusCode != http.StatusNotFound {
		t.Fatalf("missing avatar status=%d, want 404", respMiss.StatusCode)
	}

	// clearSession clears AvatarURL and avatar cache.
	state.clearSession()
	if st := state.statusSnapshot(); st.AvatarURL != "" {
		t.Fatalf("expected empty AvatarURL after clearSession, got %q", st.AvatarURL)
	}
	if _, ok := state.cachedAvatar("42:555"); ok {
		t.Fatal("expected avatar cache cleared after clearSession")
	}
}
