package telegram

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/binary"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf16"

	"go.mau.fi/mautrix-telegram/pkg/gotd/telegram"
	"go.mau.fi/mautrix-telegram/pkg/gotd/telegram/auth"
	"go.mau.fi/mautrix-telegram/pkg/gotd/telegram/auth/qrlogin"
	"go.mau.fi/mautrix-telegram/pkg/gotd/telegram/downloader"
	"go.mau.fi/mautrix-telegram/pkg/gotd/telegram/uploader"
	"go.mau.fi/mautrix-telegram/pkg/gotd/tg"
	"go.mau.fi/mautrix-telegram/pkg/gotd/tgerr"
)

type gotdClient struct {
	mu            sync.Mutex
	apiID         int
	apiHash       string
	storage       *dbSessionStorage
	onPeer        func(storedPeer)
	onUpdate      func(*Message)
	onStateChange func(connected bool, err error)

	client *telegram.Client
	api    *tg.Client
	cancel context.CancelFunc
	done   chan struct{}
	ready  chan struct{}
	runErr error

	peers      map[string]tg.InputPeerClass
	users      map[int64]*tg.User
	chats      map[int64]*tg.Chat
	channels   map[int64]*tg.Channel
	selfID     int64
	qrURL      string
	qrExpires  int64
	dl         *downloader.Downloader
	avatarSem  chan struct{}
}

const (
	maxMediaDownloadBytes  int64 = 50 * 1024 * 1024
	maxAvatarDownloadBytes int64 = 2 * 1024 * 1024
)

func newGotdClient(apiID int, apiHash string, storage *dbSessionStorage) *gotdClient {
	return &gotdClient{
		apiID:     apiID,
		apiHash:   apiHash,
		storage:   storage,
		peers:     make(map[string]tg.InputPeerClass),
		users:     make(map[int64]*tg.User),
		chats:     make(map[int64]*tg.Chat),
		channels:  make(map[int64]*tg.Channel),
		dl:        downloader.NewDownloader(),
		avatarSem: make(chan struct{}, 4),
	}
}

func (c *gotdClient) HasCredentials() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.apiID > 0 && c.apiHash != ""
}

func (c *gotdClient) Configure(apiID int, apiHash string) error {
	c.mu.Lock()
	changed := c.apiID != apiID || c.apiHash != apiHash
	c.apiID = apiID
	c.apiHash = apiHash
	if changed {
		c.qrURL = ""
		c.qrExpires = 0
		c.selfID = 0
		c.peers = make(map[string]tg.InputPeerClass)
	}
	c.mu.Unlock()
	if changed {
		_ = c.Close()
	}
	return nil
}

func (c *gotdClient) newUpdateDispatcher() tg.UpdateDispatcher {
	d := tg.NewUpdateDispatcher()
	d.OnNewMessage(func(_ context.Context, e tg.Entities, u *tg.UpdateNewMessage) error {
		c.cacheEntityMaps(e)
		if tm, ok := u.Message.(*tg.Message); ok {
			msg := c.mapMessage(peerIDToThreadID(tm.PeerID), tm)
			c.emitUpdate(&msg)
		} else {
			c.emitUpdate(nil)
		}
		return nil
	})
	d.OnNewChannelMessage(func(_ context.Context, e tg.Entities, u *tg.UpdateNewChannelMessage) error {
		c.cacheEntityMaps(e)
		if tm, ok := u.Message.(*tg.Message); ok {
			msg := c.mapMessage(peerIDToThreadID(tm.PeerID), tm)
			c.emitUpdate(&msg)
		} else {
			c.emitUpdate(nil)
		}
		return nil
	})
	d.OnEditMessage(func(_ context.Context, e tg.Entities, u *tg.UpdateEditMessage) error {
		c.cacheEntityMaps(e)
		if tm, ok := u.Message.(*tg.Message); ok {
			msg := c.mapMessage(peerIDToThreadID(tm.PeerID), tm)
			c.emitUpdate(&msg)
		} else {
			c.emitUpdate(nil)
		}
		return nil
	})
	d.OnEditChannelMessage(func(_ context.Context, e tg.Entities, u *tg.UpdateEditChannelMessage) error {
		c.cacheEntityMaps(e)
		if tm, ok := u.Message.(*tg.Message); ok {
			msg := c.mapMessage(peerIDToThreadID(tm.PeerID), tm)
			c.emitUpdate(&msg)
		} else {
			c.emitUpdate(nil)
		}
		return nil
	})
	d.OnDeleteMessages(func(_ context.Context, _ tg.Entities, _ *tg.UpdateDeleteMessages) error {
		c.emitUpdate(nil)
		return nil
	})
	d.OnDeleteChannelMessages(func(_ context.Context, _ tg.Entities, _ *tg.UpdateDeleteChannelMessages) error {
		c.emitUpdate(nil)
		return nil
	})
	d.OnMessageReactions(func(_ context.Context, _ tg.Entities, _ *tg.UpdateMessageReactions) error {
		c.emitUpdate(nil)
		return nil
	})
	d.OnReadHistoryInbox(func(_ context.Context, _ tg.Entities, _ *tg.UpdateReadHistoryInbox) error {
		c.emitUpdate(nil)
		return nil
	})
	d.OnReadHistoryOutbox(func(_ context.Context, _ tg.Entities, _ *tg.UpdateReadHistoryOutbox) error {
		c.emitUpdate(nil)
		return nil
	})
	d.OnUserTyping(func(_ context.Context, _ tg.Entities, _ *tg.UpdateUserTyping) error {
		c.emitUpdate(nil)
		return nil
	})
	return d
}

func (c *gotdClient) cacheEntityMaps(e tg.Entities) {
	for _, u := range e.Users {
		c.cacheUser(u)
	}
	for _, ch := range e.Chats {
		c.cacheChat(ch)
	}
	for _, ch := range e.Channels {
		c.cacheChannel(ch)
	}
}

func (c *gotdClient) emitUpdate(msg *Message) {
	c.mu.Lock()
	cb := c.onUpdate
	c.mu.Unlock()
	if cb != nil {
		cb(msg)
	}
}

func (c *gotdClient) emitState(connected bool, err error) {
	c.mu.Lock()
	cb := c.onStateChange
	c.mu.Unlock()
	if cb != nil {
		cb(connected, err)
	}
}

func (c *gotdClient) ensureStarted(ctx context.Context) (*tg.Client, int, string, error) {
	c.mu.Lock()
	apiID, apiHash := c.apiID, c.apiHash
	if apiID <= 0 || apiHash == "" {
		c.mu.Unlock()
		return nil, 0, "", ErrNoAPICredentials
	}
	if c.api != nil {
		api := c.api
		c.mu.Unlock()
		return api, apiID, apiHash, nil
	}
	var ready chan struct{}
	if c.client != nil && c.ready != nil {
		ready = c.ready
		c.mu.Unlock()
	} else {
		runCtx, cancel := context.WithCancel(context.Background())
		ready = make(chan struct{})
		done := make(chan struct{})
		tc := telegram.NewClient(apiID, apiHash, telegram.Options{
			SessionStorage: c.storage,
			UpdateHandler:  c.newUpdateDispatcher(),
		})
		c.client = tc
		c.cancel = cancel
		c.ready = ready
		c.done = done
		c.runErr = nil
		c.mu.Unlock()

		go func() {
			defer close(done)
			err := tc.Run(runCtx, func(inner context.Context) error {
				c.mu.Lock()
				c.api = tc.API()
				c.mu.Unlock()
				c.emitState(true, nil)
				select {
				case <-ready:
				default:
					close(ready)
				}
				<-inner.Done()
				return nil
			})
			c.mu.Lock()
			if err != nil {
				c.runErr = err
			}
			c.api = nil
			c.client = nil
			c.mu.Unlock()
			c.emitState(false, err)
			select {
			case <-ready:
			default:
				close(ready)
			}
		}()
	}

	select {
	case <-ready:
	case <-ctx.Done():
		return nil, 0, "", ctx.Err()
	}

	c.mu.Lock()
	defer c.mu.Unlock()
	if c.api == nil {
		if c.runErr != nil {
			return nil, 0, "", c.runErr
		}
		return nil, 0, "", ErrNotAuthenticated
	}
	return c.api, apiID, apiHash, nil
}

func (c *gotdClient) Close() error {
	c.mu.Lock()
	cancel := c.cancel
	done := c.done
	c.cancel = nil
	c.done = nil
	c.ready = nil
	c.api = nil
	c.client = nil
	c.peers = make(map[string]tg.InputPeerClass)
	c.users = make(map[int64]*tg.User)
	c.chats = make(map[int64]*tg.Chat)
	c.channels = make(map[int64]*tg.Channel)
	c.selfID = 0
	c.qrURL = ""
	c.qrExpires = 0
	c.mu.Unlock()
	if cancel != nil {
		cancel()
	}
	if done != nil {
		<-done
	}
	return nil
}

func (c *gotdClient) SendCode(ctx context.Context, phone string) (string, error) {
	api, apiID, apiHash, err := c.ensureStarted(ctx)
	if err != nil {
		return "", err
	}
	authClient := auth.NewClient(api, rand.Reader, apiID, apiHash)
	sent, err := authClient.SendCode(ctx, phone, auth.SendCodeOptions{})
	if err != nil {
		return "", err
	}
	sc, ok := sent.(*tg.AuthSentCode)
	if !ok {
		return "", fmt.Errorf("unexpected auth.SentCode type %T", sent)
	}
	return sc.PhoneCodeHash, nil
}

func (c *gotdClient) SignIn(ctx context.Context, phone, code, phoneCodeHash string) (AuthUser, error) {
	api, apiID, apiHash, err := c.ensureStarted(ctx)
	if err != nil {
		return AuthUser{}, err
	}
	authClient := auth.NewClient(api, rand.Reader, apiID, apiHash)
	res, err := authClient.SignIn(ctx, phone, code, phoneCodeHash)
	if err != nil {
		if tgerr.Is(err, "SESSION_PASSWORD_NEEDED") {
			return AuthUser{}, ErrPasswordRequired
		}
		return AuthUser{}, err
	}
	return c.authUserFromAuth(res), nil
}

func (c *gotdClient) CheckPassword(ctx context.Context, password string) (AuthUser, error) {
	api, apiID, apiHash, err := c.ensureStarted(ctx)
	if err != nil {
		return AuthUser{}, err
	}
	authClient := auth.NewClient(api, rand.Reader, apiID, apiHash)
	res, err := authClient.Password(ctx, password)
	if err != nil {
		return AuthUser{}, err
	}
	return c.authUserFromAuth(res), nil
}

func (c *gotdClient) StartQRLogin(ctx context.Context) (string, int64, error) {
	api, apiID, apiHash, err := c.ensureStarted(ctx)
	if err != nil {
		return "", 0, err
	}
	q := qrlogin.NewQR(api, apiID, apiHash, qrlogin.Options{})
	tok, err := q.Export(ctx)
	if err != nil {
		return "", 0, err
	}
	c.mu.Lock()
	c.qrURL = tok.URL()
	c.qrExpires = tok.Expires().Unix()
	c.mu.Unlock()
	return tok.URL(), tok.Expires().Unix(), nil
}

func (c *gotdClient) PollQRLogin(ctx context.Context) (string, *AuthUser, string, int64, error) {
	api, apiID, apiHash, err := c.ensureStarted(ctx)
	if err != nil {
		return "", nil, "", 0, err
	}
	res, err := api.AuthExportLoginToken(ctx, &tg.AuthExportLoginTokenRequest{
		APIID:   apiID,
		APIHash: apiHash,
	})
	if err != nil {
		if tgerr.Is(err, "SESSION_PASSWORD_NEEDED") {
			return "awaiting_password", nil, "", 0, ErrPasswordRequired
		}
		return "", nil, "", 0, err
	}
	switch t := res.(type) {
	case *tg.AuthLoginTokenSuccess:
		if a, ok := t.Authorization.(*tg.AuthAuthorization); ok {
			u := c.authUserFromAuth(a)
			return "connected", &u, "", 0, nil
		}
		u, err := c.GetSelf(ctx)
		if err != nil {
			return "", nil, "", 0, err
		}
		return "connected", &u, "", 0, nil
	case *tg.AuthLoginToken:
		tok := qrlogin.NewToken(t.Token, t.Expires)
		c.mu.Lock()
		c.qrURL = tok.URL()
		c.qrExpires = tok.Expires().Unix()
		c.mu.Unlock()
		return "awaiting_qr", nil, tok.URL(), tok.Expires().Unix(), nil
	case *tg.AuthLoginTokenMigrateTo:
		c.mu.Lock()
		tc := c.client
		c.mu.Unlock()
		if tc == nil {
			return "", nil, "", 0, ErrNotAuthenticated
		}
		if err := tc.MigrateTo(ctx, t.DCID); err != nil {
			return "", nil, "", 0, err
		}
		imported, err := api.AuthImportLoginToken(ctx, t.Token)
		if err != nil {
			if tgerr.Is(err, "SESSION_PASSWORD_NEEDED") {
				return "awaiting_password", nil, "", 0, ErrPasswordRequired
			}
			return "", nil, "", 0, err
		}
		if succ, ok := imported.(*tg.AuthLoginTokenSuccess); ok {
			if a, ok := succ.Authorization.(*tg.AuthAuthorization); ok {
				u := c.authUserFromAuth(a)
				return "connected", &u, "", 0, nil
			}
			u, err := c.GetSelf(ctx)
			if err != nil {
				return "", nil, "", 0, err
			}
			return "connected", &u, "", 0, nil
		}
		c.mu.Lock()
		u, exp := c.qrURL, c.qrExpires
		c.mu.Unlock()
		return "awaiting_qr", nil, u, exp, nil
	default:
		c.mu.Lock()
		u, exp := c.qrURL, c.qrExpires
		c.mu.Unlock()
		return "awaiting_qr", nil, u, exp, nil
	}
}

func (c *gotdClient) CancelAuth() {
	c.mu.Lock()
	c.qrURL = ""
	c.qrExpires = 0
	c.mu.Unlock()
}

func (c *gotdClient) LogOut(ctx context.Context) error {
	c.mu.Lock()
	api := c.api
	c.mu.Unlock()
	if api != nil {
		_, _ = api.AuthLogOut(ctx)
	}
	return c.Close()
}

func (c *gotdClient) GetSelf(ctx context.Context) (AuthUser, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return AuthUser{}, err
	}
	res, err := api.UsersGetUsers(ctx, []tg.InputUserClass{&tg.InputUserSelf{}})
	if err != nil {
		return AuthUser{}, err
	}
	if len(res) == 0 {
		return AuthUser{}, ErrNotAuthenticated
	}
	u, ok := res[0].(*tg.User)
	if !ok {
		return AuthUser{}, ErrNotAuthenticated
	}
	c.cacheUser(u)
	c.mu.Lock()
	c.selfID = u.ID
	c.mu.Unlock()
	return userToAuthUser(u), nil
}

func (c *gotdClient) authUserFromAuth(res *tg.AuthAuthorization) AuthUser {
	if res == nil {
		return AuthUser{}
	}
	if u, ok := res.User.(*tg.User); ok {
		c.cacheUser(u)
		c.mu.Lock()
		c.selfID = u.ID
		c.mu.Unlock()
		return userToAuthUser(u)
	}
	return AuthUser{}
}

func avatarURLForUser(u *tg.User) string {
	if u == nil {
		return ""
	}
	if p, ok := u.Photo.(*tg.UserProfilePhoto); ok && p.PhotoID != 0 {
		return fmt.Sprintf("/v1/telegram/avatars/%d?v=%d", u.ID, p.PhotoID)
	}
	return ""
}

func avatarURLForChat(id int64, isChannel bool, photo tg.ChatPhotoClass) string {
	if p, ok := photo.(*tg.ChatPhoto); ok && p.PhotoID != 0 {
		peerID := strconv.FormatInt(-id, 10)
		if isChannel {
			peerID = fmt.Sprintf("-100%d", id)
		}
		return fmt.Sprintf("/v1/telegram/avatars/%s?v=%d", peerID, p.PhotoID)
	}
	return ""
}

func userToAuthUser(u *tg.User) AuthUser {
	name := strings.TrimSpace(u.FirstName + " " + u.LastName)
	if name == "" {
		name = u.Username
	}
	return AuthUser{
		AccountID:   strconv.FormatInt(u.ID, 10),
		Username:    u.Username,
		DisplayName: name,
		Phone:       u.Phone,
		AvatarURL:   avatarURLForUser(u),
		IsPremium:   u.Premium,
	}
}

func (c *gotdClient) hydratePeers(peers []storedPeer) {
	c.mu.Lock()
	defer c.mu.Unlock()
	for _, p := range peers {
		switch p.PeerType {
		case "user":
			c.peers[p.ThreadID] = &tg.InputPeerUser{UserID: p.PeerID, AccessHash: p.AccessHash}
		case "chat":
			c.peers[p.ThreadID] = &tg.InputPeerChat{ChatID: p.PeerID}
		case "channel":
			c.peers[p.ThreadID] = &tg.InputPeerChannel{ChannelID: p.PeerID, AccessHash: p.AccessHash}
		}
	}
}

func (c *gotdClient) cacheUser(u *tg.User) {
	if u == nil {
		return
	}
	id := strconv.FormatInt(u.ID, 10)
	c.mu.Lock()
	c.users[u.ID] = u
	c.peers[id] = &tg.InputPeerUser{UserID: u.ID, AccessHash: u.AccessHash}
	cb := c.onPeer
	c.mu.Unlock()
	if cb != nil {
		cb(storedPeer{ThreadID: id, PeerType: "user", PeerID: u.ID, AccessHash: u.AccessHash})
	}
}

func (c *gotdClient) cacheChat(ch *tg.Chat) {
	if ch == nil {
		return
	}
	id := strconv.FormatInt(-ch.ID, 10)
	c.mu.Lock()
	c.chats[ch.ID] = ch
	c.peers[id] = &tg.InputPeerChat{ChatID: ch.ID}
	cb := c.onPeer
	c.mu.Unlock()
	if cb != nil {
		cb(storedPeer{ThreadID: id, PeerType: "chat", PeerID: ch.ID})
	}
}

func (c *gotdClient) cacheChannel(ch *tg.Channel) {
	if ch == nil {
		return
	}
	id := fmt.Sprintf("-100%d", ch.ID)
	c.mu.Lock()
	c.channels[ch.ID] = ch
	c.peers[id] = &tg.InputPeerChannel{ChannelID: ch.ID, AccessHash: ch.AccessHash}
	cb := c.onPeer
	c.mu.Unlock()
	if cb != nil {
		cb(storedPeer{ThreadID: id, PeerType: "channel", PeerID: ch.ID, AccessHash: ch.AccessHash})
	}
}

func (c *gotdClient) cacheEntities(users []tg.UserClass, chats []tg.ChatClass) {
	for _, uc := range users {
		if u, ok := uc.(*tg.User); ok {
			c.cacheUser(u)
		}
	}
	for _, cc := range chats {
		switch ch := cc.(type) {
		case *tg.Chat:
			c.cacheChat(ch)
		case *tg.Channel:
			c.cacheChannel(ch)
		}
	}
}

func (c *gotdClient) resolvePeer(threadID string) (tg.InputPeerClass, error) {
	if threadID == "saved" || threadID == "me" {
		return &tg.InputPeerSelf{}, nil
	}
	c.mu.Lock()
	p, ok := c.peers[threadID]
	c.mu.Unlock()
	if ok {
		return p, nil
	}
	if id, err := strconv.ParseInt(threadID, 10, 64); err == nil {
		if id > 0 {
			return &tg.InputPeerUser{UserID: id}, nil
		}
		if strings.HasPrefix(threadID, "-100") {
			raw, _ := strconv.ParseInt(strings.TrimPrefix(threadID, "-100"), 10, 64)
			return &tg.InputPeerChannel{ChannelID: raw}, nil
		}
		return &tg.InputPeerChat{ChatID: -id}, nil
	}
	return nil, ErrNotFound
}

func (c *gotdClient) GetInbox(ctx context.Context, folderID int, limit int, cursor string) (InboxResponse, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return InboxResponse{}, err
	}
	req := &tg.MessagesGetDialogsRequest{
		OffsetPeer: &tg.InputPeerEmpty{},
		Limit:      limit,
	}
	if folderID == 0 || folderID == 1 {
		req.FolderID = folderID
	}
	if cursor != "" {
		parts := strings.Split(cursor, ":")
		if len(parts) == 3 {
			if od, err := strconv.Atoi(parts[0]); err == nil {
				req.OffsetDate = od
			}
			if oid, err := strconv.Atoi(parts[1]); err == nil {
				req.OffsetID = oid
			}
			if peer, err := c.resolvePeer(parts[2]); err == nil {
				req.OffsetPeer = peer
			}
		}
	}
	res, err := api.MessagesGetDialogs(ctx, req)
	if err != nil {
		return InboxResponse{}, err
	}
	var dialogs []tg.DialogClass
	var msgs []tg.MessageClass
	var users []tg.UserClass
	var chats []tg.ChatClass
	switch d := res.(type) {
	case *tg.MessagesDialogs:
		dialogs, msgs, users, chats = d.Dialogs, d.Messages, d.Users, d.Chats
	case *tg.MessagesDialogsSlice:
		dialogs, msgs, users, chats = d.Dialogs, d.Messages, d.Users, d.Chats
	}
	c.cacheEntities(users, chats)

	msgByID := make(map[int]*tg.Message, len(msgs))
	for _, mc := range msgs {
		if m, ok := mc.(*tg.Message); ok {
			msgByID[m.ID] = m
		}
	}

	threads := make([]Thread, 0, len(dialogs))
	var nextCursor string
	var lastTopID int
	for _, dc := range dialogs {
		d, ok := dc.(*tg.Dialog)
		if !ok {
			continue
		}
		t := c.mapDialog(d, msgByID[d.TopMessage])
		threads = append(threads, t)
		lastTopID = d.TopMessage
	}
	if len(dialogs) >= limit && len(threads) > 0 {
		last := threads[len(threads)-1]
		nextCursor = fmt.Sprintf("%d:%d:%s", last.LastMessageTimestamp, lastTopID, last.ID)
	}
	var folders []Folder
	if cursor == "" || folderID >= 2 {
		folders, _ = c.GetFolders(ctx)
	}
	if folderID >= 2 {
		var target *Folder
		for i := range folders {
			if folders[i].ID == folderID {
				target = &folders[i]
				break
			}
		}
		if target != nil {
			filtered := make([]Thread, 0, len(threads))
			for _, t := range threads {
				if threadMatchesFolder(t, *target) {
					t.FolderIDs = append(t.FolderIDs, folderID)
					filtered = append(filtered, t)
				}
			}
			threads = filtered
		}
	}
	return InboxResponse{
		Threads:    threads,
		Folders:    folders,
		HasMore:    len(dialogs) >= limit,
		NextCursor: nextCursor,
	}, nil
}

func threadMatchesFolder(t Thread, f Folder) bool {
	if f.ExcludeMuted && t.IsMuted {
		return false
	}
	if f.ExcludeArchived && t.IsArchived {
		return false
	}
	for _, id := range f.PinnedThreadIDs {
		if id == t.ID {
			return true
		}
	}
	if f.IncludeContacts && t.Type == "dm" {
		return true
	}
	if f.IncludeGroups && (t.Type == "group" || t.Type == "supergroup") {
		return true
	}
	if f.IncludeChannels && t.Type == "channel" {
		return true
	}
	return !f.IncludeContacts && !f.IncludeGroups && !f.IncludeChannels && !f.IncludeBots
}

func isMutedNow(muteUntil int, nowUnix int64) bool {
	return muteUntil > 0 && int64(muteUntil) > nowUnix
}

func (c *gotdClient) mapDialog(d *tg.Dialog, top *tg.Message) Thread {
	var t Thread
	t.IsPinned = d.Pinned
	t.IsArchived = d.FolderID == 1
	t.UnreadCount = d.UnreadCount
	t.AutoDeleteSeconds = d.TTLPeriod
	t.IsMuted = isMutedNow(d.NotifySettings.MuteUntil, time.Now().Unix())
	if top != nil {
		t.LastMessagePreview = top.Message
		t.LastMessageTimestamp = int64(top.Date)
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	switch p := d.Peer.(type) {
	case *tg.PeerUser:
		t.ID = strconv.FormatInt(p.UserID, 10)
		t.Type = "dm"
		if p.UserID == c.selfID {
			t.Type = "saved"
			t.Title = "Saved Messages"
		}
		if u, ok := c.users[p.UserID]; ok {
			if t.Title == "" {
				t.Title = strings.TrimSpace(u.FirstName + " " + u.LastName)
			}
			t.Username = u.Username
			t.IsVerified = u.Verified
			if t.Type != "saved" {
				t.AvatarURL = avatarURLForUser(u)
			}
		}
	case *tg.PeerChat:
		t.ID = strconv.FormatInt(-p.ChatID, 10)
		t.Type = "group"
		if ch, ok := c.chats[p.ChatID]; ok {
			t.Title = ch.Title
			t.MemberCount = ch.ParticipantsCount
			t.AvatarURL = avatarURLForChat(ch.ID, false, ch.Photo)
		}
	case *tg.PeerChannel:
		t.ID = fmt.Sprintf("-100%d", p.ChannelID)
		if ch, ok := c.channels[p.ChannelID]; ok {
			t.Title = ch.Title
			t.Username = ch.Username
			t.IsVerified = ch.Verified
			t.IsForum = ch.Forum
			t.IsBroadcast = ch.Broadcast
			t.MemberCount = ch.ParticipantsCount
			t.AvatarURL = avatarURLForChat(ch.ID, true, ch.Photo)
			if ch.Broadcast {
				t.Type = "channel"
			} else {
				t.Type = "supergroup"
			}
		} else {
			t.Type = "supergroup"
		}
	}
	if t.Title == "" {
		t.Title = t.ID
	}
	return t
}

func peerIDToThreadID(peer tg.PeerClass) string {
	switch p := peer.(type) {
	case *tg.PeerUser:
		return strconv.FormatInt(p.UserID, 10)
	case *tg.PeerChat:
		return strconv.FormatInt(-p.ChatID, 10)
	case *tg.PeerChannel:
		return fmt.Sprintf("-100%d", p.ChannelID)
	default:
		return ""
	}
}

func (c *gotdClient) Search(ctx context.Context, query string, limit int) (SearchResponse, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return SearchResponse{}, err
	}
	res, err := api.MessagesSearchGlobal(ctx, &tg.MessagesSearchGlobalRequest{
		Q:          query,
		Filter:     &tg.InputMessagesFilterEmpty{},
		OffsetPeer: &tg.InputPeerEmpty{},
		Limit:      limit,
	})
	if err != nil {
		return SearchResponse{}, err
	}
	msgs, users, chats := extractMessagesSlice(res)
	c.cacheEntities(users, chats)
	out := make([]Message, 0, len(msgs))
	for _, m := range msgs {
		if tm, ok := m.(*tg.Message); ok {
			out = append(out, c.mapMessage(peerIDToThreadID(tm.PeerID), tm))
		}
	}
	var threads []Thread
	if found, err := api.ContactsSearch(ctx, &tg.ContactsSearchRequest{Q: query, Limit: limit}); err == nil {
		c.cacheEntities(found.Users, found.Chats)
		for _, pc := range found.Results {
			tid := peerIDToThreadID(pc)
			switch p := pc.(type) {
			case *tg.PeerUser:
				c.mu.Lock()
				u := c.users[p.UserID]
				c.mu.Unlock()
				if u != nil {
					threads = append(threads, Thread{
						ID:         tid,
						Title:      strings.TrimSpace(u.FirstName + " " + u.LastName),
						Type:       "dm",
						Username:   u.Username,
						AvatarURL:  avatarURLForUser(u),
						IsVerified: u.Verified,
					})
				}
			case *tg.PeerChannel:
				c.mu.Lock()
				ch := c.channels[p.ChannelID]
				c.mu.Unlock()
				if ch != nil {
					tt := "supergroup"
					if ch.Broadcast {
						tt = "channel"
					}
					threads = append(threads, Thread{
						ID:          tid,
						Title:       ch.Title,
						Type:        tt,
						Username:    ch.Username,
						AvatarURL:   avatarURLForChat(ch.ID, true, ch.Photo),
						IsVerified:  ch.Verified,
						IsForum:     ch.Forum,
						IsBroadcast: ch.Broadcast,
						MemberCount: ch.ParticipantsCount,
					})
				}
			}
		}
	}
	if threads == nil {
		threads = []Thread{}
	}
	return SearchResponse{Threads: threads, Messages: out}, nil
}

func (c *gotdClient) ResolveUsername(ctx context.Context, username string) (Thread, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return Thread{}, err
	}
	res, err := api.ContactsResolveUsername(ctx, &tg.ContactsResolveUsernameRequest{Username: username})
	if err != nil {
		return Thread{}, err
	}
	c.cacheEntities(res.Users, res.Chats)
	switch p := res.Peer.(type) {
	case *tg.PeerUser:
		c.mu.Lock()
		u := c.users[p.UserID]
		c.mu.Unlock()
		name := username
		var verified bool
		var avatarURL string
		if u != nil {
			name = strings.TrimSpace(u.FirstName + " " + u.LastName)
			verified = u.Verified
			avatarURL = avatarURLForUser(u)
		}
		return Thread{ID: strconv.FormatInt(p.UserID, 10), Title: name, Type: "dm", Username: username, AvatarURL: avatarURL, IsVerified: verified}, nil
	case *tg.PeerChat:
		c.mu.Lock()
		ch := c.chats[p.ChatID]
		c.mu.Unlock()
		t := Thread{ID: strconv.FormatInt(-p.ChatID, 10), Title: username, Type: "group", Username: username}
		if ch != nil {
			t.Title = ch.Title
			t.MemberCount = ch.ParticipantsCount
			t.AvatarURL = avatarURLForChat(ch.ID, false, ch.Photo)
		}
		return t, nil
	case *tg.PeerChannel:
		c.mu.Lock()
		ch := c.channels[p.ChannelID]
		c.mu.Unlock()
		t := Thread{ID: fmt.Sprintf("-100%d", p.ChannelID), Title: username, Type: "channel", Username: username}
		if ch != nil {
			t.Title = ch.Title
			t.IsVerified = ch.Verified
			t.IsForum = ch.Forum
			t.IsBroadcast = ch.Broadcast
			t.MemberCount = ch.ParticipantsCount
			t.AvatarURL = avatarURLForChat(ch.ID, true, ch.Photo)
			if !ch.Broadcast {
				t.Type = "supergroup"
			}
		}
		return t, nil
	default:
		return Thread{}, ErrNotFound
	}
}

func (c *gotdClient) GetSavedMessages(ctx context.Context) (Thread, error) {
	self, err := c.GetSelf(ctx)
	if err != nil {
		return Thread{}, err
	}
	return Thread{
		ID:         self.AccountID,
		Title:      "Saved Messages",
		Type:       "saved",
		Username:   self.Username,
		AvatarURL:  self.AvatarURL,
		IsVerified: false,
	}, nil
}

func (c *gotdClient) GetFolders(ctx context.Context) ([]Folder, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return nil, err
	}
	res, err := api.MessagesGetDialogFilters(ctx)
	if err != nil {
		return nil, err
	}
	folders := make([]Folder, 0, len(res.Filters))
	for _, fc := range res.Filters {
		switch f := fc.(type) {
		case *tg.DialogFilter:
			var pinned []string
			for _, ip := range f.PinnedPeers {
				if id := inputPeerToThreadID(ip); id != "" {
					pinned = append(pinned, id)
				}
			}
			folders = append(folders, Folder{
				ID:              f.ID,
				Title:           f.Title.Text,
				Emoji:           f.Emoticon,
				PinnedThreadIDs: pinned,
				IncludeContacts: f.Contacts || f.NonContacts,
				IncludeGroups:   f.Groups,
				IncludeChannels: f.Broadcasts,
				IncludeBots:     f.Bots,
				ExcludeMuted:    f.ExcludeMuted,
				ExcludeArchived: f.ExcludeArchived,
			})
		case *tg.DialogFilterChatlist:
			var pinned []string
			for _, ip := range f.PinnedPeers {
				if id := inputPeerToThreadID(ip); id != "" {
					pinned = append(pinned, id)
				}
			}
			folders = append(folders, Folder{
				ID:              f.ID,
				Title:           f.Title.Text,
				Emoji:           f.Emoticon,
				PinnedThreadIDs: pinned,
			})
		}
	}
	return folders, nil
}

func inputPeerToThreadID(ip tg.InputPeerClass) string {
	switch p := ip.(type) {
	case *tg.InputPeerUser:
		return strconv.FormatInt(p.UserID, 10)
	case *tg.InputPeerChat:
		return strconv.FormatInt(-p.ChatID, 10)
	case *tg.InputPeerChannel:
		return fmt.Sprintf("-100%d", p.ChannelID)
	default:
		return ""
	}
}

func (c *gotdClient) GetMessages(ctx context.Context, threadID string, topicID int64, limit int, beforeID, afterID int64) (MessagesResponse, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return MessagesResponse{}, err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return MessagesResponse{}, err
	}
	var res tg.MessagesMessagesClass
	if topicID > 0 {
		res, err = api.MessagesGetReplies(ctx, &tg.MessagesGetRepliesRequest{
			Peer:     peer,
			MsgID:    int(topicID),
			OffsetID: int(beforeID),
			MinID:    int(afterID),
			Limit:    limit,
		})
	} else {
		res, err = api.MessagesGetHistory(ctx, &tg.MessagesGetHistoryRequest{
			Peer:     peer,
			OffsetID: int(beforeID),
			MinID:    int(afterID),
			Limit:    limit,
		})
	}
	if err != nil {
		return MessagesResponse{}, err
	}
	rawMsgs, users, chats := extractMessagesSlice(res)
	c.cacheEntities(users, chats)
	msgs := make([]Message, 0, len(rawMsgs))
	var nextBefore int64
	for _, mc := range rawMsgs {
		tm, ok := mc.(*tg.Message)
		if !ok {
			continue
		}
		mapped := c.mapMessage(threadID, tm)
		msgs = append(msgs, mapped)
		if nextBefore == 0 || mapped.ID < nextBefore {
			nextBefore = mapped.ID
		}
	}
	return MessagesResponse{
		Messages:     msgs,
		HasMore:      len(rawMsgs) >= limit,
		NextBeforeID: nextBefore,
	}, nil
}

func (c *gotdClient) mapMessage(threadID string, m *tg.Message) Message {
	out := Message{
		ID:            int64(m.ID),
		ThreadID:      threadID,
		IsOutgoing:    m.Out,
		Timestamp:     int64(m.Date),
		Text:          m.Message,
		EditTimestamp: int64(m.EditDate),
		IsPinned:      m.Pinned,
		IsSilent:      m.Silent,
		ViewCount:     m.Views,
	}
	if m.FromID != nil {
		switch f := m.FromID.(type) {
		case *tg.PeerUser:
			out.SenderID = strconv.FormatInt(f.UserID, 10)
			c.mu.Lock()
			if u, ok := c.users[f.UserID]; ok {
				out.SenderName = strings.TrimSpace(u.FirstName + " " + u.LastName)
				out.SenderAvatarURL = avatarURLForUser(u)
			}
			c.mu.Unlock()
		case *tg.PeerChannel:
			out.SenderID = fmt.Sprintf("-100%d", f.ChannelID)
			c.mu.Lock()
			if ch, ok := c.channels[f.ChannelID]; ok {
				out.SenderName = ch.Title
				out.SenderAvatarURL = avatarURLForChat(ch.ID, true, ch.Photo)
			}
			c.mu.Unlock()
		}
	}
	if r, ok := m.ReplyTo.(*tg.MessageReplyHeader); ok {
		out.ReplyToID = int64(r.ReplyToMsgID)
		if r.ForumTopic {
			if r.ReplyToTopID != 0 {
				out.TopicID = int64(r.ReplyToTopID)
			} else {
				out.TopicID = int64(r.ReplyToMsgID)
			}
		}
	}
	if m.FwdFrom.FromName != "" {
		out.ForwardFrom = m.FwdFrom.FromName
	} else if m.FwdFrom.FromID != nil {
		out.ForwardFrom = peerIDToThreadID(m.FwdFrom.FromID)
	}
	if len(m.Entities) > 0 {
		out.Entities = mapEntities(m.Entities)
		for _, e := range out.Entities {
			if e.Type == "spoiler" {
				out.HasSpoiler = true
				break
			}
		}
	}
	if m.Media != nil {
		out.Media, out.Poll = mapMedia(m.Media)
		if out.Media != nil && out.Media.HasSpoiler {
			out.HasSpoiler = true
		}
	}
	if len(m.Reactions.Results) > 0 {
		for _, rc := range m.Reactions.Results {
			_, chosen := rc.GetChosenOrder()
			r := Reaction{Count: rc.Count, Chosen: chosen}
			switch em := rc.Reaction.(type) {
			case *tg.ReactionEmoji:
				r.Emoji = em.Emoticon
			case *tg.ReactionCustomEmoji:
				r.IsCustom = true
				r.CustomEmojiID = strconv.FormatInt(em.DocumentID, 10)
			}
			out.Reactions = append(out.Reactions, r)
		}
	}
	if kb, ok := m.ReplyMarkup.(*tg.ReplyInlineMarkup); ok {
		for _, row := range kb.Rows {
			var btns []InlineButton
			for _, b := range row.Buttons {
				switch btn := b.Type.(type) {
				case *tg.InlineButtonTypeCallback:
					btns = append(btns, InlineButton{Text: b.Text, Data: string(btn.Data)})
				case *tg.InlineButtonTypeURL:
					btns = append(btns, InlineButton{Text: b.Text, URL: btn.URL})
				default:
					btns = append(btns, InlineButton{Text: b.Text})
				}
			}
			if len(btns) > 0 {
				out.Buttons = append(out.Buttons, btns)
			}
		}
	}
	return out
}

func mapEntities(entities []tg.MessageEntityClass) []MessageEntity {
	out := make([]MessageEntity, 0, len(entities))
	for _, ec := range entities {
		switch e := ec.(type) {
		case *tg.MessageEntityBold:
			out = append(out, MessageEntity{Type: "bold", Offset: e.Offset, Length: e.Length})
		case *tg.MessageEntityItalic:
			out = append(out, MessageEntity{Type: "italic", Offset: e.Offset, Length: e.Length})
		case *tg.MessageEntityUnderline:
			out = append(out, MessageEntity{Type: "underline", Offset: e.Offset, Length: e.Length})
		case *tg.MessageEntityStrike:
			out = append(out, MessageEntity{Type: "strikethrough", Offset: e.Offset, Length: e.Length})
		case *tg.MessageEntityCode:
			out = append(out, MessageEntity{Type: "code", Offset: e.Offset, Length: e.Length})
		case *tg.MessageEntityPre:
			out = append(out, MessageEntity{Type: "pre", Offset: e.Offset, Length: e.Length, Language: e.Language})
		case *tg.MessageEntityBlockquote:
			out = append(out, MessageEntity{Type: "blockquote", Offset: e.Offset, Length: e.Length})
		case *tg.MessageEntitySpoiler:
			out = append(out, MessageEntity{Type: "spoiler", Offset: e.Offset, Length: e.Length})
		case *tg.MessageEntityTextURL:
			out = append(out, MessageEntity{Type: "text_url", Offset: e.Offset, Length: e.Length, URL: e.URL})
		case *tg.MessageEntityURL:
			out = append(out, MessageEntity{Type: "url", Offset: e.Offset, Length: e.Length})
		case *tg.MessageEntityMentionName:
			out = append(out, MessageEntity{Type: "mention", Offset: e.Offset, Length: e.Length})
		case *tg.MessageEntityBotCommand:
			out = append(out, MessageEntity{Type: "bot_command", Offset: e.Offset, Length: e.Length})
		case *tg.MessageEntityMention:
			out = append(out, MessageEntity{Type: "mention", Offset: e.Offset, Length: e.Length})
		case *tg.MessageEntityHashtag:
			out = append(out, MessageEntity{Type: "hashtag", Offset: e.Offset, Length: e.Length})
		case *tg.MessageEntityCustomEmoji:
			out = append(out, MessageEntity{Type: "custom_emoji", Offset: e.Offset, Length: e.Length, CustomEmojiID: strconv.FormatInt(e.DocumentID, 10)})
		}
	}
	return out
}

func mapMedia(mc tg.MessageMediaClass) (*Media, *Poll) {
	switch m := mc.(type) {
	case *tg.MessageMediaPhoto:
		return &Media{Kind: "photo", MimeType: "image/jpeg", HasSpoiler: m.Spoiler}, nil
	case *tg.MessageMediaDocument:
		doc, ok := m.Document.(*tg.Document)
		if !ok {
			return nil, nil
		}
		media := &Media{
			Kind:       "document",
			MimeType:   doc.MimeType,
			Size:       doc.Size,
			HasSpoiler: m.Spoiler,
		}
		for _, ac := range doc.Attributes {
			switch a := ac.(type) {
			case *tg.DocumentAttributeFilename:
				media.FileName = a.FileName
			case *tg.DocumentAttributeImageSize:
				media.Width, media.Height = a.W, a.H
			case *tg.DocumentAttributeVideo:
				media.Width, media.Height = a.W, a.H
				media.Duration = int(a.Duration)
				if a.RoundMessage {
					media.Kind = "video_note"
				} else {
					media.Kind = "video"
				}
			case *tg.DocumentAttributeAudio:
				media.Duration = int(a.Duration)
				if a.Voice {
					media.Kind = "voice"
					media.Waveform = a.Waveform
				}
			case *tg.DocumentAttributeSticker:
				media.Kind = "sticker"
				if doc.MimeType == "application/x-tgsticker" {
					media.IsAnimatedSticker = true
				} else if doc.MimeType == "video/webm" {
					media.IsVideoSticker = true
				}
			case *tg.DocumentAttributeAnimated:
				media.Kind = "gif"
			}
		}
		return media, nil
	case *tg.MessageMediaPoll:
		p := &Poll{
			ID:          strconv.FormatInt(m.Poll.ID, 10),
			Question:    m.Poll.Question.Text,
			IsClosed:    m.Poll.Closed,
			IsQuiz:      m.Poll.Quiz,
			IsMultiple:  m.Poll.MultipleChoice,
			IsAnonymous: !m.Poll.PublicVoters,
			TotalVoters: m.Results.TotalVoters,
		}
		for i, ansClass := range m.Poll.Answers {
			ans, ok := ansClass.(*tg.PollAnswer)
			if !ok {
				continue
			}
			opt := PollOption{Index: i, Text: ans.Text.Text}
			for _, res := range m.Results.Results {
				if bytes.Equal(res.Option, ans.Option) {
					opt.Voters = res.Voters
					opt.Chosen = res.Chosen
					if res.Correct {
						idx := i
						p.CorrectOptionIndex = &idx
					}
				}
			}
			p.Options = append(p.Options, opt)
		}
		p.Explanation = m.Results.Solution
		return nil, p
	default:
		return nil, nil
	}
}

func extractMessagesSlice(res tg.MessagesMessagesClass) ([]tg.MessageClass, []tg.UserClass, []tg.ChatClass) {
	switch m := res.(type) {
	case *tg.MessagesMessages:
		return m.Messages, m.Users, m.Chats
	case *tg.MessagesMessagesSlice:
		return m.Messages, m.Users, m.Chats
	case *tg.MessagesChannelMessages:
		return m.Messages, m.Users, m.Chats
	default:
		return nil, nil, nil
	}
}

func extractSentMessageID(upd tg.UpdatesClass) int64 {
	switch u := upd.(type) {
	case *tg.UpdateShortSentMessage:
		return int64(u.ID)
	case *tg.Updates:
		for _, item := range u.Updates {
			if id := extractUpdateMsgID(item); id > 0 {
				return id
			}
		}
	case *tg.UpdatesCombined:
		for _, item := range u.Updates {
			if id := extractUpdateMsgID(item); id > 0 {
				return id
			}
		}
	}
	return 0
}

func extractUpdateMsgID(item tg.UpdateClass) int64 {
	switch u := item.(type) {
	case *tg.UpdateMessageID:
		return int64(u.ID)
	case *tg.UpdateNewMessage:
		return int64(u.Message.GetID())
	case *tg.UpdateNewChannelMessage:
		return int64(u.Message.GetID())
	}
	return 0
}

func randomID() int64 {
	var b [8]byte
	_, _ = rand.Read(b[:])
	return int64(binary.LittleEndian.Uint64(b[:]))
}

func utf16Len(s string) int {
	return len(utf16.Encode([]rune(s)))
}

func isSafeURLScheme(raw string) bool {
	lower := strings.ToLower(strings.TrimSpace(raw))
	return strings.HasPrefix(lower, "https://") || strings.HasPrefix(lower, "http://") || strings.HasPrefix(lower, "tg://")
}

func buildOutgoingEntities(text string, entities []MessageEntity, spoiler bool) []tg.MessageEntityClass {
	maxLen := utf16Len(text)
	var out []tg.MessageEntityClass
	for _, e := range entities {
		if e.Offset < 0 || e.Length <= 0 || e.Offset+e.Length > maxLen {
			continue
		}
		switch e.Type {
		case "bold":
			out = append(out, &tg.MessageEntityBold{Offset: e.Offset, Length: e.Length})
		case "italic":
			out = append(out, &tg.MessageEntityItalic{Offset: e.Offset, Length: e.Length})
		case "underline":
			out = append(out, &tg.MessageEntityUnderline{Offset: e.Offset, Length: e.Length})
		case "strikethrough":
			out = append(out, &tg.MessageEntityStrike{Offset: e.Offset, Length: e.Length})
		case "code":
			out = append(out, &tg.MessageEntityCode{Offset: e.Offset, Length: e.Length})
		case "pre":
			out = append(out, &tg.MessageEntityPre{Offset: e.Offset, Length: e.Length, Language: e.Language})
		case "blockquote":
			out = append(out, &tg.MessageEntityBlockquote{Offset: e.Offset, Length: e.Length})
		case "spoiler":
			out = append(out, &tg.MessageEntitySpoiler{Offset: e.Offset, Length: e.Length})
		case "text_url":
			if isSafeURLScheme(e.URL) {
				out = append(out, &tg.MessageEntityTextURL{Offset: e.Offset, Length: e.Length, URL: e.URL})
			}
		}
	}
	if spoiler && maxLen > 0 {
		out = append(out, &tg.MessageEntitySpoiler{Offset: 0, Length: maxLen})
	}
	return out
}

func (c *gotdClient) SendMessage(ctx context.Context, threadID string, req SendMessageRequest) (Message, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return Message{}, err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return Message{}, err
	}
	tgReq := &tg.MessagesSendMessageRequest{
		Peer:         peer,
		Message:      req.Text,
		RandomID:     randomID(),
		Silent:       req.Silent,
		ScheduleDate: int(req.ScheduleDate),
	}
	if req.ReplyToID > 0 || req.TopicID > 0 {
		replyID := int(req.ReplyToID)
		if replyID == 0 {
			replyID = int(req.TopicID)
		}
		reply := &tg.InputReplyToMessage{
			ReplyToMsgID: replyID,
		}
		if req.TopicID > 1 && replyID != int(req.TopicID) {
			reply.SetTopMsgID(int(req.TopicID))
		}
		tgReq.ReplyTo = reply
	}
	if ents := buildOutgoingEntities(req.Text, req.Entities, req.Spoiler); len(ents) > 0 {
		tgReq.Entities = ents
	}
	upd, err := api.MessagesSendMessage(ctx, tgReq)
	if err != nil {
		return Message{}, err
	}
	if msgs := c.extractMessagesFromUpdates(threadID, upd); len(msgs) > 0 {
		return msgs[0], nil
	}
	msg := Message{
		ID:         extractSentMessageID(upd),
		ThreadID:   threadID,
		IsOutgoing: true,
		Timestamp:  time.Now().Unix(),
		Text:       req.Text,
		Entities:   req.Entities,
		ReplyToID:  req.ReplyToID,
		TopicID:    req.TopicID,
		IsSilent:   req.Silent,
		HasSpoiler: req.Spoiler,
	}
	if short, ok := upd.(*tg.UpdateShortSentMessage); ok && short.Date > 0 {
		msg.Timestamp = int64(short.Date)
	}
	return msg, nil
}

func (c *gotdClient) SendMedia(ctx context.Context, threadID string, req SendMediaRequest) (Message, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return Message{}, err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return Message{}, err
	}
	u := uploader.NewUploader(api)
	uploaded, err := u.FromBytes(ctx, req.FileName, req.Data)
	if err != nil {
		return Message{}, err
	}
	var media tg.InputMediaClass
	switch req.Kind {
	case "photo":
		media = &tg.InputMediaUploadedPhoto{File: uploaded, Spoiler: req.Spoiler}
	default:
		attrs := []tg.DocumentAttributeClass{&tg.DocumentAttributeFilename{FileName: req.FileName}}
		if req.Kind == "voice" {
			attrs = append(attrs, &tg.DocumentAttributeAudio{Voice: true})
		} else if req.Kind == "video_note" {
			attrs = append(attrs, &tg.DocumentAttributeVideo{RoundMessage: true})
		} else if req.Kind == "video" {
			attrs = append(attrs, &tg.DocumentAttributeVideo{SupportsStreaming: true})
		} else if req.Kind == "gif" {
			attrs = append(attrs, &tg.DocumentAttributeAnimated{})
		}
		media = &tg.InputMediaUploadedDocument{
			File:       uploaded,
			MimeType:   req.MimeType,
			Attributes: attrs,
			Spoiler:    req.Spoiler,
		}
	}
	sendReq := &tg.MessagesSendMediaRequest{
		Peer:     peer,
		Media:    media,
		Message:  req.Caption,
		RandomID: randomID(),
		Silent:   req.Silent,
	}
	if req.ReplyToID > 0 || req.TopicID > 0 {
		replyID := int(req.ReplyToID)
		if replyID == 0 {
			replyID = int(req.TopicID)
		}
		reply := &tg.InputReplyToMessage{ReplyToMsgID: replyID}
		if req.TopicID > 1 && replyID != int(req.TopicID) {
			reply.SetTopMsgID(int(req.TopicID))
		}
		sendReq.ReplyTo = reply
	}
	upd, err := api.MessagesSendMedia(ctx, sendReq)
	if err != nil {
		return Message{}, err
	}
	if msgs := c.extractMessagesFromUpdates(threadID, upd); len(msgs) > 0 {
		return msgs[0], nil
	}
	return Message{
		ID:         extractSentMessageID(upd),
		ThreadID:   threadID,
		IsOutgoing: true,
		Timestamp:  time.Now().Unix(),
		Text:       req.Caption,
		ReplyToID:  req.ReplyToID,
		TopicID:    req.TopicID,
		IsSilent:   req.Silent,
		HasSpoiler: req.Spoiler,
	}, nil
}

func (c *gotdClient) EditMessage(ctx context.Context, threadID string, msgID int64, req EditMessageRequest) (Message, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return Message{}, err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return Message{}, err
	}
	editReq := &tg.MessagesEditMessageRequest{
		Peer:    peer,
		ID:      int(msgID),
		Message: req.Text,
	}
	if req.Spoiler {
		editReq.Entities = []tg.MessageEntityClass{
			&tg.MessageEntitySpoiler{Offset: 0, Length: utf16Len(req.Text)},
		}
	}
	if _, err := api.MessagesEditMessage(ctx, editReq); err != nil {
		return Message{}, err
	}
	return Message{ID: msgID, ThreadID: threadID, Text: req.Text, HasSpoiler: req.Spoiler, IsOutgoing: true}, nil
}

func (c *gotdClient) DeleteMessage(ctx context.Context, threadID string, msgID int64, revoke bool) error {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return err
	}
	if ch, ok := peer.(*tg.InputPeerChannel); ok {
		_, err = api.ChannelsDeleteMessages(ctx, &tg.ChannelsDeleteMessagesRequest{
			Channel: &tg.InputChannel{ChannelID: ch.ChannelID, AccessHash: ch.AccessHash},
			ID:      []int{int(msgID)},
		})
		return err
	}
	_, err = api.MessagesDeleteMessages(ctx, &tg.MessagesDeleteMessagesRequest{
		Revoke: revoke,
		ID:     []int{int(msgID)},
	})
	return err
}

func (c *gotdClient) ReactMessage(ctx context.Context, threadID string, msgID int64, req ReactRequest) error {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return err
	}
	var reactions []tg.ReactionClass
	if req.Emoji != "" {
		if req.IsCustom {
			docID, err := strconv.ParseInt(req.Emoji, 10, 64)
			if err != nil || docID <= 0 {
				return fmt.Errorf("invalid custom emoji document ID")
			}
			reactions = []tg.ReactionClass{&tg.ReactionCustomEmoji{DocumentID: docID}}
		} else {
			reactions = []tg.ReactionClass{&tg.ReactionEmoji{Emoticon: req.Emoji}}
		}
	}
	_, err = api.MessagesSendReaction(ctx, &tg.MessagesSendReactionRequest{
		Peer:     peer,
		MsgID:    int(msgID),
		Reaction: reactions,
	})
	return err
}

func (c *gotdClient) PinMessage(ctx context.Context, threadID string, msgID int64, req PinMessageRequest) error {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return err
	}
	_, err = api.MessagesUpdatePinnedMessage(ctx, &tg.MessagesUpdatePinnedMessageRequest{
		Peer:   peer,
		ID:     int(msgID),
		Unpin:  req.Unpin,
		Silent: req.Silent,
	})
	return err
}

func (c *gotdClient) extractMessagesFromUpdates(threadID string, upd tg.UpdatesClass) []Message {
	var out []Message
	switch u := upd.(type) {
	case *tg.Updates:
		c.cacheEntities(u.Users, u.Chats)
		for _, item := range u.Updates {
			switch inner := item.(type) {
			case *tg.UpdateNewMessage:
				if tm, ok := inner.Message.(*tg.Message); ok {
					out = append(out, c.mapMessage(threadID, tm))
				}
			case *tg.UpdateNewChannelMessage:
				if tm, ok := inner.Message.(*tg.Message); ok {
					out = append(out, c.mapMessage(threadID, tm))
				}
			}
		}
	case *tg.UpdatesCombined:
		c.cacheEntities(u.Users, u.Chats)
		for _, item := range u.Updates {
			switch inner := item.(type) {
			case *tg.UpdateNewMessage:
				if tm, ok := inner.Message.(*tg.Message); ok {
					out = append(out, c.mapMessage(threadID, tm))
				}
			case *tg.UpdateNewChannelMessage:
				if tm, ok := inner.Message.(*tg.Message); ok {
					out = append(out, c.mapMessage(threadID, tm))
				}
			}
		}
	}
	return out
}

func (c *gotdClient) ForwardMessages(ctx context.Context, threadID string, req ForwardRequest) ([]Message, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return nil, err
	}
	fromPeer, err := c.resolvePeer(req.FromThreadID)
	if err != nil {
		return nil, err
	}
	toPeer, err := c.resolvePeer(threadID)
	if err != nil {
		return nil, err
	}
	ids := make([]int, len(req.MessageIDs))
	randIDs := make([]int64, len(req.MessageIDs))
	for i, id := range req.MessageIDs {
		ids[i] = int(id)
		randIDs[i] = randomID()
	}
	upd, err := api.MessagesForwardMessages(ctx, &tg.MessagesForwardMessagesRequest{
		FromPeer:   fromPeer,
		ToPeer:     toPeer,
		ID:         ids,
		RandomID:   randIDs,
		TopMsgID:   int(req.TopicID),
		DropAuthor: req.DropAuthor,
		Silent:     req.Silent,
	})
	if err != nil {
		return nil, err
	}
	msgs := c.extractMessagesFromUpdates(threadID, upd)
	if msgs == nil {
		return []Message{}, nil
	}
	return msgs, nil
}

func (c *gotdClient) MarkRead(ctx context.Context, threadID string, req ReadRequest) error {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return err
	}
	if req.TopicID > 0 {
		_, err = api.MessagesReadDiscussion(ctx, &tg.MessagesReadDiscussionRequest{
			Peer:      peer,
			MsgID:     int(req.TopicID),
			ReadMaxID: int(req.MaxMessageID),
		})
		return err
	}
	if ch, ok := peer.(*tg.InputPeerChannel); ok {
		_, err = api.ChannelsReadHistory(ctx, &tg.ChannelsReadHistoryRequest{
			Channel: &tg.InputChannel{ChannelID: ch.ChannelID, AccessHash: ch.AccessHash},
			MaxID:   int(req.MaxMessageID),
		})
		return err
	}
	_, err = api.MessagesReadHistory(ctx, &tg.MessagesReadHistoryRequest{
		Peer:  peer,
		MaxID: int(req.MaxMessageID),
	})
	return err
}

func (c *gotdClient) SendTyping(ctx context.Context, threadID string, req TypingRequest) error {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return err
	}
	var action tg.SendMessageActionClass = &tg.SendMessageTypingAction{}
	switch req.Action {
	case "cancel":
		action = &tg.SendMessageCancelAction{}
	case "record_voice":
		action = &tg.SendMessageRecordAudioAction{}
	case "record_video_note":
		action = &tg.SendMessageRecordRoundAction{}
	case "upload_photo":
		action = &tg.SendMessageUploadPhotoAction{}
	case "upload_document":
		action = &tg.SendMessageUploadDocumentAction{}
	}
	_, err = api.MessagesSetTyping(ctx, &tg.MessagesSetTypingRequest{
		Peer:     peer,
		TopMsgID: int(req.TopicID),
		Action:   action,
	})
	return err
}

func selectLargestPhotoSize(sizes []tg.PhotoSizeClass) string {
	var bestType string
	var bestPixels int
	for _, sc := range sizes {
		switch s := sc.(type) {
		case *tg.PhotoSize:
			if pixels := s.W * s.H; pixels >= bestPixels {
				bestPixels = pixels
				bestType = s.Type
			}
		case *tg.PhotoSizeProgressive:
			if pixels := s.W * s.H; pixels >= bestPixels {
				bestPixels = pixels
				bestType = s.Type
			}
		}
	}
	return bestType
}

func (c *gotdClient) DownloadMedia(ctx context.Context, threadID string, msgID int64) (MediaDownload, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return MediaDownload{}, err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return MediaDownload{}, err
	}
	var res tg.MessagesMessagesClass
	if ch, ok := peer.(*tg.InputPeerChannel); ok {
		res, err = api.ChannelsGetMessages(ctx, &tg.ChannelsGetMessagesRequest{
			Channel: &tg.InputChannel{ChannelID: ch.ChannelID, AccessHash: ch.AccessHash},
			ID:      []tg.InputMessageClass{&tg.InputMessageID{ID: int(msgID)}},
		})
	} else {
		res, err = api.MessagesGetMessages(ctx, []tg.InputMessageClass{&tg.InputMessageID{ID: int(msgID)}})
	}
	if err != nil {
		return MediaDownload{}, err
	}
	msgs, _, _ := extractMessagesSlice(res)
	if len(msgs) == 0 {
		return MediaDownload{}, ErrNotFound
	}
	tm, ok := msgs[0].(*tg.Message)
	if !ok || tm.Media == nil {
		return MediaDownload{}, ErrNotFound
	}
	var loc tg.InputFileLocationClass
	mimeType := "application/octet-stream"
	fileName := ""
	switch m := tm.Media.(type) {
	case *tg.MessageMediaPhoto:
		if p, ok := m.Photo.(*tg.Photo); ok && len(p.Sizes) > 0 {
			thumb := selectLargestPhotoSize(p.Sizes)
			if thumb == "" {
				return MediaDownload{}, ErrNotFound
			}
			loc = &tg.InputPhotoFileLocation{
				ID:            p.ID,
				AccessHash:    p.AccessHash,
				FileReference: p.FileReference,
				ThumbSize:     thumb,
			}
			mimeType = "image/jpeg"
		}
	case *tg.MessageMediaDocument:
		if d, ok := m.Document.(*tg.Document); ok {
			if d.Size > maxMediaDownloadBytes {
				return MediaDownload{}, fmt.Errorf("media exceeds max download size (%d bytes)", maxMediaDownloadBytes)
			}
			loc = &tg.InputDocumentFileLocation{
				ID:            d.ID,
				AccessHash:    d.AccessHash,
				FileReference: d.FileReference,
			}
			mimeType = d.MimeType
			for _, ac := range d.Attributes {
				if fn, ok := ac.(*tg.DocumentAttributeFilename); ok {
					fileName = fn.FileName
				}
			}
		}
	}
	if loc == nil {
		return MediaDownload{}, ErrNotFound
	}
	var buf bytes.Buffer
	if _, err := c.dl.Download(api, loc).Stream(ctx, &limitedWriter{w: &buf, limit: maxMediaDownloadBytes}); err != nil {
		return MediaDownload{}, err
	}
	return MediaDownload{Data: buf.Bytes(), MimeType: mimeType, FileName: fileName}, nil
}

type limitedWriter struct {
	w       *bytes.Buffer
	limit   int64
	written int64
}

func (l *limitedWriter) Write(p []byte) (int, error) {
	if l.written+int64(len(p)) > l.limit {
		return 0, fmt.Errorf("media exceeds max download size (%d bytes)", l.limit)
	}
	n, err := l.w.Write(p)
	l.written += int64(n)
	return n, err
}

func (c *gotdClient) SetMuted(ctx context.Context, threadID string, muted bool) error {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return err
	}
	muteUntil := 0
	if muted {
		muteUntil = 2147483647
	}
	_, err = api.AccountUpdateNotifySettings(ctx, &tg.AccountUpdateNotifySettingsRequest{
		Peer:     &tg.InputNotifyPeer{Peer: peer},
		Settings: tg.InputPeerNotifySettings{MuteUntil: muteUntil},
	})
	return err
}

func (c *gotdClient) SetPinned(ctx context.Context, threadID string, pinned bool) error {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return err
	}
	_, err = api.MessagesToggleDialogPin(ctx, &tg.MessagesToggleDialogPinRequest{
		Peer:   &tg.InputDialogPeer{Peer: peer},
		Pinned: pinned,
	})
	return err
}

func (c *gotdClient) SetArchived(ctx context.Context, threadID string, archived bool) error {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return err
	}
	folderID := 0
	if archived {
		folderID = 1
	}
	_, err = api.FoldersEditPeerFolders(ctx, []tg.InputFolderPeer{
		{Peer: peer, FolderID: folderID},
	})
	return err
}

func (c *gotdClient) DownloadAvatar(ctx context.Context, peerID string, photoID int64) (MediaDownload, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return MediaDownload{}, err
	}
	if c.avatarSem != nil {
		select {
		case c.avatarSem <- struct{}{}:
			defer func() { <-c.avatarSem }()
		case <-ctx.Done():
			return MediaDownload{}, ctx.Err()
		}
	}
	peer, err := c.resolvePeer(peerID)
	if err != nil {
		return MediaDownload{}, err
	}
	if photoID == 0 {
		photoID = c.cachedPhotoID(peer)
	}
	if photoID == 0 {
		fetched, err := c.fetchPeerPhotoID(ctx, api, peer)
		if err != nil {
			return MediaDownload{}, err
		}
		photoID = fetched
	}
	if photoID == 0 {
		return MediaDownload{}, ErrNotFound
	}
	loc := &tg.InputPeerPhotoFileLocation{
		Peer:    peer,
		PhotoID: photoID,
		Big:     false,
	}
	var buf bytes.Buffer
	lw := &limitedWriter{w: &buf, limit: maxAvatarDownloadBytes}
	if _, err := c.dl.Download(api, loc).Stream(ctx, lw); err != nil {
		return MediaDownload{}, err
	}
	data := buf.Bytes()
	if len(data) == 0 {
		return MediaDownload{}, ErrNotFound
	}
	mimeType := http.DetectContentType(data)
	if !strings.HasPrefix(mimeType, "image/") {
		mimeType = "image/jpeg"
	}
	return MediaDownload{
		Data:     data,
		MimeType: mimeType,
		FileName: fmt.Sprintf("avatar-%s.jpg", peerID),
	}, nil
}

func (c *gotdClient) cachedPhotoID(peer tg.InputPeerClass) int64 {
	c.mu.Lock()
	defer c.mu.Unlock()
	switch p := peer.(type) {
	case *tg.InputPeerSelf:
		if u, ok := c.users[c.selfID]; ok {
			if ph, ok := u.Photo.(*tg.UserProfilePhoto); ok {
				return ph.PhotoID
			}
		}
	case *tg.InputPeerUser:
		if u, ok := c.users[p.UserID]; ok {
			if ph, ok := u.Photo.(*tg.UserProfilePhoto); ok {
				return ph.PhotoID
			}
		}
	case *tg.InputPeerChat:
		if ch, ok := c.chats[p.ChatID]; ok {
			if ph, ok := ch.Photo.(*tg.ChatPhoto); ok {
				return ph.PhotoID
			}
		}
	case *tg.InputPeerChannel:
		if ch, ok := c.channels[p.ChannelID]; ok {
			if ph, ok := ch.Photo.(*tg.ChatPhoto); ok {
				return ph.PhotoID
			}
		}
	}
	return 0
}

func (c *gotdClient) fetchPeerPhotoID(ctx context.Context, api *tg.Client, peer tg.InputPeerClass) (int64, error) {
	switch p := peer.(type) {
	case *tg.InputPeerSelf:
		res, err := api.UsersGetUsers(ctx, []tg.InputUserClass{&tg.InputUserSelf{}})
		if err != nil {
			return 0, err
		}
		if len(res) > 0 {
			if u, ok := res[0].(*tg.User); ok {
				c.cacheUser(u)
				if ph, ok := u.Photo.(*tg.UserProfilePhoto); ok {
					return ph.PhotoID, nil
				}
			}
		}
	case *tg.InputPeerUser:
		res, err := api.UsersGetUsers(ctx, []tg.InputUserClass{&tg.InputUser{UserID: p.UserID, AccessHash: p.AccessHash}})
		if err != nil {
			return 0, err
		}
		if len(res) > 0 {
			if u, ok := res[0].(*tg.User); ok {
				c.cacheUser(u)
				if ph, ok := u.Photo.(*tg.UserProfilePhoto); ok {
					return ph.PhotoID, nil
				}
			}
		}
	case *tg.InputPeerChat:
		res, err := api.MessagesGetChats(ctx, []int64{p.ChatID})
		if err != nil {
			return 0, err
		}
		chats := res.GetChats()
		c.cacheEntities(nil, chats)
		for _, cc := range chats {
			if ch, ok := cc.(*tg.Chat); ok && ch.ID == p.ChatID {
				if ph, ok := ch.Photo.(*tg.ChatPhoto); ok {
					return ph.PhotoID, nil
				}
			}
		}
	case *tg.InputPeerChannel:
		res, err := api.ChannelsGetChannels(ctx, []tg.InputChannelClass{&tg.InputChannel{ChannelID: p.ChannelID, AccessHash: p.AccessHash}})
		if err != nil {
			return 0, err
		}
		chats := res.GetChats()
		c.cacheEntities(nil, chats)
		for _, cc := range chats {
			if ch, ok := cc.(*tg.Channel); ok && ch.ID == p.ChannelID {
				if ph, ok := ch.Photo.(*tg.ChatPhoto); ok {
					return ph.PhotoID, nil
				}
			}
		}
	}
	return 0, nil
}

func (c *gotdClient) GetMembers(ctx context.Context, threadID string) ([]Member, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return nil, err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return nil, err
	}
	if ch, ok := peer.(*tg.InputPeerChannel); ok {
		res, err := api.ChannelsGetParticipants(ctx, &tg.ChannelsGetParticipantsRequest{
			Channel: &tg.InputChannel{ChannelID: ch.ChannelID, AccessHash: ch.AccessHash},
			Filter:  &tg.ChannelParticipantsRecent{},
			Limit:   100,
		})
		if err != nil {
			return nil, err
		}
		cp, ok := res.(*tg.ChannelsChannelParticipants)
		if !ok {
			return []Member{}, nil
		}
		c.cacheEntities(cp.Users, cp.Chats)
		roles := make(map[int64]string, len(cp.Participants))
		for _, pc := range cp.Participants {
			switch p := pc.(type) {
			case *tg.ChannelParticipantCreator:
				roles[p.UserID] = "creator"
			case *tg.ChannelParticipantAdmin:
				roles[p.UserID] = "admin"
			}
		}
		members := make([]Member, 0, len(cp.Users))
		for _, uc := range cp.Users {
			u, ok := uc.(*tg.User)
			if !ok {
				continue
			}
			role := roles[u.ID]
			if role == "" {
				role = "member"
			}
			members = append(members, Member{
				ID:        strconv.FormatInt(u.ID, 10),
				Name:      strings.TrimSpace(u.FirstName + " " + u.LastName),
				Username:  u.Username,
				AvatarURL: avatarURLForUser(u),
				Role:      role,
				IsBot:     u.Bot,
			})
		}
		return members, nil
	}
	if ch, ok := peer.(*tg.InputPeerChat); ok {
		full, err := api.MessagesGetFullChat(ctx, ch.ChatID)
		if err != nil {
			return nil, err
		}
		c.cacheEntities(full.Users, full.Chats)
		roles := make(map[int64]string)
		if cf, ok := full.FullChat.(*tg.ChatFull); ok {
			if cp, ok := cf.Participants.(*tg.ChatParticipants); ok {
				for _, pc := range cp.Participants {
					switch p := pc.(type) {
					case *tg.ChatParticipantCreator:
						roles[p.UserID] = "creator"
					case *tg.ChatParticipantAdmin:
						roles[p.UserID] = "admin"
					}
				}
			}
		}
		members := make([]Member, 0, len(full.Users))
		for _, uc := range full.Users {
			u, ok := uc.(*tg.User)
			if !ok {
				continue
			}
			role := roles[u.ID]
			if role == "" {
				role = "member"
			}
			members = append(members, Member{
				ID:        strconv.FormatInt(u.ID, 10),
				Name:      strings.TrimSpace(u.FirstName + " " + u.LastName),
				Username:  u.Username,
				AvatarURL: avatarURLForUser(u),
				Role:      role,
				IsBot:     u.Bot,
			})
		}
		return members, nil
	}
	return []Member{}, nil
}

func (c *gotdClient) GetStickerPacks(ctx context.Context) ([]StickerPack, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return nil, err
	}
	res, err := api.MessagesGetAllStickers(ctx, 0)
	if err != nil {
		return nil, err
	}
	all, ok := res.(*tg.MessagesAllStickers)
	if !ok {
		return []StickerPack{}, nil
	}
	packs := make([]StickerPack, 0, len(all.Sets))
	for _, s := range all.Sets {
		packs = append(packs, StickerPack{
			ID:            strconv.FormatInt(s.ID, 10),
			Title:         s.Title,
			ShortName:     s.ShortName,
			IsCustomEmoji: s.Emojis,
			Count:         s.Count,
		})
	}
	return packs, nil
}

func (c *gotdClient) GetTopics(ctx context.Context, threadID string) ([]ForumTopic, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return nil, err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return nil, err
	}
	res, err := api.MessagesGetForumTopics(ctx, &tg.MessagesGetForumTopicsRequest{
		Peer:  peer,
		Limit: 100,
	})
	if err != nil {
		return nil, err
	}
	msgByID := make(map[int]*tg.Message, len(res.Messages))
	for _, mc := range res.Messages {
		if m, ok := mc.(*tg.Message); ok {
			msgByID[m.ID] = m
		}
	}
	topics := make([]ForumTopic, 0, len(res.Topics))
	for _, tc := range res.Topics {
		ft, ok := tc.(*tg.ForumTopic)
		if !ok {
			continue
		}
		topic := ForumTopic{
			ID:          int64(ft.ID),
			ThreadID:    threadID,
			Title:       ft.Title,
			IconColor:   ft.IconColor,
			IsClosed:    ft.Closed,
			IsPinned:    ft.Pinned,
			UnreadCount: ft.UnreadCount,
		}
		if ft.IconEmojiID != 0 {
			topic.IconEmoji = strconv.FormatInt(ft.IconEmojiID, 10)
		}
		if top, ok := msgByID[ft.TopMessage]; ok {
			topic.LastMessagePreview = top.Message
			topic.LastMessageTimestamp = int64(top.Date)
		}
		topics = append(topics, topic)
	}
	return topics, nil
}

func (c *gotdClient) CreateTopic(ctx context.Context, threadID string, req CreateTopicRequest) (ForumTopic, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return ForumTopic{}, err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return ForumTopic{}, err
	}
	upd, err := api.MessagesCreateForumTopic(ctx, &tg.MessagesCreateForumTopicRequest{
		Peer:     peer,
		Title:    req.Title,
		RandomID: randomID(),
	})
	if err != nil {
		return ForumTopic{}, err
	}
	return ForumTopic{ID: extractSentMessageID(upd), ThreadID: threadID, Title: req.Title, IconEmoji: req.IconEmoji}, nil
}

func (c *gotdClient) SetTopicClosed(ctx context.Context, threadID string, topicID int64, closed bool) error {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return err
	}
	req := &tg.MessagesEditForumTopicRequest{
		Peer:    peer,
		TopicID: int(topicID),
	}
	req.SetClosed(closed)
	_, err = api.MessagesEditForumTopic(ctx, req)
	return err
}

func (c *gotdClient) GetScheduledMessages(ctx context.Context, threadID string) ([]ScheduledMessage, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return nil, err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return nil, err
	}
	res, err := api.MessagesGetScheduledHistory(ctx, &tg.MessagesGetScheduledHistoryRequest{Peer: peer})
	if err != nil {
		return nil, err
	}
	raw, _, _ := extractMessagesSlice(res)
	items := make([]ScheduledMessage, 0, len(raw))
	for _, mc := range raw {
		tm, ok := mc.(*tg.Message)
		if !ok {
			continue
		}
		items = append(items, ScheduledMessage{
			ID:           int64(tm.ID),
			ThreadID:     threadID,
			Text:         tm.Message,
			ScheduleDate: int64(tm.Date),
		})
	}
	return items, nil
}

func (c *gotdClient) DeleteScheduledMessage(ctx context.Context, threadID string, msgID int64) error {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return err
	}
	_, err = api.MessagesDeleteScheduledMessages(ctx, &tg.MessagesDeleteScheduledMessagesRequest{
		Peer: peer,
		ID:   []int{int(msgID)},
	})
	return err
}

func (c *gotdClient) SendScheduledNow(ctx context.Context, threadID string, msgID int64) (Message, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return Message{}, err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return Message{}, err
	}
	upd, err := api.MessagesSendScheduledMessages(ctx, &tg.MessagesSendScheduledMessagesRequest{
		Peer: peer,
		ID:   []int{int(msgID)},
	})
	if err != nil {
		return Message{}, err
	}
	if msgs := c.extractMessagesFromUpdates(threadID, upd); len(msgs) > 0 {
		return msgs[0], nil
	}
	return Message{ID: extractSentMessageID(upd), ThreadID: threadID, IsOutgoing: true}, nil
}

func (c *gotdClient) SetTTL(ctx context.Context, threadID string, seconds int) error {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return err
	}
	_, err = api.MessagesSetHistoryTTL(ctx, &tg.MessagesSetHistoryTTLRequest{
		Peer:   peer,
		Period: seconds,
	})
	return err
}

func (c *gotdClient) CreatePoll(ctx context.Context, threadID string, req CreatePollRequest) (Message, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return Message{}, err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return Message{}, err
	}
	answers := make([]tg.PollAnswerClass, len(req.Options))
	for i, opt := range req.Options {
		answers[i] = &tg.PollAnswer{
			Text:   tg.TextWithEntities{Text: opt},
			Option: []byte(strconv.Itoa(i)),
		}
	}
	isAnon := true
	if req.IsAnonymous != nil {
		isAnon = *req.IsAnonymous
	}
	media := &tg.InputMediaPoll{
		Poll: tg.Poll{
			ID:             randomID(),
			Question:       tg.TextWithEntities{Text: req.Question},
			Answers:        answers,
			Quiz:           req.IsQuiz,
			MultipleChoice: req.IsMultiple,
			PublicVoters:   !isAnon,
		},
		Solution: req.Explanation,
	}
	if req.IsQuiz && req.CorrectOptionIndex != nil {
		media.CorrectAnswers = []int{*req.CorrectOptionIndex}
	}
	sendReq := &tg.MessagesSendMediaRequest{
		Peer:         peer,
		Media:        media,
		RandomID:     randomID(),
		Silent:       req.Silent,
		ScheduleDate: int(req.ScheduleDate),
	}
	if req.ReplyToID > 0 || req.TopicID > 0 {
		replyID := int(req.ReplyToID)
		if replyID == 0 {
			replyID = int(req.TopicID)
		}
		reply := &tg.InputReplyToMessage{ReplyToMsgID: replyID}
		if req.TopicID > 1 && replyID != int(req.TopicID) {
			reply.SetTopMsgID(int(req.TopicID))
		}
		sendReq.ReplyTo = reply
	}
	upd, err := api.MessagesSendMedia(ctx, sendReq)
	if err != nil {
		return Message{}, err
	}
	if msgs := c.extractMessagesFromUpdates(threadID, upd); len(msgs) > 0 {
		return msgs[0], nil
	}
	return Message{ID: extractSentMessageID(upd), ThreadID: threadID, IsOutgoing: true, Timestamp: time.Now().Unix()}, nil
}

func (c *gotdClient) VotePoll(ctx context.Context, threadID string, msgID int64, optionIndices []int) (Poll, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return Poll{}, err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return Poll{}, err
	}
	opts := make([][]byte, len(optionIndices))
	for i, idx := range optionIndices {
		opts[i] = []byte(strconv.Itoa(idx))
	}
	upd, err := api.MessagesSendVote(ctx, &tg.MessagesSendVoteRequest{
		Peer:    peer,
		MsgID:   int(msgID),
		Options: opts,
	})
	if err != nil {
		return Poll{}, err
	}
	switch u := upd.(type) {
	case *tg.Updates:
		for _, item := range u.Updates {
			if p, ok := item.(*tg.UpdateMessagePoll); ok {
				if pl, hasPoll := p.GetPoll(); hasPoll {
					_, poll := mapMedia(&tg.MessageMediaPoll{Poll: pl, Results: p.Results})
					if poll != nil {
						return *poll, nil
					}
				}
			}
		}
	}
	return Poll{ID: strconv.FormatInt(msgID, 10)}, nil
}

func (c *gotdClient) GetComments(ctx context.Context, threadID string, msgID int64) ([]Message, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return nil, err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return nil, err
	}
	disc, err := api.MessagesGetDiscussionMessage(ctx, &tg.MessagesGetDiscussionMessageRequest{
		Peer:  peer,
		MsgID: int(msgID),
	})
	if err != nil {
		return nil, err
	}
	c.cacheEntities(disc.Users, disc.Chats)
	if len(disc.Messages) == 0 {
		return []Message{}, nil
	}
	discPeer := peer
	discThreadID := threadID
	if dm, ok := disc.Messages[0].(*tg.Message); ok && dm.PeerID != nil {
		if dtid := peerIDToThreadID(dm.PeerID); dtid != "" {
			if resolved, err := c.resolvePeer(dtid); err == nil {
				discPeer = resolved
				discThreadID = dtid
			}
		}
	}
	root := disc.Messages[0].GetID()
	res, err := api.MessagesGetReplies(ctx, &tg.MessagesGetRepliesRequest{
		Peer:  discPeer,
		MsgID: root,
		Limit: 50,
	})
	if err != nil {
		return nil, err
	}
	raw, users, chats := extractMessagesSlice(res)
	c.cacheEntities(users, chats)
	out := make([]Message, 0, len(raw))
	for _, mc := range raw {
		if tm, ok := mc.(*tg.Message); ok {
			out = append(out, c.mapMessage(discThreadID, tm))
		}
	}
	return out, nil
}

func (c *gotdClient) GetBotCommands(ctx context.Context, threadID string) ([]BotCommand, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return nil, err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return nil, err
	}
	userPeer, ok := peer.(*tg.InputPeerUser)
	if !ok {
		return []BotCommand{}, nil
	}
	full, err := api.UsersGetFullUser(ctx, &tg.InputUser{UserID: userPeer.UserID, AccessHash: userPeer.AccessHash})
	if err != nil {
		return nil, err
	}
	cmds := make([]BotCommand, 0, len(full.FullUser.BotInfo.Commands))
	for _, cmd := range full.FullUser.BotInfo.Commands {
		cmds = append(cmds, BotCommand{Command: cmd.Command, Description: cmd.Description})
	}
	return cmds, nil
}

func (c *gotdClient) InvokeCallback(ctx context.Context, threadID string, msgID int64, data string) (CallbackResponse, error) {
	api, _, _, err := c.ensureStarted(ctx)
	if err != nil {
		return CallbackResponse{}, err
	}
	peer, err := c.resolvePeer(threadID)
	if err != nil {
		return CallbackResponse{}, err
	}
	res, err := api.MessagesGetBotCallbackAnswer(ctx, &tg.MessagesGetBotCallbackAnswerRequest{
		Peer:  peer,
		MsgID: int(msgID),
		Data:  []byte(data),
	})
	if err != nil {
		return CallbackResponse{}, err
	}
	return CallbackResponse{
		Message:   res.Message,
		Alert:     res.Alert,
		URL:       res.URL,
		CacheTime: res.CacheTime,
	}, nil
}
