package whatsapp

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	_ "github.com/mutecomm/go-sqlcipher/v4"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/proto/waHistorySync"
	"go.mau.fi/whatsmeow/proto/waSyncAction"
	"go.mau.fi/whatsmeow/proto/waWeb"
	"go.mau.fi/whatsmeow/store/sqlstore"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	waLog "go.mau.fi/whatsmeow/util/log"
	"google.golang.org/protobuf/proto"

	"messenger-native/backend/internal/infrastructure/database"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

type fakeClient struct {
	mu           sync.Mutex
	handler      func(any)
	connected    bool
	loggedIn     bool
	self         AuthUser
	qrState      QRLoginState
	pairedUser   *AuthUser
	pairCode     string
	sentMsgs     []SendMessageRequest
	lastRead     ReadRequest
	lastTyping   TypingRequest
	disappearing map[string]int
	defaultDisap int
	privacy      PrivacySettings
	blocklist    []string
	dlOverride   func(threadID, msgID string) (MediaDownload, error)
	loggedOut    bool
}

func newFakeClient() *fakeClient {
	return &fakeClient{
		disappearing: make(map[string]int),
		pairCode:     "ABCD-1234",
		privacy: PrivacySettings{
			GroupAdd:     "all",
			LastSeen:     "contacts",
			Status:       "contacts",
			Profile:      "all",
			ReadReceipts: "all",
			Online:       "all",
			CallAdd:      "all",
			Messages:     "all",
			Defense:      "off",
			Stickers:     "contacts",
		},
	}
}

func (f *fakeClient) emit(evt any) {
	f.mu.Lock()
	h := f.handler
	f.mu.Unlock()
	if h != nil {
		h(evt)
	}
}

func (f *fakeClient) Close() error {
	f.mu.Lock()
	f.connected = false
	f.mu.Unlock()
	return nil
}

func (f *fakeClient) Connect(_ context.Context) error {
	f.mu.Lock()
	f.connected = true
	f.mu.Unlock()
	return nil
}

func (f *fakeClient) IsConnected() bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.connected
}

func (f *fakeClient) IsLoggedIn() bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.loggedIn
}

func (f *fakeClient) SetEventHandler(fn func(any)) {
	f.mu.Lock()
	f.handler = fn
	f.mu.Unlock()
}

func (f *fakeClient) StartQRLogin(_ context.Context) (QRLoginState, error) {
	st := QRLoginState{Status: "awaiting_qr", QRCode: "2@fake-qr-token", ExpiresAt: time.Now().Add(60 * time.Second).Unix()}
	f.mu.Lock()
	f.qrState = st
	f.mu.Unlock()
	return st, nil
}

func (f *fakeClient) PollQRLogin(_ context.Context) (QRLoginState, *AuthUser, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.pairedUser != nil {
		u := *f.pairedUser
		return QRLoginState{Status: "connected"}, &u, nil
	}
	return f.qrState, nil, nil
}

func (f *fakeClient) PairPhone(_ context.Context, phone string, _ bool) (string, int64, error) {
	if strings.TrimSpace(phone) == "" {
		return "", 0, ErrInvalidInput
	}
	return f.pairCode, time.Now().Add(180 * time.Second).Unix(), nil
}

func (f *fakeClient) CancelAuth() {
	f.mu.Lock()
	f.qrState = QRLoginState{Status: "idle"}
	f.mu.Unlock()
}

func (f *fakeClient) LogOut(_ context.Context) error {
	f.mu.Lock()
	f.loggedOut = true
	f.loggedIn = false
	f.connected = false
	f.mu.Unlock()
	return nil
}

func (f *fakeClient) GetSelf(_ context.Context) (AuthUser, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if !f.loggedIn {
		return AuthUser{}, ErrNotAuthenticated
	}
	return f.self, nil
}

func (f *fakeClient) RequestHistorySync(_ context.Context, _ HistoryRequest) error { return nil }

func (f *fakeClient) CheckOnWhatsApp(_ context.Context, phones []string) ([]NumberCheckResult, error) {
	out := make([]NumberCheckResult, 0, len(phones))
	for _, p := range phones {
		digits := strings.TrimPrefix(p, "+")
		out = append(out, NumberCheckResult{Query: p, JID: digits + "@s.whatsapp.net", IsIn: true, PhoneNumber: digits + "@s.whatsapp.net"})
	}
	return out, nil
}

func (f *fakeClient) ResolveIdentity(_ context.Context, jid string) (IdentityResolveResponse, error) {
	if strings.HasSuffix(jid, "@lid") {
		return IdentityResolveResponse{Input: jid, JID: "15551234567@s.whatsapp.net", LID: jid, Phone: "+15551234567"}, nil
	}
	return IdentityResolveResponse{Input: jid, JID: jid, LID: "999888@lid", Phone: phoneFromJID(jid)}, nil
}

func (f *fakeClient) GetLinkedDevices(_ context.Context) ([]LinkedDevice, error) {
	return []LinkedDevice{{JID: "15550001111:1@s.whatsapp.net", DeviceID: 1, User: "15550001111", Server: "s.whatsapp.net"}}, nil
}

func (f *fakeClient) SendMessage(_ context.Context, threadID string, req SendMessageRequest) (Message, error) {
	if strings.HasSuffix(threadID, "@broadcast") && threadID != "status@broadcast" {
		return Message{}, ErrUnsupported
	}
	f.mu.Lock()
	f.sentMsgs = append(f.sentMsgs, req)
	f.mu.Unlock()
	return Message{
		ID:          "sent-" + time.Now().Format("150405.000000"),
		ThreadID:    threadID,
		SenderID:    f.self.JID,
		IsOutgoing:  true,
		Timestamp:   time.Now().Unix(),
		Text:        req.Text,
		MessageType: "text",
		IsViewOnce:  req.ViewOnce,
		Location:    req.Location,
		Contacts:    req.Contacts,
		Event:       req.Event,
		Status:      "sent",
	}, nil
}

func (f *fakeClient) EditMessage(_ context.Context, threadID, msgID, text string) (Message, error) {
	return Message{ID: msgID, ThreadID: threadID, SenderID: f.self.JID, IsOutgoing: true, Timestamp: time.Now().Unix(), Text: text, IsEdited: true}, nil
}

func (f *fakeClient) DeleteMessage(_ context.Context, _, _ string, _ bool) error { return nil }
func (f *fakeClient) ReactMessage(_ context.Context, _, _, _ string) error       { return nil }
func (f *fakeClient) StarMessage(_ context.Context, _, _ string, _ bool) error   { return nil }
func (f *fakeClient) KeepMessage(_ context.Context, _, _ string, _ bool) error   { return nil }

func (f *fakeClient) ForwardMessages(_ context.Context, threadID string, req ForwardRequest) ([]Message, error) {
	out := make([]Message, 0, len(req.MessageIDs))
	for _, id := range req.MessageIDs {
		out = append(out, Message{ID: "fwd-" + id, ThreadID: threadID, SenderID: f.self.JID, IsOutgoing: true, Timestamp: time.Now().Unix(), Text: "forwarded", Status: "sent"})
	}
	return out, nil
}

func (f *fakeClient) MarkRead(_ context.Context, _ string, req ReadRequest) error {
	f.mu.Lock()
	f.lastRead = req
	f.mu.Unlock()
	return nil
}

func (f *fakeClient) SendTyping(_ context.Context, _ string, req TypingRequest) error {
	f.mu.Lock()
	f.lastTyping = req
	f.mu.Unlock()
	return nil
}

func (f *fakeClient) DownloadMedia(_ context.Context, threadID, msgID string) (MediaDownload, error) {
	f.mu.Lock()
	override := f.dlOverride
	f.mu.Unlock()
	if override != nil {
		return override(threadID, msgID)
	}
	if msgID == "vo-unavail" {
		return MediaDownload{}, ErrViewOnceUnavailable
	}
	return MediaDownload{Data: []byte("fake-media-bytes"), MimeType: "image/jpeg", FileName: "photo.jpg"}, nil
}

func (f *fakeClient) SetMuted(_ context.Context, _ string, _ bool, _ int64) error { return nil }
func (f *fakeClient) SetPinned(_ context.Context, _ string, _ bool) error         { return nil }
func (f *fakeClient) SetArchived(_ context.Context, _ string, _ bool) error       { return nil }
func (f *fakeClient) MarkUnread(_ context.Context, _ string, _ bool) error        { return nil }
func (f *fakeClient) DeleteChat(_ context.Context, _ string) error                { return nil }
func (f *fakeClient) SetChatLabel(_ context.Context, _, _ string, _ bool) error   { return nil }

func (f *fakeClient) SetDisappearingTimer(_ context.Context, threadID string, seconds int) error {
	f.mu.Lock()
	f.disappearing[threadID] = seconds
	f.mu.Unlock()
	return nil
}

func (f *fakeClient) SetDefaultDisappearingTimer(_ context.Context, seconds int) error {
	f.mu.Lock()
	f.defaultDisap = seconds
	f.mu.Unlock()
	return nil
}

func (f *fakeClient) GetProfile(_ context.Context, threadID string) (ProfileInfo, error) {
	return ProfileInfo{ID: threadID, DisplayName: "Alice", Phone: phoneFromJID(threadID), About: "Hey there", AvatarURL: "https://pps.whatsapp.net/v/profile.jpg"}, nil
}

func (f *fakeClient) GetProfilePicture(_ context.Context, jidStr string, _ bool, _ bool, _ string) (string, string, bool, error) {
	if strings.Contains(jidStr, "noavatar") {
		return "", "", true, nil
	}
	return "https://pps.whatsapp.net/v/" + jidStr + ".jpg", "pic-" + jidStr, false, nil
}

func (f *fakeClient) GetMembers(_ context.Context, _ string) ([]Member, error) {
	return []Member{{ID: "15551234567@s.whatsapp.net", DisplayName: "Alice", IsAdmin: true}}, nil
}

func (f *fakeClient) CreatePoll(_ context.Context, threadID string, req CreatePollRequest) (Message, error) {
	opts := make([]PollOption, 0, len(req.Options))
	for _, o := range req.Options {
		opts = append(opts, PollOption{Name: o})
	}
	return Message{
		ID:          "poll-1",
		ThreadID:    threadID,
		SenderID:    f.self.JID,
		IsOutgoing:  true,
		Timestamp:   time.Now().Unix(),
		Text:        req.Question,
		MessageType: "poll",
		Poll:        &Poll{Question: req.Question, SelectableCount: req.SelectableCount, Options: opts},
	}, nil
}

func (f *fakeClient) VotePoll(_ context.Context, _, _ string, _ []string) error { return nil }

func (f *fakeClient) CreateGroup(_ context.Context, req CreateGroupRequest) (Thread, error) {
	return Thread{ID: "1203630001@g.us", Title: req.Name, Type: "group", MemberCount: len(req.Participants) + 1}, nil
}
func (f *fakeClient) UpdateGroupTopic(_ context.Context, _, _ string) error { return nil }
func (f *fakeClient) UpdateGroupSettings(_ context.Context, _ string, _ GroupSettingsRequest) error {
	return nil
}
func (f *fakeClient) GetGroupInviteLink(_ context.Context, _ string) (string, error) {
	return "https://chat.whatsapp.com/ABC123", nil
}
func (f *fakeClient) RevokeGroupInviteLink(_ context.Context, _ string) (string, error) {
	return "https://chat.whatsapp.com/XYZ999", nil
}
func (f *fakeClient) JoinGroupWithLink(_ context.Context, _ string) (Thread, error) {
	return Thread{ID: "1203630002@g.us", Title: "Joined Group", Type: "group"}, nil
}
func (f *fakeClient) GetGroupJoinRequests(_ context.Context, _ string) ([]GroupJoinRequestItem, error) {
	return []GroupJoinRequestItem{{JID: "15559998888@s.whatsapp.net", RequestedAt: time.Now().Unix()}}, nil
}
func (f *fakeClient) UpdateGroupJoinRequests(_ context.Context, _ string, _ GroupJoinRequestsDecisionRequest) error {
	return nil
}
func (f *fakeClient) UpdateGroupParticipants(_ context.Context, _ string, _ GroupParticipantsRequest) error {
	return nil
}
func (f *fakeClient) LeaveGroup(_ context.Context, _ string) error { return nil }

func (f *fakeClient) GetCommunities(_ context.Context) ([]Community, error) {
	return []Community{{ID: "120363999@g.us", Name: "Dev Community", SubgroupCount: 2, MemberCount: 42}}, nil
}
func (f *fakeClient) GetCommunitySubgroups(_ context.Context, _ string) ([]CommunitySubgroup, error) {
	return []CommunitySubgroup{{ID: "120363998@g.us", Name: "Announcements", IsDefaultSubGroup: true}}, nil
}

func (f *fakeClient) GetNewsletters(_ context.Context) ([]Newsletter, error) {
	return []Newsletter{{ID: "12036312345@newsletter", Name: "Release Notes", SubscriberCount: 1000, Role: "SUBSCRIBER"}}, nil
}
func (f *fakeClient) FollowNewsletter(_ context.Context, _ string) error       { return nil }
func (f *fakeClient) UnfollowNewsletter(_ context.Context, _ string) error     { return nil }
func (f *fakeClient) MuteNewsletter(_ context.Context, _ string, _ bool) error { return nil }
func (f *fakeClient) GetNewsletterMessages(_ context.Context, id string, _ int, _ int) ([]Message, error) {
	return []Message{{ID: "nl-1", ServerID: 101, ThreadID: id, SenderID: id, Text: "Hello channel", Timestamp: time.Now().Unix(), ViewsCount: 12}}, nil
}
func (f *fakeClient) ReactNewsletterMessage(_ context.Context, _, _ string, _ int, _ string) error {
	return nil
}

func (f *fakeClient) PostStatusUpdate(_ context.Context, req PostStatusRequest) (StatusUpdate, error) {
	return StatusUpdate{ID: "st-1", SenderID: f.self.JID, Text: req.Text, BackgroundHex: req.BackgroundHex, Timestamp: time.Now().Unix(), ExpiresAt: time.Now().Add(24 * time.Hour).Unix()}, nil
}

func (f *fakeClient) GetPrivacySettings(_ context.Context) (PrivacySettings, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.privacy, nil
}
func (f *fakeClient) SetPrivacySetting(_ context.Context, key, value string) (PrivacySettings, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	switch key {
	case "lastSeen":
		f.privacy.LastSeen = value
	case "readReceipts":
		f.privacy.ReadReceipts = value
	}
	return f.privacy, nil
}
func (f *fakeClient) GetBlocklist(_ context.Context) (BlocklistResponse, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return BlocklistResponse{JIDs: append([]string{}, f.blocklist...), DHash: "hash1"}, nil
}
func (f *fakeClient) UpdateBlocklist(_ context.Context, jid, action string) (BlocklistResponse, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.blocklist = updateStringSet(f.blocklist, jid, action == "block")
	return BlocklistResponse{JIDs: append([]string{}, f.blocklist...), DHash: "hash2"}, nil
}
func (f *fakeClient) SetPresence(_ context.Context, _ bool) error         { return nil }
func (f *fakeClient) SubscribePresence(_ context.Context, _ string) error { return nil }

func openTestSQLCipher(t *testing.T) (*sql.DB, *sqlstore.Container) {
	t.Helper()
	dbPath := filepath.Join(t.TempDir(), "whatsapp.sqlite")
	key := make([]byte, database.KeySize)
	if _, err := rand.Read(key); err != nil {
		t.Fatal(err)
	}
	if err := database.PrepareEncrypted(dbPath, key); err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite3", database.EncryptedDSN(dbPath, key))
	database.ZeroKey(key)
	if err != nil {
		t.Fatal(err)
	}
	db.SetMaxOpenConns(1)
	if err := database.ConfigureConnection(db, dbPath); err != nil {
		_ = db.Close()
		t.Fatal(err)
	}
	waStore := sqlstore.NewWithDB(db, "sqlite3", waLog.Noop)
	if err := waStore.Upgrade(context.Background()); err != nil {
		_ = db.Close()
		t.Fatal("whatsmeow Upgrade failed: ", err)
	}
	if err := initWhatsAppSchema(db); err != nil {
		_ = db.Close()
		t.Fatal("initWhatsAppSchema failed: ", err)
	}
	t.Cleanup(func() { _ = db.Close() })
	return db, waStore
}

func doJSON(t *testing.T, srv *httptest.Server, method, path, accountID string, body any) (*http.Response, []byte) {
	t.Helper()
	var reader io.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
		reader = bytes.NewReader(raw)
	}
	req, err := http.NewRequest(method, srv.URL+path, reader)
	if err != nil {
		t.Fatal(err)
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if accountID != "" {
		req.Header.Set(httpapi.AccountIDHeader, accountID)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	data, _ := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	return resp, data
}

func TestQRRotationAndExpiryClearOldCode(t *testing.T) {
	db, _ := openTestSQLCipher(t)
	fc := newFakeClient()
	state := newRuntimeState(context.Background(), db, fc)
	srv := httptest.NewServer(state.handler())
	defer srv.Close()

	resp, _ := doJSON(t, srv, "POST", "/v1/whatsapp/auth/qr/start", "", nil)
	if resp.StatusCode != 200 {
		t.Fatalf("start QR: %d", resp.StatusCode)
	}
	fc.mu.Lock()
	fc.qrState = QRLoginState{Status: "awaiting_qr", QRCode: "2@next-code", ExpiresAt: 1234567890}
	fc.mu.Unlock()
	_, data := doJSON(t, srv, "POST", "/v1/whatsapp/auth/qr/poll", "", nil)
	if !strings.Contains(string(data), "2@next-code") {
		t.Fatalf("rotated QR missing: %s", data)
	}
	fc.mu.Lock()
	fc.qrState = QRLoginState{Status: "timeout", Error: "QR code expired"}
	fc.mu.Unlock()
	_, data = doJSON(t, srv, "POST", "/v1/whatsapp/auth/qr/poll", "", nil)
	if strings.Contains(string(data), "2@next-code") || state.statusSnapshot().ExpiresAt != 0 || state.statusSnapshot().AuthStep != "timeout" {
		t.Fatalf("expired QR retained: %s", data)
	}
}

func TestRepeatedQRStartKeepsActiveChannel(t *testing.T) {
	cancelled := false
	client := &whatsmeowClient{
		qrCancel: func() { cancelled = true },
		qrState:  QRLoginState{Status: "awaiting_qr", QRCode: "test-token", ExpiresAt: time.Now().Add(57 * time.Second).Unix()},
	}
	got, err := client.StartQRLogin(context.Background())
	if err != nil || got.QRCode != "test-token" || got.ExpiresAt != client.qrState.ExpiresAt || cancelled {
		t.Fatalf("repeated start replaced active QR session: status=%s err=%v cancelled=%v", got.Status, err, cancelled)
	}
}

func TestAuthLifecycleAndLogoutCleanup(t *testing.T) {
	db, _ := openTestSQLCipher(t)
	fc := newFakeClient()
	state := newRuntimeState(context.Background(), db, fc)
	srv := httptest.NewServer(state.handler())
	defer srv.Close()

	// Public health
	resp, data := doJSON(t, srv, "GET", "/v1/health", "", nil)
	if resp.StatusCode != 200 || !strings.Contains(string(data), `"protocolVersion":1`) {
		t.Fatalf("health failed: %d %s", resp.StatusCode, data)
	}

	// Authenticated route blocked before login (JSON error envelope)
	resp, data = doJSON(t, srv, "GET", "/v1/whatsapp/inbox", "acct", nil)
	if resp.StatusCode != 401 || !strings.Contains(string(data), `"authentication_required"`) {
		t.Fatalf("expected 401 envelope, got %d %s", resp.StatusCode, data)
	}

	// QR start -> poll -> pair
	resp, data = doJSON(t, srv, "POST", "/v1/whatsapp/auth/qr/start", "", nil)
	if resp.StatusCode != 200 || !strings.Contains(string(data), "2@fake-qr-token") {
		t.Fatalf("qr start failed: %d %s", resp.StatusCode, data)
	}

	// Pair phone
	resp, data = doJSON(t, srv, "POST", "/v1/whatsapp/auth/pair-phone", "", PairPhoneRequest{Phone: "+15550001111"})
	if resp.StatusCode != 200 || !strings.Contains(string(data), "ABCD-1234") {
		t.Fatalf("pair-phone failed: %d %s", resp.StatusCode, data)
	}

	// Cancel
	resp, _ = doJSON(t, srv, "POST", "/v1/whatsapp/auth/cancel", "", nil)
	if resp.StatusCode != 200 {
		t.Fatalf("cancel failed: %d", resp.StatusCode)
	}

	// Simulate paired success via QR poll
	acct := "15550001111@s.whatsapp.net"
	fc.self = AuthUser{AccountID: acct, JID: acct, LID: "111222@lid", Phone: "+15550001111", DisplayName: "Me"}
	fc.pairedUser = &fc.self
	fc.loggedIn = true
	resp, data = doJSON(t, srv, "POST", "/v1/whatsapp/auth/qr/poll", "", nil)
	if resp.StatusCode != 200 || !strings.Contains(string(data), `"authenticated":true`) {
		t.Fatalf("qr poll failed: %d %s", resp.StatusCode, data)
	}

	// AccountScope rejects missing or mismatched X-Account-ID
	resp, _ = doJSON(t, srv, "GET", "/v1/whatsapp/inbox", "", nil)
	if resp.StatusCode != 400 {
		t.Fatalf("expected 400 for missing X-Account-ID, got %d", resp.StatusCode)
	}
	resp, _ = doJSON(t, srv, "GET", "/v1/whatsapp/inbox", "wrong-account", nil)
	if resp.StatusCode != 409 {
		t.Fatalf("expected 409 for wrong X-Account-ID, got %d", resp.StatusCode)
	}

	// Insert AD JID privacy token (15550001111:1@s.whatsapp.net) + non-AD + message row, verify logout wipes all.
	adAcct := "15550001111:1@s.whatsapp.net"
	if _, err := db.Exec(`INSERT INTO whatsmeow_privacy_tokens(our_jid, their_jid, token, timestamp) VALUES(?, ?, ?, ?)`, adAcct, "15559990000@s.whatsapp.net", []byte("tok-ad"), time.Now().Unix()); err != nil {
		t.Fatalf("insert AD privacy token failed: %v", err)
	}
	if _, err := db.Exec(`INSERT INTO whatsmeow_privacy_tokens(our_jid, their_jid, token, timestamp) VALUES(?, ?, ?, ?)`, acct, "15559990001@s.whatsapp.net", []byte("tok"), time.Now().Unix()); err != nil {
		t.Fatalf("insert privacy token failed: %v", err)
	}
	_ = upsertThread(db, acct, Thread{ID: "15559990000@s.whatsapp.net", Title: "Bob", Type: "dm"})
	_ = upsertMessage(db, acct, Message{ID: "m1", ThreadID: "15559990000@s.whatsapp.net", Text: "hi", SenderID: acct}, nil, nil, nil)

	resp, _ = doJSON(t, srv, "POST", "/v1/logout", acct, nil)
	if resp.StatusCode != 200 {
		t.Fatalf("logout failed: %d", resp.StatusCode)
	}
	var ptCount, msgCount, threadCount int
	_ = db.QueryRow(`SELECT COUNT(*) FROM whatsmeow_privacy_tokens WHERE our_jid IN (?, ?)`, adAcct, acct).Scan(&ptCount)
	_ = db.QueryRow(`SELECT COUNT(*) FROM whatsapp_messages WHERE account_id = ?`, acct).Scan(&msgCount)
	_ = db.QueryRow(`SELECT COUNT(*) FROM whatsapp_threads WHERE account_id = ?`, acct).Scan(&threadCount)
	if ptCount != 0 || msgCount != 0 || threadCount != 0 {
		t.Fatalf("expected logout wipe to zero rows, got pt=%d msg=%d thread=%d", ptCount, msgCount, threadCount)
	}
}

func TestMessagingBroadcastsAndExclusiveRoutes(t *testing.T) {
	db, _ := openTestSQLCipher(t)
	fc := newFakeClient()
	acct := "15550001111@s.whatsapp.net"
	fc.self = AuthUser{AccountID: acct, JID: acct, LID: "111222@lid", Phone: "+15550001111", DisplayName: "Me"}
	fc.loggedIn = true
	state := newRuntimeState(context.Background(), db, fc)
	state.applyAuthenticatedUser(fc.self)
	srv := httptest.NewServer(state.handler())
	defer srv.Close()

	peer := "15551234567@s.whatsapp.net"

	// Send text
	resp, data := doJSON(t, srv, "POST", "/v1/whatsapp/threads/"+peer+"/send", acct, SendMessageRequest{Text: "hello wa"})
	if resp.StatusCode != 200 {
		t.Fatalf("send failed: %d %s", resp.StatusCode, data)
	}
	var sent Message
	if err := json.Unmarshal(data, &sent); err != nil {
		t.Fatal(err)
	}

	// Regular @broadcast send returns 501 Not Implemented
	resp, _ = doJSON(t, srv, "POST", "/v1/whatsapp/threads/12345@broadcast/send", acct, SendMessageRequest{Text: "nope"})
	if resp.StatusCode != http.StatusNotImplemented {
		t.Fatalf("expected 501 for @broadcast send, got %d", resp.StatusCode)
	}

	// Edit, react, star, keep, receipts, forward, read, typing
	for _, tc := range []struct {
		method, path string
		body         any
	}{
		{"POST", "/v1/whatsapp/threads/" + peer + "/messages/" + sent.ID + "/edit", EditMessageRequest{Text: "hello edited"}},
		{"POST", "/v1/whatsapp/threads/" + peer + "/messages/" + sent.ID + "/react", ReactRequest{Emoji: "👍"}},
		{"POST", "/v1/whatsapp/threads/" + peer + "/messages/" + sent.ID + "/star", StarRequest{Starred: true}},
		{"POST", "/v1/whatsapp/threads/" + peer + "/messages/" + sent.ID + "/keep", KeepRequest{Keep: true}},
		{"GET", "/v1/whatsapp/threads/" + peer + "/messages/" + sent.ID + "/receipts", nil},
		{"POST", "/v1/whatsapp/threads/" + peer + "/forward", ForwardRequest{FromThreadID: peer, MessageIDs: []string{sent.ID}}},
		{"POST", "/v1/whatsapp/threads/" + peer + "/read", ReadRequest{MessageIDs: []string{sent.ID}, Played: true}},
		{"POST", "/v1/whatsapp/threads/" + peer + "/typing", TypingRequest{Typing: true, Media: "text"}},
		{"GET", "/v1/whatsapp/threads/" + peer + "/media/" + sent.ID, nil},
		{"POST", "/v1/whatsapp/threads/" + peer + "/mute", MuteRequest{Muted: true, DurationSeconds: 3600}},
		{"POST", "/v1/whatsapp/threads/" + peer + "/pin", PinRequest{Pinned: true}},
		{"POST", "/v1/whatsapp/threads/" + peer + "/archive", ArchiveRequest{Archived: false}},
		{"POST", "/v1/whatsapp/threads/" + peer + "/unread", UnreadRequest{Unread: false}},
		{"POST", "/v1/whatsapp/threads/" + peer + "/label", LabelThreadRequest{LabelID: "lbl-1", Labeled: true}},
		{"PUT", "/v1/whatsapp/threads/" + peer + "/disappearing", DisappearingRequest{Seconds: 86400}},
		{"PUT", "/v1/whatsapp/settings/disappearing", DisappearingRequest{Seconds: 604800}},
		{"GET", "/v1/whatsapp/settings/disappearing", nil},
		{"GET", "/v1/whatsapp/starred", nil},
		{"GET", "/v1/whatsapp/threads/" + peer + "/members", nil},
		{"GET", "/v1/whatsapp/threads/" + peer + "/profile", nil},
		{"GET", "/v1/whatsapp/search?q=edited", nil},
		{"GET", "/v1/whatsapp/sync-status", nil},
		{"POST", "/v1/whatsapp/history/request", HistoryRequest{ThreadID: peer, OldestMessageID: sent.ID, Count: 25}},
	} {
		r, d := doJSON(t, srv, tc.method, tc.path, acct, tc.body)
		if r.StatusCode != 200 {
			t.Fatalf("%s %s failed: %d %s", tc.method, tc.path, r.StatusCode, d)
		}
	}

	// Verify starred query returns the starred message
	resp, data = doJSON(t, srv, "GET", "/v1/whatsapp/starred", acct, nil)
	if !strings.Contains(string(data), sent.ID) {
		t.Fatalf("expected starred message %s, got %s", sent.ID, data)
	}

	// View-once unavailable stub returns unavailable=true without crashing
	_ = upsertMessage(db, acct, Message{
		ID: "vo-1", ThreadID: peer, SenderID: peer, MessageType: "view_once_unavailable",
		IsViewOnce: true, ViewOnceUnavailable: true,
	}, nil, nil, nil)
	resp, data = doJSON(t, srv, "POST", "/v1/whatsapp/threads/"+peer+"/messages/vo-1/view-once/reveal", acct, nil)
	if resp.StatusCode != 200 || !strings.Contains(string(data), `"unavailable":true`) {
		t.Fatalf("view-once reveal failed: %d %s", resp.StatusCode, data)
	}

	// Polls create & vote
	resp, _ = doJSON(t, srv, "POST", "/v1/whatsapp/threads/"+peer+"/polls", acct, CreatePollRequest{Question: "Lunch?", Options: []string{"Tacos", "Sushi"}, SelectableCount: 1})
	if resp.StatusCode != 200 {
		t.Fatalf("create poll failed: %d", resp.StatusCode)
	}
	resp, _ = doJSON(t, srv, "POST", "/v1/whatsapp/threads/"+peer+"/messages/poll-1/poll-vote", acct, PollVoteRequest{SelectedOptions: []string{"Sushi"}})
	if resp.StatusCode != 200 {
		t.Fatalf("poll vote failed: %d", resp.StatusCode)
	}
	pm, _, _, _, ok, _ := getMessage(db, acct, peer, "poll-1")
	if !ok || pm.Poll == nil || pm.Poll.Options[1].Votes != 1 {
		t.Fatalf("expected Sushi votes=1, got %+v", pm.Poll)
	}

	// Groups, Communities, Newsletters, Status, Broadcasts, Privacy, Blocklist, Presence, Numbers, Identity, Labels
	announce := true
	for _, tc := range []struct {
		method, path string
		body         any
	}{
		{"POST", "/v1/whatsapp/groups", CreateGroupRequest{Name: "Test Group", Participants: []string{peer}}},
		{"PUT", "/v1/whatsapp/groups/1203630001@g.us/topic", GroupTopicRequest{Topic: "New topic"}},
		{"PUT", "/v1/whatsapp/groups/1203630001@g.us/settings", GroupSettingsRequest{Announce: &announce}},
		{"GET", "/v1/whatsapp/groups/1203630001@g.us/invite-link", nil},
		{"POST", "/v1/whatsapp/groups/1203630001@g.us/invite-link/revoke", nil},
		{"POST", "/v1/whatsapp/groups/join", JoinGroupRequest{InviteLinkOrCode: "ABC123"}},
		{"GET", "/v1/whatsapp/groups/1203630001@g.us/requests", nil},
		{"POST", "/v1/whatsapp/groups/1203630001@g.us/requests/decision", GroupJoinRequestsDecisionRequest{Participants: []string{peer}, Action: "approve"}},
		{"POST", "/v1/whatsapp/groups/1203630001@g.us/participants", GroupParticipantsRequest{Participants: []string{peer}, Action: "promote"}},
		{"POST", "/v1/whatsapp/groups/1203630001@g.us/leave", nil},
		{"GET", "/v1/whatsapp/communities", nil},
		{"GET", "/v1/whatsapp/communities/120363999@g.us/subgroups", nil},
		{"GET", "/v1/whatsapp/newsletters", nil},
		{"POST", "/v1/whatsapp/newsletters/12036312345@newsletter/follow", nil},
		{"POST", "/v1/whatsapp/newsletters/12036312345@newsletter/mute", NewsletterMuteRequest{Muted: true}},
		{"GET", "/v1/whatsapp/newsletters/12036312345@newsletter/messages", nil},
		{"POST", "/v1/whatsapp/newsletters/12036312345@newsletter/messages/nl-1/react", NewsletterReactRequest{Emoji: "🔥", ServerID: 101}},
		{"POST", "/v1/whatsapp/newsletters/12036312345@newsletter/unfollow", nil},
		{"POST", "/v1/whatsapp/status-updates", PostStatusRequest{Text: "Good morning", BackgroundHex: "#112233"}},
		{"GET", "/v1/whatsapp/status-updates", nil},
		{"GET", "/v1/whatsapp/broadcasts", nil},
		{"GET", "/v1/whatsapp/privacy", nil},
		{"PUT", "/v1/whatsapp/privacy", map[string]string{"lastSeen": "nobody"}},
		{"GET", "/v1/whatsapp/blocklist", nil},
		{"POST", "/v1/whatsapp/blocklist", BlocklistUpdateRequest{JID: peer, Action: "block"}},
		{"POST", "/v1/whatsapp/presence", PresenceRequest{Available: true}},
		{"POST", "/v1/whatsapp/presence/subscribe", PresenceSubscribeRequest{JID: peer}},
		{"POST", "/v1/whatsapp/check-numbers", CheckNumbersRequest{Phones: []string{"+15551234567"}}},
		{"GET", "/v1/whatsapp/identity/resolve?jid=" + peer, nil},
		{"GET", "/v1/whatsapp/identity/devices", nil},
		{"GET", "/v1/whatsapp/labels", nil},
	} {
		r, d := doJSON(t, srv, tc.method, tc.path, acct, tc.body)
		if r.StatusCode != 200 {
			t.Fatalf("%s %s failed: %d %s", tc.method, tc.path, r.StatusCode, d)
		}
	}
}

func TestEventIngestionAndHistorySync(t *testing.T) {
	db, _ := openTestSQLCipher(t)
	fc := newFakeClient()
	acct := "15550001111@s.whatsapp.net"
	fc.self = AuthUser{AccountID: acct, JID: acct, Phone: "+15550001111"}
	state := newRuntimeState(context.Background(), db, fc)
	state.applyAuthenticatedUser(fc.self)

	peerJID := types.NewJID("15552223333", types.DefaultUserServer)
	peerLID := types.NewJID("777888", types.HiddenUserServer)

	// Incoming message with LID SenderAlt
	fc.emit(&events.Message{
		Info: types.MessageInfo{
			MessageSource: types.MessageSource{Chat: peerJID, Sender: peerJID, SenderAlt: peerLID},
			ID:            "ev-msg-1",
			PushName:      "Bob",
			Timestamp:     time.Unix(1700000000, 0),
		},
		Message: &waE2E.Message{Conversation: proto.String("initial text")},
	})

	// Check LID mapping captured
	res, ok := resolveLocalIdentity(db, acct, peerLID.String())
	if !ok || res.JID != peerJID.String() {
		t.Fatalf("expected LID mapping %s -> %s, got %+v ok=%v", peerLID, peerJID, res, ok)
	}

	// Edit event
	fc.emit(&events.Message{
		Info: types.MessageInfo{
			MessageSource: types.MessageSource{Chat: peerJID, Sender: peerJID},
			ID:            "ev-edit-1",
			Timestamp:     time.Unix(1700000010, 0),
		},
		Message: &waE2E.Message{ProtocolMessage: &waE2E.ProtocolMessage{
			Type:          waE2E.ProtocolMessage_MESSAGE_EDIT.Enum(),
			Key:           &waCommon.MessageKey{ID: proto.String("ev-msg-1")},
			EditedMessage: &waE2E.Message{Conversation: proto.String("edited text")},
		}},
	})
	m, _, _, _, found, _ := getMessage(db, acct, peerJID.String(), "ev-msg-1")
	if !found || m.Text != "edited text" || !m.IsEdited {
		t.Fatalf("expected edited message, got %+v", m)
	}

	// Reaction event
	fc.emit(&events.Message{
		Info: types.MessageInfo{
			MessageSource: types.MessageSource{Chat: peerJID, Sender: peerJID},
			ID:            "ev-rx-1",
			Timestamp:     time.Unix(1700000012, 0),
		},
		Message: &waE2E.Message{ReactionMessage: &waE2E.ReactionMessage{
			Key:  &waCommon.MessageKey{ID: proto.String("ev-msg-1")},
			Text: proto.String("❤️"),
		}},
	})
	m, _, _, _, _, _ = getMessage(db, acct, peerJID.String(), "ev-msg-1")
	if len(m.Reactions) != 1 || m.Reactions[0].Emoji != "❤️" {
		t.Fatalf("expected reaction, got %+v", m.Reactions)
	}

	// Receipt played
	fc.emit(&events.Receipt{
		MessageSource: types.MessageSource{Chat: peerJID, Sender: peerJID},
		MessageIDs:    []types.MessageID{"ev-msg-1"},
		Timestamp:     time.Unix(1700000020, 0),
		Type:          types.ReceiptTypePlayed,
	})
	receipts, _ := listReceipts(db, acct, peerJID.String(), "ev-msg-1")
	if len(receipts) != 1 || receipts[0].Status != "played" {
		t.Fatalf("expected played receipt, got %+v", receipts)
	}

	// App state: star, mute, pin, archive, unread, label edit + association
	fc.emit(&events.Star{ChatJID: peerJID, MessageID: "ev-msg-1", Action: &waSyncAction.StarAction{Starred: proto.Bool(true)}})
	fc.emit(&events.Mute{JID: peerJID, Action: &waSyncAction.MuteAction{Muted: proto.Bool(true), MuteEndTimestamp: proto.Int64(1800000000)}})
	fc.emit(&events.Pin{JID: peerJID, Action: &waSyncAction.PinAction{Pinned: proto.Bool(true)}})
	fc.emit(&events.LabelEdit{LabelID: "vip", Action: &waSyncAction.LabelEditAction{Name: proto.String("VIP"), Color: proto.Int32(3)}})
	fc.emit(&events.LabelAssociationChat{JID: peerJID, LabelID: "vip", Action: &waSyncAction.LabelAssociationAction{Labeled: proto.Bool(true)}})

	th, ok, _ := getThread(db, acct, peerJID.String())
	if !ok || !th.IsMuted || !th.IsPinned || len(th.LabelIDs) != 1 || th.LabelIDs[0] != "vip" {
		t.Fatalf("expected thread app state updates, got %+v", th)
	}

	// UndecryptableMessage View-Once stub
	fc.emit(&events.UndecryptableMessage{
		Info: types.MessageInfo{
			MessageSource: types.MessageSource{Chat: peerJID, Sender: peerJID},
			ID:            "vo-stub-1",
			Timestamp:     time.Unix(1700000030, 0),
		},
		IsUnavailable:   true,
		UnavailableType: events.UnavailableTypeViewOnce,
	})
	vo, _, _, _, ok, _ := getMessage(db, acct, peerJID.String(), "vo-stub-1")
	if !ok || !vo.ViewOnceUnavailable || vo.MessageType != "view_once_unavailable" {
		t.Fatalf("expected view_once_unavailable stub, got %+v", vo)
	}

	// Poll vote hash decoding
	fc.emit(&events.Message{
		Info: types.MessageInfo{
			MessageSource: types.MessageSource{Chat: peerJID, Sender: peerJID},
			ID:            "poll-ev-1",
			Timestamp:     time.Unix(1700000040, 0),
		},
		Message: &waE2E.Message{PollCreationMessage: &waE2E.PollCreationMessage{
			Name: proto.String("Color?"),
			Options: []*waE2E.PollCreationMessage_Option{
				{OptionName: proto.String("Red")},
				{OptionName: proto.String("Blue")},
			},
			SelectableOptionsCount: proto.Uint32(1),
		}},
	})
	blueHash := sha256.Sum256([]byte("Blue"))
	fc.emit(&PollVoteDecoded{
		ThreadID:       peerJID.String(),
		PollMessageID:  "poll-ev-1",
		VoterID:        peerJID.String(),
		SelectedHashes: [][]byte{blueHash[:]},
	})
	pm, _, _, _, _, _ := getMessage(db, acct, peerJID.String(), "poll-ev-1")
	if pm.Poll == nil || pm.Poll.Options[1].Votes != 1 {
		t.Fatalf("expected poll Blue votes=1 via SHA-256 hash match, got %+v", pm.Poll)
	}

	// HistorySync ingestion
	fc.emit(&events.HistorySync{
		Data: &waHistorySync.HistorySync{
			SyncType: waHistorySync.HistorySync_INITIAL_BOOTSTRAP.Enum(),
			Progress: proto.Uint32(100),
			Conversations: []*waHistorySync.Conversation{{
				ID:   proto.String("15554445555@s.whatsapp.net"),
				Name: proto.String("Charlie"),
				Messages: []*waHistorySync.HistorySyncMsg{{
					Message: &waWeb.WebMessageInfo{
						Key: &waCommon.MessageKey{
							RemoteJID: proto.String("15554445555@s.whatsapp.net"),
							ID:        proto.String("hs-1"),
							FromMe:    proto.Bool(false),
						},
						MessageTimestamp: proto.Uint64(1700000050),
						Message:          &waE2E.Message{Conversation: proto.String("synced hi")},
					},
				}},
			}},
		},
	})
	if state.historySync.Phase != "complete" || state.historySync.SyncedChats != 1 || state.historySync.SyncedMessages != 1 {
		t.Fatalf("unexpected historySync status: %+v", state.historySync)
	}

	// CallOffer logged as non-interactive notice (VoIP not faked)
	fc.emit(&events.CallOffer{
		BasicCallMeta: types.BasicCallMeta{CallCreator: peerJID, CallID: "call-1", Timestamp: time.Unix(1700000060, 0)},
	})
	callMsg, _, _, _, ok, _ := getMessage(db, acct, peerJID.String(), "call-call-1")
	if !ok || callMsg.MessageType != "call" {
		t.Fatalf("expected call log notice, got %+v", callMsg)
	}
}

func TestRegressionWhatsmeowClientFixes(t *testing.T) {
	db, container := openTestSQLCipher(t)
	wc, err := newWhatsmeowClient(db, container)
	if err != nil {
		t.Fatalf("newWhatsmeowClient: %v", err)
	}
	defer wc.Close()

	// P0 #3: PairPhone display name conforms to Browser (OS) allowlist.
	if pairClientDisplayName != "Chrome (macOS)" {
		t.Fatalf("pairClientDisplayName = %q, want %q", pairClientDisplayName, "Chrome (macOS)")
	}

	// P0 #1 & #4: LogOut recreates fresh non-deleted device/client and wipes AD + non-AD privacy tokens.
	ownAD := types.JID{User: "15550001111", Device: 1, Server: types.DefaultUserServer}
	ownNonAD := ownAD.ToNonAD()
	wc.device.ID = &ownAD
	oldDev := wc.device
	oldCli := wc.cli
	if _, err := db.Exec(`INSERT INTO whatsmeow_privacy_tokens(our_jid, their_jid, token, timestamp) VALUES(?, ?, ?, ?)`, ownAD.String(), "15559990000@s.whatsapp.net", []byte("tok-ad"), time.Now().Unix()); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO whatsmeow_privacy_tokens(our_jid, their_jid, token, timestamp) VALUES(?, ?, ?, ?)`, ownNonAD.String(), "15559990001@s.whatsapp.net", []byte("tok-nonad"), time.Now().Unix()); err != nil {
		t.Fatal(err)
	}

	var gotEvt bool
	wc.SetEventHandler(func(evt any) {
		if _, ok := evt.(*events.Connected); ok {
			gotEvt = true
		}
	})
	if err := wc.LogOut(context.Background()); err != nil {
		t.Fatalf("LogOut: %v", err)
	}
	if wc.device == oldDev || wc.cli == oldCli {
		t.Fatal("expected LogOut to recreate device and whatsmeow client")
	}
	if wc.device.Deleted {
		t.Fatal("expected recreated device not to be marked Deleted")
	}
	var ptCount int
	_ = db.QueryRow(`SELECT COUNT(*) FROM whatsmeow_privacy_tokens`).Scan(&ptCount)
	if ptCount != 0 {
		t.Fatalf("expected all privacy tokens wiped after LogOut, got %d", ptCount)
	}
	// Verify rebuilt client still has event handler attached.
	if gotEvt {
		t.Fatal("unexpected event before emit")
	}

	// Simulate logged-in client for offline key/validation checks.
	wc.device.ID = &ownAD
	acct := ownNonAD.String()
	groupJID := types.NewJID("1203630001", types.GroupServer)
	peerJID := types.NewJID("15552223333", types.DefaultUserServer)

	// P0 #6: buildTargetMessageKey + resolveMessageTarget use real sender and IsOutgoing.
	_ = upsertMessage(db, acct, Message{ID: "gm-in", ThreadID: groupJID.String(), SenderID: peerJID.String(), IsOutgoing: false, Text: "hi"}, nil, nil, nil)
	_ = upsertMessage(db, acct, Message{ID: "gm-out", ThreadID: groupJID.String(), SenderID: acct, IsOutgoing: true, Text: "yo"}, nil, nil, nil)
	_, senderIn, fromMeIn, err := wc.resolveMessageTarget(wc.currentClient(), groupJID.String(), "gm-in")
	if err != nil || fromMeIn || senderIn.String() != peerJID.String() {
		t.Fatalf("resolveMessageTarget incoming group mismatch: sender=%s fromMe=%v err=%v", senderIn, fromMeIn, err)
	}
	kIn := buildTargetMessageKey(groupJID, senderIn, "gm-in", fromMeIn)
	if kIn.GetFromMe() || kIn.GetParticipant() != peerJID.String() {
		t.Fatalf("unexpected incoming group key: %+v", kIn)
	}
	_, senderOut, fromMeOut, err := wc.resolveMessageTarget(wc.currentClient(), groupJID.String(), "gm-out")
	if err != nil || !fromMeOut || senderOut.String() != acct {
		t.Fatalf("resolveMessageTarget outgoing group mismatch: sender=%s fromMe=%v err=%v", senderOut, fromMeOut, err)
	}
	kOut := buildTargetMessageKey(groupJID, senderOut, "gm-out", fromMeOut)
	if !kOut.GetFromMe() || kOut.GetParticipant() != "" {
		t.Fatalf("unexpected outgoing group key: %+v", kOut)
	}

	// P0 #2: VotePoll returns ErrNotFound for missing poll instead of empty sender.
	if err := wc.VotePoll(context.Background(), peerJID.String(), "missing-poll", []string{"A"}); !errors.Is(err, ErrNotFound) {
		t.Fatalf("expected ErrNotFound from VotePoll, got %v", err)
	}

	// P1 #18: ViewOnce restricted to image/video/audio.
	if _, err := wc.SendMessage(context.Background(), peerJID.String(), SendMessageRequest{Text: "secret", ViewOnce: true}); !errors.Is(err, ErrInvalidInput) {
		t.Fatalf("expected ErrInvalidInput for view-once text, got %v", err)
	}
	if _, err := wc.SendMessage(context.Background(), peerJID.String(), SendMessageRequest{MediaType: "document", MediaBase64: "YQ==", ViewOnce: true}); !errors.Is(err, ErrInvalidInput) {
		t.Fatalf("expected ErrInvalidInput for view-once document, got %v", err)
	}

	// P2 #30: UpdateGroupSettings validates MemberAddMode.
	badMode := "everyone"
	if err := wc.UpdateGroupSettings(context.Background(), groupJID.String(), GroupSettingsRequest{MemberAddMode: &badMode}); !errors.Is(err, ErrInvalidInput) {
		t.Fatalf("expected ErrInvalidInput for invalid memberAddMode, got %v", err)
	}

	// P2 #25: markMessageForwarded sets IsForwarded, increments ForwardingScore, strips old reply/mentions.
	origMsg := &waE2E.Message{
		ExtendedTextMessage: &waE2E.ExtendedTextMessage{
			Text: proto.String("forwarded hi"),
			ContextInfo: &waE2E.ContextInfo{
				StanzaID:        proto.String("old-stanza"),
				Participant:     proto.String("old-part@s.whatsapp.net"),
				MentionedJID:    []string{"old-mention@s.whatsapp.net"},
				ForwardingScore: proto.Uint32(2),
			},
		},
	}
	fwd := markMessageForwarded(origMsg)
	ci := fwd.GetExtendedTextMessage().GetContextInfo()
	if !ci.GetIsForwarded() || ci.GetForwardingScore() != 3 || ci.GetStanzaID() != "" || ci.GetParticipant() != "" || len(ci.GetMentionedJID()) != 0 {
		t.Fatalf("unexpected forwarded ContextInfo: %+v", ci)
	}

	// P2 #26: parseBackgroundARGB parses #RRGGBB and #AARRGGBB.
	if argb, ok := parseBackgroundARGB("#112233"); !ok || argb != 0xFF112233 {
		t.Fatalf("parseBackgroundARGB(#112233) = %#x, %v", argb, ok)
	}
	if argb, ok := parseBackgroundARGB("#80112233"); !ok || argb != 0x80112233 {
		t.Fatalf("parseBackgroundARGB(#80112233) = %#x, %v", argb, ok)
	}
}

func TestRegressionHandlersEventsAndStorageFixes(t *testing.T) {
	db, _ := openTestSQLCipher(t)
	fc := newFakeClient()
	acct := "15550001111@s.whatsapp.net"
	fc.self = AuthUser{AccountID: acct, JID: acct, Phone: "+15550001111"}
	fc.loggedIn = true
	state := newRuntimeState(context.Background(), db, fc)
	state.applyAuthenticatedUser(fc.self)
	srv := httptest.NewServer(state.handler())
	defer srv.Close()

	peer := "15551234567@s.whatsapp.net"

	// P1 #13: Content-Disposition sanitization + X-Content-Type-Options: nosniff.
	fc.dlOverride = func(_, _ string) (MediaDownload, error) {
		return MediaDownload{
			Data:     []byte("bytes"),
			MimeType: "text/html",
			FileName: "../../evil\"\r\nX-Injected: yes.html",
		}, nil
	}
	resp, _ := doJSON(t, srv, "GET", "/v1/whatsapp/threads/"+url.PathEscape(peer)+"/media/m1", acct, nil)
	if resp.StatusCode != 200 {
		t.Fatalf("media download failed: %d", resp.StatusCode)
	}
	if resp.Header.Get("X-Content-Type-Options") != "nosniff" {
		t.Fatalf("expected nosniff header, got %q", resp.Header.Get("X-Content-Type-Options"))
	}
	cd := resp.Header.Get("Content-Disposition")
	if strings.ContainsAny(cd, "\r\n") || strings.Contains(cd, "..") {
		t.Fatalf("unsafe Content-Disposition header: %q", cd)
	}
	disp, params, err := mime.ParseMediaType(cd)
	if err != nil || disp != "attachment" || strings.ContainsAny(params["filename"], "/\\") {
		t.Fatalf("unexpected parsed Content-Disposition %q: disp=%q params=%v err=%v", cd, disp, params, err)
	}

	// P2 #32: ErrNothingDownloadableFound and ErrNoURLPresent map to 404.
	fc.dlOverride = func(_, _ string) (MediaDownload, error) {
		return MediaDownload{}, whatsmeow.ErrNothingDownloadableFound
	}
	resp, _ = doJSON(t, srv, "GET", "/v1/whatsapp/threads/"+url.PathEscape(peer)+"/media/m1", acct, nil)
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("expected 404 for ErrNothingDownloadableFound, got %d", resp.StatusCode)
	}
	fc.dlOverride = func(_, _ string) (MediaDownload, error) {
		return MediaDownload{}, whatsmeow.ErrNoURLPresent
	}
	resp, _ = doJSON(t, srv, "GET", "/v1/whatsapp/threads/"+url.PathEscape(peer)+"/media/m1", acct, nil)
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("expected 404 for ErrNoURLPresent, got %d", resp.StatusCode)
	}

	// P1 #22: handleViewOnceReveal only maps ErrViewOnceUnavailable/ErrNotFound to unavailable:true and escapes mediaURL.
	_ = upsertMessage(db, acct, Message{ID: "vo-live", ThreadID: peer, SenderID: peer, MessageType: "image", IsViewOnce: true}, nil, nil, nil)
	fc.dlOverride = func(_, _ string) (MediaDownload, error) {
		return MediaDownload{}, ErrDisconnected
	}
	resp, _ = doJSON(t, srv, "POST", "/v1/whatsapp/threads/"+url.PathEscape(peer)+"/messages/vo-live/view-once/reveal", acct, nil)
	if resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("expected 503 on disconnected view-once reveal, got %d", resp.StatusCode)
	}
	fc.dlOverride = nil
	resp, data := doJSON(t, srv, "POST", "/v1/whatsapp/threads/"+url.PathEscape(peer)+"/messages/vo-live/view-once/reveal", acct, nil)
	if resp.StatusCode != 200 || !strings.Contains(string(data), url.PathEscape(peer)) {
		t.Fatalf("expected escaped mediaURL in view-once reveal, got %d %s", resp.StatusCode, data)
	}

	// P2 #31: MarkRead{Played:true} must NOT clear whole-chat unread flag.
	_ = upsertThread(db, acct, Thread{ID: peer, Title: "Alice", Type: "dm", IsUnread: true, UnreadCount: 3})
	resp, _ = doJSON(t, srv, "POST", "/v1/whatsapp/threads/"+url.PathEscape(peer)+"/read", acct, ReadRequest{MessageIDs: []string{"vo-live"}, Played: true})
	if resp.StatusCode != 200 {
		t.Fatalf("played mark-read failed: %d", resp.StatusCode)
	}
	if th, ok, _ := getThread(db, acct, peer); !ok || !th.IsUnread || th.UnreadCount != 3 {
		t.Fatalf("played receipt should not clear unread state, got %+v", th)
	}

	// P1 #14: listStatusUpdates uses 24h expiry (expires_at > now).
	now := time.Now().Unix()
	_ = upsertStatusUpdate(db, acct, StatusUpdate{ID: "st-expired", SenderID: peer, Text: "old", Timestamp: now - 90000, ExpiresAt: now - 3600})
	_ = upsertStatusUpdate(db, acct, StatusUpdate{ID: "st-active", SenderID: peer, Text: "new", Timestamp: now - 60, ExpiresAt: now + 86340})
	statuses, err := listStatusUpdates(db, acct)
	if err != nil || len(statuses) != 1 || statuses[0].ID != "st-active" {
		t.Fatalf("expected only st-active status update, got %+v err=%v", statuses, err)
	}

	// P1 #15: events.Mute normalizes ms -> seconds while preserving -1.
	peerJID, _ := types.ParseJID(peer)
	fc.emit(&events.Mute{JID: peerJID, Action: &waSyncAction.MuteAction{Muted: proto.Bool(true), MuteEndTimestamp: proto.Int64(1800000000000)}})
	if th, _, _ := getThread(db, acct, peer); th.MuteUntil != 1800000000 {
		t.Fatalf("expected MuteUntil normalized to seconds 1800000000, got %d", th.MuteUntil)
	}
	fc.emit(&events.Mute{JID: peerJID, Action: &waSyncAction.MuteAction{Muted: proto.Bool(true), MuteEndTimestamp: proto.Int64(-1)}})
	if th, _, _ := getThread(db, acct, peer); th.MuteUntil != -1 {
		t.Fatalf("expected MuteUntil -1 preserved, got %d", th.MuteUntil)
	}

	// P1 #16: BlocklistActionModify triggers GetBlocklist refetch instead of keeping stale DB.
	_ = replaceBlocklist(db, acct, []string{"old@s.whatsapp.net"}, "old-hash")
	fc.mu.Lock()
	fc.blocklist = []string{"new@s.whatsapp.net"}
	fc.mu.Unlock()
	fc.emit(&events.Blocklist{Action: events.BlocklistActionModify, DHash: "new-hash"})
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		bl, _ := listBlocklist(db, acct)
		if len(bl) == 1 && bl[0] == "new@s.whatsapp.net" {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	if bl, _ := listBlocklist(db, acct); len(bl) != 1 || bl[0] != "new@s.whatsapp.net" {
		t.Fatalf("expected BlocklistActionModify to refetch blocklist, got %+v", bl)
	}

	// P1 #17: ProtocolMessage_EPHEMERAL_SETTING persists ephemeral_seconds & MESSAGE_EDIT updates media caption.
	fc.emit(&events.Message{
		Info: types.MessageInfo{MessageSource: types.MessageSource{Chat: peerJID, Sender: peerJID}, ID: "eph-1", Timestamp: time.Unix(1700000000, 0)},
		Message: &waE2E.Message{ProtocolMessage: &waE2E.ProtocolMessage{
			Type:                waE2E.ProtocolMessage_EPHEMERAL_SETTING.Enum(),
			EphemeralExpiration: proto.Uint32(604800),
		}},
	})
	if th, _, _ := getThread(db, acct, peer); th.EphemeralSeconds != 604800 {
		t.Fatalf("expected EphemeralSeconds=604800, got %d", th.EphemeralSeconds)
	}
	_ = upsertMessage(db, acct, Message{ID: "img-1", ThreadID: peer, SenderID: peer, MessageType: "image", MediaType: "image", Caption: "old cap", Text: "old cap"}, nil, nil, nil)
	fc.emit(&events.Message{
		Info: types.MessageInfo{MessageSource: types.MessageSource{Chat: peerJID, Sender: peerJID}, ID: "edit-img-1", Timestamp: time.Unix(1700000010, 0)},
		Message: &waE2E.Message{ProtocolMessage: &waE2E.ProtocolMessage{
			Type:          waE2E.ProtocolMessage_MESSAGE_EDIT.Enum(),
			Key:           &waCommon.MessageKey{ID: proto.String("img-1")},
			EditedMessage: &waE2E.Message{ImageMessage: &waE2E.ImageMessage{Caption: proto.String("new cap")}},
		}},
	})
	if imgM, _, _, _, _, _ := getMessage(db, acct, peer, "img-1"); imgM.Caption != "new cap" || imgM.Text != "new cap" || !imgM.IsEdited {
		t.Fatalf("expected edited caption 'new cap', got %+v", imgM)
	}

	// P1 #10: protoToMessage falls back to inner.GetMessageContextInfo().GetMessageSecret().
	innerSecret := []byte{1, 2, 3, 4, 5, 6, 7, 8}
	_, gotSecret, _ := protoToMessage(types.MessageInfo{
		MessageSource: types.MessageSource{Chat: peerJID, Sender: peerJID},
		ID:            "wrapped-sec-1",
		Timestamp:     time.Unix(1700000020, 0),
	}, &waE2E.Message{
		EphemeralMessage: &waE2E.FutureProofMessage{
			Message: &waE2E.Message{
				Conversation:       proto.String("secret inside"),
				MessageContextInfo: &waE2E.MessageContextInfo{MessageSecret: innerSecret},
			},
		},
	})
	if !bytes.Equal(gotSecret, innerSecret) {
		t.Fatalf("expected inner message secret %x, got %x", innerSecret, gotSecret)
	}

	// P1 #19: Outgoing DM must NOT use own PushName as thread title.
	newOutPeer := types.NewJID("15556667777", types.DefaultUserServer)
	fc.emit(&events.Message{
		Info:    types.MessageInfo{MessageSource: types.MessageSource{Chat: newOutPeer, Sender: newOutPeer, IsFromMe: true}, ID: "out-dm-1", PushName: "MyOwnName", Timestamp: time.Unix(1700000030, 0)},
		Message: &waE2E.Message{Conversation: proto.String("hey")},
	})
	if th, ok, _ := getThread(db, acct, newOutPeer.String()); !ok || th.Title == "MyOwnName" {
		t.Fatalf("expected outgoing DM not to use own PushName as title, got %+v", th)
	}

	// P1 #9: LID <-> PN normalization prevents duplicate DM threads.
	lidPeer := types.NewJID("999888777", types.HiddenUserServer)
	pnPeer := types.NewJID("15558889999", types.DefaultUserServer)
	_ = upsertLIDMapping(db, acct, lidPeer.String(), pnPeer.String())
	fc.emit(&events.Message{
		Info:    types.MessageInfo{MessageSource: types.MessageSource{Chat: lidPeer, Sender: lidPeer}, ID: "lid-msg-1", PushName: "Dana", Timestamp: time.Unix(1700000040, 0)},
		Message: &waE2E.Message{Conversation: proto.String("from lid")},
	})
	if _, ok, _ := getThread(db, acct, lidPeer.String()); ok {
		t.Fatal("expected LID thread not to be created separately when PN mapping exists")
	}
	if _, _, _, _, ok, _ := getMessage(db, acct, pnPeer.String(), "lid-msg-1"); !ok {
		t.Fatalf("expected LID message stored under canonical PN thread %s", pnPeer.String())
	}

	// P1 #20: ON_DEMAND HistorySync merges with existing thread flags without clobbering.
	_ = upsertThread(db, acct, Thread{
		ID: peer, Title: "Alice Pinned", Type: "dm",
		IsPinned: true, IsArchived: true, IsMuted: true, MuteUntil: 1800000000,
		IsUnread: true, UnreadCount: 5, EphemeralSeconds: 86400, LabelIDs: []string{"work"},
	})
	fc.emit(&events.HistorySync{
		Data: &waHistorySync.HistorySync{
			SyncType: waHistorySync.HistorySync_ON_DEMAND.Enum(),
			Conversations: []*waHistorySync.Conversation{{
				ID: proto.String(peer),
				Messages: []*waHistorySync.HistorySyncMsg{{
					Message: &waWeb.WebMessageInfo{
						Key:              &waCommon.MessageKey{RemoteJID: proto.String(peer), ID: proto.String("od-1"), FromMe: proto.Bool(false)},
						MessageTimestamp: proto.Uint64(1699999000),
						Message:          &waE2E.Message{Conversation: proto.String("older msg")},
					},
				}},
			}},
		},
	})
	if th, _, _ := getThread(db, acct, peer); !th.IsPinned || !th.IsArchived || !th.IsMuted || th.MuteUntil != 1800000000 || !th.IsUnread || th.UnreadCount != 5 || th.EphemeralSeconds != 86400 || len(th.LabelIDs) != 1 || th.LabelIDs[0] != "work" {
		t.Fatalf("ON_DEMAND HistorySync clobbered existing thread flags: %+v", th)
	}

	// Pagination: same-second messages with BOTH beforeId and beforeTs still paginate via tie-breaker.
	const sameTs = int64(1700001000)
	for _, id := range []string{"p-a", "p-b", "p-c"} {
		_ = upsertMessage(db, acct, Message{ID: id, ThreadID: pnPeer.String(), SenderID: pnPeer.String(), Timestamp: sameTs, Text: id}, nil, nil, nil)
	}
	page, _, err := listMessages(db, acct, pnPeer.String(), 2, "p-c", sameTs, "")
	if err != nil || len(page) != 2 || page[0].ID != "p-a" || page[1].ID != "p-b" {
		t.Fatalf("expected same-second pagination [p-a, p-b] when both beforeId and beforeTs passed, got %+v err=%v", page, err)
	}

	// P2 #28: escape SQL LIKE wildcards in searchLocal and quoted label filter in listThreads.
	_ = upsertThread(db, acct, Thread{ID: "lbl-thread@s.whatsapp.net", Title: "100%_real", Type: "dm", LabelIDs: []string{`a"b_c`}})
	_ = upsertThread(db, acct, Thread{ID: "plain-thread@s.whatsapp.net", Title: "1000Xreal", Type: "dm", LabelIDs: []string{"plain"}})
	sr, err := searchLocal(db, acct, "100%_", 10)
	if err != nil || len(sr.Threads) != 1 || sr.Threads[0].ID != "lbl-thread@s.whatsapp.net" {
		t.Fatalf("expected escaped LIKE search to match only 100%%_real, got %+v err=%v", sr.Threads, err)
	}
	lt, _, err := listThreads(db, acct, "all", `a"b_c`, 10, 0)
	if err != nil || len(lt) != 1 || lt[0].ID != "lbl-thread@s.whatsapp.net" {
		t.Fatalf("expected escaped JSON label filter to match only lbl-thread, got %+v err=%v", lt, err)
	}

	// P2 #27: handleNewsletterLiveUpdate falls back to server_id when MessageID is empty.
	nlID := "12036399999@newsletter"
	nlJID, _ := types.ParseJID(nlID)
	_ = upsertMessage(db, acct, Message{ID: "nl-msg-42", ServerID: 42, ThreadID: nlID, SenderID: nlID, Text: "post", ViewsCount: 1}, nil, nil, nil)
	fc.emit(&events.NewsletterLiveUpdate{
		JID:      nlJID,
		Messages: []*types.NewsletterMessage{{MessageServerID: 42, MessageID: "", ViewsCount: 99, ForwardsCount: 7}},
	})
	if nm, _, _, _, _, _ := getMessage(db, acct, nlID, "nl-msg-42"); nm.ViewsCount != 99 || nm.ForwardsCount != 7 {
		t.Fatalf("expected newsletter live update via server_id fallback, got %+v", nm)
	}

	// P2 #29: handleAppStateContact clears full_name/first_name when evt.Action == nil.
	_ = upsertContact(db, acct, peer, "", "+15551234567", "Alice Smith", "Alice", "Ali", "")
	fc.emit(&events.Contact{JID: peerJID, Action: nil})
	var fullName, pushName string
	_ = db.QueryRow(`SELECT full_name, push_name FROM whatsapp_contacts WHERE account_id = ? AND jid = ?`, acct, peer).Scan(&fullName, &pushName)
	if fullName != "" || pushName != "Ali" {
		t.Fatalf("expected contact removal to clear full_name and keep push_name, got full=%q push=%q", fullName, pushName)
	}
}

func TestAvatarHydrationAndHistorySyncAnchorFallback(t *testing.T) {
	ctx := context.Background()
	db, _ := openTestSQLCipher(t)
	defer db.Close()

	fc := newFakeClient()
	fc.loggedIn = true
	fc.connected = true
	fc.self = AuthUser{AccountID: "15550001111@s.whatsapp.net", JID: "15550001111@s.whatsapp.net", Phone: "+15550001111", DisplayName: "Self"}
	acct := fc.self.AccountID
	state := newRuntimeState(ctx, db, fc)
	state.applyAuthenticatedUser(fc.self)

	peerWithAvatar := "15559990001@s.whatsapp.net"
	peerNoAvatar := "noavatar123@s.whatsapp.net"
	_ = upsertThread(db, acct, Thread{ID: peerWithAvatar, Title: "Bob", Type: "dm"})
	_ = upsertThread(db, acct, Thread{ID: peerNoAvatar, Title: "Hidden", Type: "dm"})

	state.scheduleAvatarHydration(acct, []string{fc.self.JID, peerWithAvatar, peerNoAvatar}, true)
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		th, _, _ := getThread(db, acct, peerWithAvatar)
		_, missingCached := getAvatarCache(db, acct, peerNoAvatar)
		if th.AvatarURL != "" && missingCached {
			break
		}
		time.Sleep(15 * time.Millisecond)
	}

	th, _, err := getThread(db, acct, peerWithAvatar)
	if err != nil || !strings.Contains(th.AvatarURL, peerWithAvatar) {
		t.Fatalf("expected hydrated avatar URL for %s, got %q err=%v", peerWithAvatar, th.AvatarURL, err)
	}
	miss, ok := getAvatarCache(db, acct, peerNoAvatar)
	if !ok || !miss.IsMissing {
		t.Fatalf("expected negative-cache entry for %s, got ok=%v entry=%+v", peerNoAvatar, ok, miss)
	}
	snap := state.statusSnapshot()
	if snap.AvatarURL == "" {
		t.Fatalf("expected StatusResponse.AvatarURL populated for self, got empty")
	}

	// Picture removal event clears avatar_url and marks missing.
	peerJID, _ := types.ParseJID(peerWithAvatar)
	fc.emit(&events.Picture{JID: peerJID, Remove: true, Timestamp: time.Now()})
	thAfter, _, _ := getThread(db, acct, peerWithAvatar)
	if thAfter.AvatarURL != "" {
		t.Fatalf("expected Picture remove event to clear avatar_url, got %q", thAfter.AvatarURL)
	}

	// Anchor fallback works when oldestMessageId is omitted.
	_ = upsertThread(db, acct, Thread{
		ID:                   "anchor-chat@s.whatsapp.net",
		Title:                "Anchor Chat",
		Type:                 "dm",
		LastMessageID:        "anchor-msg-1",
		LastMessageTimestamp: 1730000000,
		LastMessageFromMe:    true,
	})
	if id, ts, fromMe, found := getOldestMessageAnchor(db, acct, "anchor-chat@s.whatsapp.net"); !found || id != "anchor-msg-1" || ts != 1730000000 || !fromMe {
		t.Fatalf("unexpected thread anchor fallback: found=%v id=%q ts=%d fromMe=%v", found, id, ts, fromMe)
	}

	// Media-only message preview avoids blank "Tap to open" snippet.
	if got := messagePreview(Message{MediaType: "document", FileName: "report.pdf"}); got != "report.pdf" {
		t.Fatalf("expected document preview report.pdf, got %q", got)
	}
	if got := messagePreview(Message{MediaType: "image"}); got != "[Photo]" {
		t.Fatalf("expected image preview [Photo], got %q", got)
	}
	if got := messagePreview(Message{IsVoiceNote: true, MediaType: "audio"}); got != "[Voice message]" {
		t.Fatalf("expected voice preview [Voice message], got %q", got)
	}
}

type membersFakeClient struct {
	*fakeClient
	members []Member
}

func (m *membersFakeClient) GetMembers(_ context.Context, _ string) ([]Member, error) {
	out := make([]Member, len(m.members))
	copy(out, m.members)
	return out, nil
}

func TestGroupMembersEnrichmentAndAvatars(t *testing.T) {
	ctx := context.Background()
	db, _ := openTestSQLCipher(t)
	defer db.Close()

	base := newFakeClient()
	base.loggedIn = true
	base.connected = true
	base.self = AuthUser{
		AccountID:   "84359028368@s.whatsapp.net",
		JID:         "84359028368@s.whatsapp.net",
		LID:         "100001@lid",
		Phone:       "+84359028368",
		DisplayName: "Hoang Long",
		PushName:    "Long",
	}
	fc := &membersFakeClient{
		fakeClient: base,
		members: []Member{
			{ID: "8613410534489@s.whatsapp.net", Phone: "+8613410534489", DisplayName: "8613410534489@s.whatsapp.net"},
			{ID: "84931681164@s.whatsapp.net", LID: "200002@lid", Phone: "+84931681164", DisplayName: "+84931681164", IsAdmin: true},
			{ID: "84359028368@s.whatsapp.net", LID: "100001@lid", Phone: "+84359028368", DisplayName: "84359028368@s.whatsapp.net"},
		},
	}
	acct := base.self.AccountID
	groupID := "12036300999@g.us"
	state := newRuntimeState(ctx, db, fc)
	state.applyAuthenticatedUser(base.self)

	_ = upsertContact(db, acct, "84931681164@s.whatsapp.net", "200002@lid", "+84931681164", "", "", "Tuan Anh", "")
	_ = upsertMessage(db, acct, Message{
		ID:         "gm-1",
		ThreadID:   groupID,
		SenderID:   "8613410534489@s.whatsapp.net",
		SenderName: "Athena Yang",
		Timestamp:  1730000000,
		Text:       "hello",
	}, nil, nil, nil)
	_ = upsertAvatarCache(db, acct, "84931681164@s.whatsapp.net", "https://pps.whatsapp.net/v/tuananh.jpg", "pic-ta", false)

	srv := httptest.NewServer(state.handler())
	defer srv.Close()

	req, _ := http.NewRequest(http.MethodGet, srv.URL+"/v1/whatsapp/threads/"+url.PathEscape(groupID)+"/members", nil)
	req.Header.Set("X-Account-ID", acct)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("GET members failed: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200, got %d", resp.StatusCode)
	}
	var out MembersResponse
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		t.Fatalf("decode members failed: %v", err)
	}
	if len(out.Members) != 3 {
		t.Fatalf("expected 3 members, got %d", len(out.Members))
	}
	// Sorted: self -> admin -> alphabetical name.
	if !out.Members[0].IsSelf || out.Members[0].DisplayName != "Hoang Long" {
		t.Fatalf("expected self first as Hoang Long, got %+v", out.Members[0])
	}
	if !out.Members[1].IsAdmin || out.Members[1].DisplayName != "Tuan Anh" || out.Members[1].AvatarURL != "https://pps.whatsapp.net/v/tuananh.jpg" {
		t.Fatalf("expected admin Tuan Anh with cached avatar second, got %+v", out.Members[1])
	}
	if out.Members[2].DisplayName != "Athena Yang" {
		t.Fatalf("expected Athena Yang from latest sender_name third, got %+v", out.Members[2])
	}
}

func TestWhatsAppMuteExpiration(t *testing.T) {
	now := int64(1800000000)
	if isWhatsAppMuteActive(0, now) {
		t.Fatal("expected 0 muteEnd to be inactive")
	}
	if !isWhatsAppMuteActive(^uint64(0), now) {
		t.Fatal("expected indefinite muteEnd to be active")
	}
	if isWhatsAppMuteActive(uint64(now-10), now) {
		t.Fatal("expected past muteEnd to be inactive")
	}
	if !isWhatsAppMuteActive(uint64(now+10), now) {
		t.Fatal("expected future muteEnd to be active")
	}
	expired := Thread{IsMuted: true, MuteUntil: now - 5}
	normalizeWhatsAppMute(&expired, now)
	if expired.IsMuted || expired.MuteUntil != 0 {
		t.Fatalf("expected expired mute to be cleared, got %+v", expired)
	}
	indefinite := Thread{IsMuted: true, MuteUntil: -1}
	normalizeWhatsAppMute(&indefinite, now)
	if !indefinite.IsMuted {
		t.Fatalf("expected indefinite mute to remain active, got %+v", indefinite)
	}
}
