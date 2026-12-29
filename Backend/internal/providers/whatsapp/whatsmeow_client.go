package whatsapp

import (
	"context"
	"database/sql"
	"encoding/base64"
	"errors"
	"fmt"
	"log"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/appstate"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/store"
	"go.mau.fi/whatsmeow/store/sqlstore"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	waLog "go.mau.fi/whatsmeow/util/log"
	"google.golang.org/protobuf/proto"
)

const pairClientDisplayName = "Chrome (macOS)"

// pairCodeLifetime is the maximum pairing-code validity: the login websocket closes
// ~160s after QR codes start (whatsmeow/pair-code.go).
const pairCodeLifetime = 160 * time.Second

type whatsmeowClient struct {
	mu           sync.Mutex
	db           *sql.DB
	container    *sqlstore.Container
	device       *store.Device
	cli          *whatsmeow.Client
	eventHandler func(any)
	qrCancel     context.CancelFunc
	qrGen        uint64
	qrState      QRLoginState
	pairedUser   *AuthUser
}

func newWhatsmeowClient(db *sql.DB, container *sqlstore.Container) (*whatsmeowClient, error) {
	if container == nil {
		return nil, errors.New("whatsmeow sqlstore container is required")
	}
	ctx := context.Background()
	device, err := container.GetFirstDevice(ctx)
	if err != nil {
		return nil, err
	}
	cli := whatsmeow.NewClient(device, waLog.Noop)
	wc := &whatsmeowClient{
		db:        db,
		container: container,
		device:    device,
		cli:       cli,
		qrState:   QRLoginState{Status: "idle"},
	}
	wc.attachEventHandler(cli)
	return wc, nil
}

func (w *whatsmeowClient) attachEventHandler(cli *whatsmeow.Client) {
	cli.AddEventHandler(func(evt any) {
		w.mu.Lock()
		fn := w.eventHandler
		stale := w.cli != cli
		w.mu.Unlock()
		if stale {
			// Events from a canceled QR connection must not affect its replacement.
			return
		}
		if ps, ok := evt.(*events.PairSuccess); ok {
			w.mu.Lock()
			u := AuthUser{
				AccountID:   ps.ID.ToNonAD().String(),
				JID:         ps.ID.ToNonAD().String(),
				LID:         ps.LID.ToNonAD().String(),
				Phone:       phoneFromJID(ps.ID.ToNonAD().String()),
				DisplayName: ps.BusinessName,
			}
			w.pairedUser = &u
			w.qrState = QRLoginState{Status: "connected"}
			w.mu.Unlock()
		}
		if fn != nil {
			fn(evt)
		}
	})
}

func (w *whatsmeowClient) currentClient() *whatsmeow.Client {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.cli
}

func (w *whatsmeowClient) loggedInClient() *whatsmeow.Client {
	cli := w.currentClient()
	if cli == nil || cli.Store == nil || cli.Store.ID == nil {
		return nil
	}
	return cli
}

func (w *whatsmeowClient) isQRGenCurrent(gen uint64) bool {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.qrGen == gen
}

func (w *whatsmeowClient) resetClient() {
	w.mu.Lock()
	cancel := w.qrCancel
	w.qrCancel = nil
	w.qrGen++
	w.qrState = QRLoginState{Status: "idle"}
	w.pairedUser = nil
	oldCli := w.cli
	w.rebuildClientLocked()
	w.mu.Unlock()
	if cancel != nil {
		cancel()
	}
	if oldCli != nil {
		oldCli.Disconnect()
	}
}

func (w *whatsmeowClient) decryptPollVote(ctx context.Context, evt *events.Message) (*waE2E.PollVoteMessage, error) {
	cli := w.currentClient()
	if cli == nil {
		return nil, ErrDisconnected
	}
	return cli.DecryptPollVote(ctx, evt)
}

func (w *whatsmeowClient) rebuildClientLocked() {
	if w.container == nil {
		return
	}
	device := w.container.NewDevice()
	cli := whatsmeow.NewClient(device, waLog.Noop)
	w.device = device
	w.cli = cli
	w.attachEventHandler(cli)
}

func (w *whatsmeowClient) SetEventHandler(fn func(any)) {
	w.mu.Lock()
	w.eventHandler = fn
	w.mu.Unlock()
}

func (w *whatsmeowClient) Close() error {
	w.CancelAuth()
	if cli := w.currentClient(); cli != nil {
		cli.Disconnect()
	}
	// Do NOT call container.Close() on the shared SQLCipher *sql.DB.
	// Runtime closes db after disconnecting waClient.
	return nil
}

func (w *whatsmeowClient) Connect(ctx context.Context) error {
	cli := w.currentClient()
	if cli == nil {
		return ErrDisconnected
	}
	if cli.IsConnected() {
		return nil
	}
	return cli.Connect()
}

func (w *whatsmeowClient) IsConnected() bool {
	cli := w.currentClient()
	return cli != nil && cli.IsConnected()
}

func (w *whatsmeowClient) IsLoggedIn() bool {
	cli := w.currentClient()
	return cli != nil && cli.Store != nil && cli.Store.ID != nil
}

func (w *whatsmeowClient) StartQRLogin(ctx context.Context) (QRLoginState, error) {
	// Repeated starts must not cancel a live QR channel. WhatsApp rotates its
	// codes on that channel, including while the first code is still pending.
	w.mu.Lock()
	if w.qrCancel != nil && w.qrState.Status == "awaiting_qr" {
		st := w.qrState
		w.mu.Unlock()
		log.Printf("whatsapp QR: reusing active session, expires_at=%d", st.ExpiresAt)
		return st, nil
	}
	w.mu.Unlock()
	w.CancelAuth()
	cli := w.currentClient()
	if cli == nil {
		return QRLoginState{}, ErrDisconnected
	}
	qrCtx, cancel := context.WithCancel(context.Background())
	qrChan, err := cli.GetQRChannel(qrCtx)
	if err != nil {
		cancel()
		return QRLoginState{}, err
	}
	w.mu.Lock()
	w.qrCancel = cancel
	w.qrGen++
	myGen := w.qrGen
	w.pairedUser = nil
	w.qrState = QRLoginState{Status: "awaiting_qr"}
	w.mu.Unlock()

	if !cli.IsConnected() {
		if err := cli.Connect(); err != nil {
			cancel()
			w.mu.Lock()
			if w.qrGen == myGen {
				w.qrCancel = nil
				w.qrState = QRLoginState{Status: "idle"}
			}
			w.mu.Unlock()
			return QRLoginState{}, err
		}
	}

	firstCode := make(chan QRLoginState, 1)
	go func() {
		sent := false
		for evt := range qrChan {
			st := QRLoginState{}
			switch evt.Event {
			case "code":
				log.Printf("whatsapp QR: code event, generation=%d timeout=%s", myGen, evt.Timeout)
				st = QRLoginState{
					Status:    "awaiting_qr",
					QRCode:    evt.Code,
					ExpiresAt: time.Now().Add(evt.Timeout).Unix(),
				}
			case "success":
				st = QRLoginState{Status: "connected"}
			case "timeout":
				log.Printf("whatsapp QR: session timeout, generation=%d", myGen)
				st = QRLoginState{Status: "timeout", Error: "QR code expired"}
			default:
				if evt.Error != nil {
					st = QRLoginState{Status: "error", Error: evt.Error.Error()}
				} else {
					st = QRLoginState{Status: evt.Event}
				}
			}
			w.mu.Lock()
			if w.qrGen == myGen && w.pairedUser == nil {
				w.qrState = st
			}
			w.mu.Unlock()
			if !sent {
				sent = true
				firstCode <- st
			}
		}
		w.mu.Lock()
		if w.qrGen == myGen && w.pairedUser == nil && w.qrState.Status == "awaiting_qr" {
			w.qrState = QRLoginState{Status: "timeout", Error: "QR session ended"}
		}
		w.mu.Unlock()
		if !sent {
			firstCode <- QRLoginState{Status: "idle"}
		}
	}()

	select {
	case st := <-firstCode:
		return st, nil
	case <-ctx.Done():
		return QRLoginState{Status: "awaiting_qr"}, nil
	case <-time.After(15 * time.Second):
		return QRLoginState{Status: "awaiting_qr"}, nil
	}
}

func (w *whatsmeowClient) PollQRLogin(_ context.Context) (QRLoginState, *AuthUser, error) {
	w.mu.Lock()
	st := w.qrState
	user := w.pairedUser
	w.mu.Unlock()
	if user != nil {
		u := *user
		return QRLoginState{Status: "connected"}, &u, nil
	}
	if cli := w.loggedInClient(); cli != nil {
		self := authUserFromClient(cli)
		return QRLoginState{Status: "connected"}, &self, nil
	}
	return st, nil, nil
}

func (w *whatsmeowClient) PairPhone(ctx context.Context, phone string, showPushNotification bool) (string, int64, error) {
	w.CancelAuth()
	cli := w.currentClient()
	if cli == nil {
		return "", 0, ErrDisconnected
	}
	qrCtx, cancel := context.WithCancel(context.Background())
	qrChan, err := cli.GetQRChannel(qrCtx)
	if err != nil {
		cancel()
		return "", 0, err
	}
	w.mu.Lock()
	w.qrCancel = cancel
	w.qrGen++
	myGen := w.qrGen
	w.pairedUser = nil
	w.qrState = QRLoginState{Status: "awaiting_pair_code"}
	w.mu.Unlock()

	if !cli.IsConnected() {
		if err := cli.Connect(); err != nil {
			cancel()
			w.mu.Lock()
			if w.qrGen == myGen {
				w.qrCancel = nil
				w.qrState = QRLoginState{Status: "idle"}
			}
			w.mu.Unlock()
			return "", 0, err
		}
	}

	// Wait for the first QR item ("code") so the websocket handshake is complete before PairPhone.
	type qrReady struct {
		err error
		at  time.Time
	}
	ready := make(chan qrReady, 1)
	go func() {
		signaled := false
		for evt := range qrChan {
			if !signaled {
				if evt.Event == "code" {
					signaled = true
					ready <- qrReady{at: time.Now()}
				} else if evt.Error != nil {
					signaled = true
					ready <- qrReady{err: evt.Error}
				} else if evt.Event == "timeout" {
					signaled = true
					ready <- qrReady{err: errors.New("pairing session timed out before code generation")}
				}
			}
			if evt.Event == "success" {
				w.mu.Lock()
				if w.qrGen == myGen {
					w.qrState = QRLoginState{Status: "connected"}
				}
				w.mu.Unlock()
			}
		}
		if !signaled {
			ready <- qrReady{err: errors.New("qr channel closed before connection established")}
		}
	}()

	var firstCodeAt time.Time
	select {
	case res := <-ready:
		if res.err != nil {
			w.CancelAuth()
			return "", 0, res.err
		}
		firstCodeAt = res.at
	case <-ctx.Done():
		w.CancelAuth()
		return "", 0, ctx.Err()
	case <-time.After(15 * time.Second):
		w.CancelAuth()
		return "", 0, errors.New("timed out waiting for WhatsApp pairing handshake")
	}

	if qrCtx.Err() != nil || w.currentClient() != cli || !w.isQRGenCurrent(myGen) {
		return "", 0, ErrDisconnected
	}

	code, err := cli.PairPhone(ctx, phone, showPushNotification, whatsmeow.PairClientMacOS, pairClientDisplayName)
	if err != nil {
		w.CancelAuth()
		return "", 0, err
	}
	// Login websocket closes ~160s after the QR codes start (whatsmeow/pair-code.go).
	expiresAt := firstCodeAt.Add(pairCodeLifetime).Unix()
	if maxExp := time.Now().Add(pairCodeLifetime).Unix(); expiresAt > maxExp {
		expiresAt = maxExp
	}
	return code, expiresAt, nil
}

func (w *whatsmeowClient) CancelAuth() {
	w.mu.Lock()
	cancel := w.qrCancel
	w.qrCancel = nil
	w.qrGen++
	w.qrState = QRLoginState{Status: "idle"}
	w.pairedUser = nil
	cli := w.cli
	loggedIn := cli != nil && cli.Store != nil && cli.Store.ID != nil
	if cli != nil && !loggedIn && w.device != nil {
		// A canceled QR channel may disconnect asynchronously. Isolate the next attempt.
		replacement := whatsmeow.NewClient(w.device, waLog.Noop)
		w.cli = replacement
		w.attachEventHandler(replacement)
	}
	w.mu.Unlock()
	if cancel != nil {
		cancel()
	}
	if cli != nil && !loggedIn {
		cli.Disconnect()
	}
}

func (w *whatsmeowClient) LogOut(ctx context.Context) error {
	w.CancelAuth()
	w.mu.Lock()
	cli := w.cli
	dev := w.device
	var adJID, nonADJID string
	if cli != nil && cli.Store != nil && cli.Store.ID != nil {
		adJID = cli.Store.ID.String()
		nonADJID = cli.Store.ID.ToNonAD().String()
	}
	w.mu.Unlock()

	if cli != nil && cli.Store != nil && cli.Store.ID != nil {
		_ = cli.Logout(ctx)
	}
	if cli != nil {
		cli.Disconnect()
	}
	if dev != nil && dev.ID != nil {
		// Use a fresh context so an expired caller ctx cannot leave the device row behind.
		delCtx, delCancel := context.WithTimeout(context.Background(), 5*time.Second)
		_ = dev.Delete(delCtx)
		delCancel()
	}
	if w.db != nil {
		if adJID != "" {
			deletePrivacyTokensForJID(w.db, adJID)
		}
		if nonADJID != "" && nonADJID != adJID {
			deletePrivacyTokensForJID(w.db, nonADJID)
		}
	}

	w.mu.Lock()
	if w.cli == cli {
		w.qrCancel = nil
		w.qrGen++
		w.qrState = QRLoginState{Status: "idle"}
		w.pairedUser = nil
		w.rebuildClientLocked()
	}
	w.mu.Unlock()
	return nil
}

func authUserFromClient(cli *whatsmeow.Client) AuthUser {
	jid := cli.Store.ID.ToNonAD()
	lid := cli.Store.LID.ToNonAD()
	name := cli.Store.PushName
	if name == "" {
		name = cli.Store.BusinessName
	}
	return AuthUser{
		AccountID:   jid.String(),
		JID:         jid.String(),
		LID:         lid.String(),
		Phone:       phoneFromJID(jid.String()),
		DisplayName: name,
		PushName:    cli.Store.PushName,
	}
}

func (w *whatsmeowClient) GetSelf(_ context.Context) (AuthUser, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return AuthUser{}, ErrNotAuthenticated
	}
	return authUserFromClient(cli), nil
}

func (w *whatsmeowClient) RequestHistorySync(ctx context.Context, req HistoryRequest) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	chatJID, err := parseTargetJID(req.ThreadID)
	if err != nil {
		return err
	}
	count := req.Count
	if count <= 0 {
		count = 50
	}
	lastInfo := &types.MessageInfo{
		MessageSource: types.MessageSource{
			Chat:     chatJID,
			IsFromMe: req.FromMe,
		},
		ID:        req.OldestMessageID,
		Timestamp: time.Unix(req.OldestMessageTimestamp, 0),
	}
	msg := cli.BuildHistorySyncRequest(lastInfo, count)
	_, err = cli.SendPeerMessage(ctx, msg)
	return err
}

func normalizePhoneForLookup(phone string) string {
	s := strings.TrimSpace(phone)
	var b strings.Builder
	for _, r := range s {
		if r >= '0' && r <= '9' {
			b.WriteRune(r)
		}
	}
	digits := b.String()
	if digits == "" {
		return s
	}
	return "+" + digits
}

func (w *whatsmeowClient) CheckOnWhatsApp(ctx context.Context, phones []string) ([]NumberCheckResult, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return nil, ErrNotAuthenticated
	}
	normalized := make([]string, 0, len(phones))
	for _, p := range phones {
		normalized = append(normalized, normalizePhoneForLookup(p))
	}
	res, err := cli.IsOnWhatsApp(ctx, normalized)
	if err != nil {
		return nil, err
	}
	out := make([]NumberCheckResult, 0, len(res))
	for _, r := range res {
		out = append(out, NumberCheckResult{
			Query:       r.Query,
			JID:         r.JID.ToNonAD().String(),
			IsIn:        r.IsIn,
			PhoneNumber: r.PhoneNumber.ToNonAD().String(),
		})
	}
	return out, nil
}

func (w *whatsmeowClient) ResolveIdentity(ctx context.Context, rawJID string) (IdentityResolveResponse, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return IdentityResolveResponse{}, ErrNotAuthenticated
	}
	jid, err := parseTargetJID(rawJID)
	if err != nil {
		return IdentityResolveResponse{}, err
	}
	resp := IdentityResolveResponse{Input: rawJID, JID: jid.ToNonAD().String()}
	if jid.Server == types.HiddenUserServer {
		resp.LID = jid.ToNonAD().String()
		if pn, err := cli.Store.LIDs.GetPNForLID(ctx, jid); err == nil && !pn.IsEmpty() {
			resp.JID = pn.ToNonAD().String()
			resp.Phone = phoneFromJID(resp.JID)
		}
	} else {
		resp.Phone = phoneFromJID(resp.JID)
		if lid, err := cli.Store.LIDs.GetLIDForPN(ctx, jid); err == nil && !lid.IsEmpty() {
			resp.LID = lid.ToNonAD().String()
		}
	}
	return resp, nil
}

func (w *whatsmeowClient) GetLinkedDevices(ctx context.Context) ([]LinkedDevice, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return nil, ErrNotAuthenticated
	}
	self := cli.Store.ID.ToNonAD()
	devices, err := cli.GetUserDevicesContext(ctx, []types.JID{self})
	if err != nil {
		return nil, err
	}
	out := make([]LinkedDevice, 0, len(devices))
	for _, d := range devices {
		out = append(out, LinkedDevice{
			JID:      d.String(),
			DeviceID: d.Device,
			User:     d.User,
			Server:   d.Server,
		})
	}
	return out, nil
}

func (w *whatsmeowClient) SendMessage(ctx context.Context, threadID string, req SendMessageRequest) (Message, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return Message{}, ErrNotAuthenticated
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return Message{}, err
	}
	// Regular @broadcast list sending is explicitly unsupported in WhatsApp companion protocol.
	if to.Server == types.BroadcastServer && to != types.StatusBroadcastJID {
		return Message{}, fmt.Errorf("%w: sending to regular @broadcast lists is receive-only", ErrUnsupported)
	}

	if req.ViewOnce {
		mt := strings.ToLower(req.MediaType)
		if mt == "" {
			mt = mediaTypeFromMIME(req.MimeType)
		}
		if req.MediaBase64 == "" || (mt != "image" && mt != "video" && mt != "audio") || req.IsVideoNote {
			return Message{}, fmt.Errorf("%w: view-once is only supported for image, video, and audio messages", ErrInvalidInput)
		}
	}

	msg, mediaHandle, err := w.buildOutgoingMessage(ctx, cli, to, req)
	if err != nil {
		return Message{}, err
	}
	if req.ViewOnce {
		msg = &waE2E.Message{ViewOnceMessageV2: &waE2E.FutureProofMessage{Message: msg}}
	}
	id := cli.GenerateMessageID()
	extra := whatsmeow.SendRequestExtra{ID: id, MediaHandle: mediaHandle}
	resp, err := cli.SendMessage(ctx, to, msg, extra)
	if err != nil {
		if errors.Is(err, whatsmeow.ErrBroadcastListUnsupported) {
			return Message{}, fmt.Errorf("%w: %v", ErrUnsupported, err)
		}
		return Message{}, err
	}
	self := cli.Store.ID.ToNonAD()
	info := types.MessageInfo{
		MessageSource: types.MessageSource{Chat: to, Sender: self, IsFromMe: true, IsGroup: to.Server == types.GroupServer},
		ID:            resp.ID,
		Timestamp:     resp.Timestamp,
	}
	dto, secret, opts := protoToMessage(info, msg)
	dto.Status = "sent"
	if w.db != nil {
		raw, _ := proto.Marshal(msg)
		_ = upsertMessage(w.db, self.String(), dto, secret, opts, raw)
	}
	return dto, nil
}

func (w *whatsmeowClient) buildOutgoingMessage(ctx context.Context, cli *whatsmeow.Client, to types.JID, req SendMessageRequest) (*waE2E.Message, string, error) {
	isNewsletter := to.Server == types.NewsletterServer
	acct := ""
	if cli != nil && cli.Store != nil && cli.Store.ID != nil {
		acct = cli.Store.ID.ToNonAD().String()
	}
	ctxInfo := buildContextInfo(w.db, acct, to.ToNonAD().String(), req)

	if req.Location != nil {
		return &waE2E.Message{LocationMessage: &waE2E.LocationMessage{
			DegreesLatitude:  proto.Float64(req.Location.Latitude),
			DegreesLongitude: proto.Float64(req.Location.Longitude),
			Name:             proto.String(req.Location.Name),
			Address:          proto.String(req.Location.Address),
			URL:              proto.String(req.Location.URL),
			IsLive:           proto.Bool(req.Location.IsLive),
			Comment:          proto.String(req.Location.Comment),
			ContextInfo:      ctxInfo,
		}}, "", nil
	}
	if len(req.Contacts) == 1 {
		c := req.Contacts[0]
		return &waE2E.Message{ContactMessage: &waE2E.ContactMessage{
			DisplayName: proto.String(c.DisplayName),
			Vcard:       proto.String(c.VCard),
			ContextInfo: ctxInfo,
		}}, "", nil
	}
	if len(req.Contacts) > 1 {
		items := make([]*waE2E.ContactMessage, 0, len(req.Contacts))
		for _, c := range req.Contacts {
			items = append(items, &waE2E.ContactMessage{
				DisplayName: proto.String(c.DisplayName),
				Vcard:       proto.String(c.VCard),
			})
		}
		return &waE2E.Message{ContactsArrayMessage: &waE2E.ContactsArrayMessage{
			DisplayName: proto.String(fmt.Sprintf("%d contacts", len(items))),
			Contacts:    items,
			ContextInfo: ctxInfo,
		}}, "", nil
	}
	if req.Event != nil {
		return &waE2E.Message{EventMessage: &waE2E.EventMessage{
			Name:        proto.String(req.Event.Name),
			Description: proto.String(req.Event.Description),
			StartTime:   proto.Int64(req.Event.StartTime),
			EndTime:     proto.Int64(req.Event.EndTime),
			JoinLink:    proto.String(req.Event.JoinLink),
			IsCanceled:  proto.Bool(req.Event.IsCanceled),
			ContextInfo: ctxInfo,
		}}, "", nil
	}
	if req.MediaBase64 != "" {
		raw, err := base64.StdEncoding.DecodeString(req.MediaBase64)
		if err != nil {
			return nil, "", fmt.Errorf("%w: invalid mediaBase64", ErrInvalidInput)
		}
		mimeType := req.MimeType
		if mimeType == "" {
			mimeType = http.DetectContentType(raw)
		}
		mediaType := strings.ToLower(req.MediaType)
		if mediaType == "" {
			mediaType = mediaTypeFromMIME(mimeType)
		}
		waMediaType := whatsmeow.MediaDocument
		switch mediaType {
		case "image":
			waMediaType = whatsmeow.MediaImage
		case "video":
			waMediaType = whatsmeow.MediaVideo
		case "audio":
			waMediaType = whatsmeow.MediaAudio
		case "sticker":
			waMediaType = whatsmeow.MediaImage
		}
		var up whatsmeow.UploadResponse
		if isNewsletter {
			up, err = cli.UploadNewsletter(ctx, raw, waMediaType)
		} else {
			up, err = cli.Upload(ctx, raw, waMediaType)
		}
		if err != nil {
			return nil, "", err
		}
		if mimeType == "" {
			mimeType = "application/octet-stream"
		}
		var mediaKey, fileEncSHA256 []byte
		var mediaHandle string
		if isNewsletter {
			// Newsletter uploads are unencrypted and require SendRequestExtra.MediaHandle.
			mediaHandle = up.Handle
		} else {
			mediaKey = up.MediaKey
			fileEncSHA256 = up.FileEncSHA256
		}
		switch mediaType {
		case "image":
			return &waE2E.Message{ImageMessage: &waE2E.ImageMessage{
				Caption:       proto.String(req.Caption),
				Mimetype:      proto.String(mimeType),
				URL:           proto.String(up.URL),
				DirectPath:    proto.String(up.DirectPath),
				MediaKey:      mediaKey,
				FileEncSHA256: fileEncSHA256,
				FileSHA256:    up.FileSHA256,
				FileLength:    proto.Uint64(up.FileLength),
				ContextInfo:   ctxInfo,
			}}, mediaHandle, nil
		case "video":
			vm := &waE2E.VideoMessage{
				Caption:       proto.String(req.Caption),
				Mimetype:      proto.String(mimeType),
				URL:           proto.String(up.URL),
				DirectPath:    proto.String(up.DirectPath),
				MediaKey:      mediaKey,
				FileEncSHA256: fileEncSHA256,
				FileSHA256:    up.FileSHA256,
				FileLength:    proto.Uint64(up.FileLength),
				ContextInfo:   ctxInfo,
			}
			if req.IsVideoNote {
				return &waE2E.Message{PtvMessage: vm}, mediaHandle, nil
			}
			return &waE2E.Message{VideoMessage: vm}, mediaHandle, nil
		case "audio":
			return &waE2E.Message{AudioMessage: &waE2E.AudioMessage{
				Mimetype:      proto.String(mimeType),
				URL:           proto.String(up.URL),
				DirectPath:    proto.String(up.DirectPath),
				MediaKey:      mediaKey,
				FileEncSHA256: fileEncSHA256,
				FileSHA256:    up.FileSHA256,
				FileLength:    proto.Uint64(up.FileLength),
				PTT:           proto.Bool(req.IsVoiceNote),
				ContextInfo:   ctxInfo,
			}}, mediaHandle, nil
		case "sticker":
			return &waE2E.Message{StickerMessage: &waE2E.StickerMessage{
				Mimetype:      proto.String(mimeType),
				URL:           proto.String(up.URL),
				DirectPath:    proto.String(up.DirectPath),
				MediaKey:      mediaKey,
				FileEncSHA256: fileEncSHA256,
				FileSHA256:    up.FileSHA256,
				FileLength:    proto.Uint64(up.FileLength),
				ContextInfo:   ctxInfo,
			}}, mediaHandle, nil
		default:
			return &waE2E.Message{DocumentMessage: &waE2E.DocumentMessage{
				Title:         proto.String(req.FileName),
				FileName:      proto.String(req.FileName),
				Caption:       proto.String(req.Caption),
				Mimetype:      proto.String(mimeType),
				URL:           proto.String(up.URL),
				DirectPath:    proto.String(up.DirectPath),
				MediaKey:      mediaKey,
				FileEncSHA256: fileEncSHA256,
				FileSHA256:    up.FileSHA256,
				FileLength:    proto.Uint64(up.FileLength),
				ContextInfo:   ctxInfo,
			}}, mediaHandle, nil
		}
	}

	if req.Text == "" {
		return nil, "", fmt.Errorf("%w: text, media, location, contacts, or event is required", ErrInvalidInput)
	}
	if ctxInfo != nil {
		return &waE2E.Message{ExtendedTextMessage: &waE2E.ExtendedTextMessage{
			Text:        proto.String(req.Text),
			ContextInfo: ctxInfo,
		}}, "", nil
	}
	return &waE2E.Message{Conversation: proto.String(req.Text)}, "", nil
}

func buildContextInfo(db *sql.DB, acct, threadID string, req SendMessageRequest) *waE2E.ContextInfo {
	if req.ReplyToID == "" && len(req.Mentions) == 0 && req.EphemeralSeconds == 0 {
		return nil
	}
	ci := &waE2E.ContextInfo{}
	if req.ReplyToID != "" {
		ci.StanzaID = proto.String(req.ReplyToID)
		if db != nil && acct != "" && threadID != "" {
			if quoted, _, _, rawBytes, ok, err := getMessage(db, acct, threadID, req.ReplyToID); err == nil && ok {
				participant := quoted.SenderID
				if quoted.IsOutgoing {
					participant = acct
				} else if participant == "" {
					participant = quoted.SenderLID
				}
				if participant != "" {
					if j, parseErr := parseTargetJID(participant); parseErr == nil {
						ci.Participant = proto.String(j.ToNonAD().String())
					} else {
						ci.Participant = proto.String(participant)
					}
				}
				if !quoted.ViewOnceUnavailable {
					if len(rawBytes) > 0 {
						var qm waE2E.Message
						if proto.Unmarshal(rawBytes, &qm) == nil {
							if inner := unwrapMessage(&qm); inner != nil {
								ci.QuotedMessage = proto.Clone(inner).(*waE2E.Message)
							}
						}
					} else if quoted.Text != "" {
						ci.QuotedMessage = &waE2E.Message{Conversation: proto.String(quoted.Text)}
					}
				}
			}
		}
	}
	if len(req.Mentions) > 0 {
		ci.MentionedJID = req.Mentions
	}
	if req.EphemeralSeconds > 0 {
		ci.Expiration = proto.Uint32(uint32(req.EphemeralSeconds))
	}
	return ci
}

func (w *whatsmeowClient) EditMessage(ctx context.Context, threadID, msgID, text string) (Message, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return Message{}, ErrNotAuthenticated
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return Message{}, err
	}
	content := &waE2E.Message{Conversation: proto.String(text)}
	editMsg := cli.BuildEdit(to, msgID, content)
	resp, err := cli.SendMessage(ctx, to, editMsg)
	if err != nil {
		return Message{}, err
	}
	return Message{
		ID:         msgID,
		ThreadID:   threadID,
		SenderID:   cli.Store.ID.ToNonAD().String(),
		IsOutgoing: true,
		Timestamp:  resp.Timestamp.Unix(),
		Text:       text,
		IsEdited:   true,
	}, nil
}

func (w *whatsmeowClient) DeleteMessage(ctx context.Context, threadID, msgID string, forEveryone bool) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	if !forEveryone {
		// Local delete-for-me only (BuildDeleteForMe is not exported in whatsmeow appstate).
		return nil
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return err
	}
	revokeMsg, err := w.buildRevokeFor(cli, threadID, msgID)
	if err != nil {
		return err
	}
	_, err = cli.SendMessage(ctx, to, revokeMsg)
	return err
}

// buildRevokeFor builds a revoke for threadID/msgID using the stored sender so that
// group admins can revoke other members' messages.
func (w *whatsmeowClient) buildRevokeFor(cli *whatsmeow.Client, threadID, msgID string) (*waE2E.Message, error) {
	to, err := parseTargetJID(threadID)
	if err != nil {
		return nil, err
	}
	_, sender, fromMe, err := w.resolveMessageTarget(cli, threadID, msgID)
	if err != nil {
		return nil, err
	}
	if fromMe {
		sender = types.EmptyJID
	}
	return cli.BuildRevoke(to, sender, msgID), nil
}

func (w *whatsmeowClient) resolveMessageTarget(cli *whatsmeow.Client, threadID, msgID string) (Message, types.JID, bool, error) {
	acct := cli.Store.ID.ToNonAD().String()
	m, _, _, _, ok, err := getMessage(w.db, acct, threadID, msgID)
	if err != nil {
		return Message{}, types.EmptyJID, false, err
	}
	if !ok {
		return Message{}, types.EmptyJID, false, ErrNotFound
	}
	sender := types.EmptyJID
	if m.IsOutgoing {
		sender = cli.Store.ID.ToNonAD()
	} else if m.SenderID != "" {
		if j, parseErr := parseTargetJID(m.SenderID); parseErr == nil {
			sender = j.ToNonAD()
		}
	} else if m.SenderLID != "" {
		if j, parseErr := parseTargetJID(m.SenderLID); parseErr == nil {
			sender = j.ToNonAD()
		}
	}
	return m, sender, m.IsOutgoing, nil
}

func buildTargetMessageKey(chat, sender types.JID, id string, fromMe bool) *waCommon.MessageKey {
	key := &waCommon.MessageKey{
		RemoteJID: proto.String(chat.String()),
		FromMe:    proto.Bool(fromMe),
		ID:        proto.String(id),
	}
	if !fromMe && !sender.IsEmpty() && chat.Server != types.DefaultUserServer && chat.Server != types.HiddenUserServer {
		key.Participant = proto.String(sender.ToNonAD().String())
	}
	return key
}

func (w *whatsmeowClient) ReactMessage(ctx context.Context, threadID, msgID, emoji string) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return err
	}
	_, sender, fromMe, err := w.resolveMessageTarget(cli, threadID, msgID)
	if err != nil {
		return err
	}
	msg := &waE2E.Message{
		ReactionMessage: &waE2E.ReactionMessage{
			Key:               buildTargetMessageKey(to, sender, msgID, fromMe),
			Text:              proto.String(emoji),
			SenderTimestampMS: proto.Int64(time.Now().UnixMilli()),
		},
	}
	_, err = cli.SendMessage(ctx, to, msg)
	return err
}

func (w *whatsmeowClient) StarMessage(ctx context.Context, threadID, msgID string, starred bool) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return err
	}
	_, sender, fromMe, err := w.resolveMessageTarget(cli, threadID, msgID)
	if err != nil {
		return err
	}
	patch := appstate.BuildStar(to, sender, msgID, fromMe, starred)
	return cli.SendAppState(ctx, patch)
}

func (w *whatsmeowClient) KeepMessage(ctx context.Context, threadID, msgID string, keep bool) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return err
	}
	_, sender, fromMe, err := w.resolveMessageTarget(cli, threadID, msgID)
	if err != nil {
		return err
	}
	keepType := waE2E.KeepType_UNDO_KEEP_FOR_ALL
	if keep {
		keepType = waE2E.KeepType_KEEP_FOR_ALL
	}
	msg := &waE2E.Message{
		KeepInChatMessage: &waE2E.KeepInChatMessage{
			Key:         buildTargetMessageKey(to, sender, msgID, fromMe),
			KeepType:    keepType.Enum(),
			TimestampMS: proto.Int64(time.Now().UnixMilli()),
		},
	}
	_, err = cli.SendMessage(ctx, to, msg)
	return err
}

func messageHasMedia(msg *waE2E.Message) bool {
	if msg == nil {
		return false
	}
	inner := unwrapMessage(msg)
	return inner.ImageMessage != nil ||
		inner.VideoMessage != nil ||
		inner.PtvMessage != nil ||
		inner.AudioMessage != nil ||
		inner.DocumentMessage != nil ||
		inner.StickerMessage != nil
}

func markMessageForwarded(msg *waE2E.Message) *waE2E.Message {
	if msg == nil {
		return nil
	}
	rawInner := unwrapMessage(msg)
	if rawInner == nil {
		return nil
	}
	inner := proto.Clone(rawInner).(*waE2E.Message)
	if conv := inner.GetConversation(); conv != "" && inner.ExtendedTextMessage == nil {
		inner = &waE2E.Message{
			ExtendedTextMessage: &waE2E.ExtendedTextMessage{
				Text: proto.String(conv),
			},
		}
	}
	applyCtx := func(ci **waE2E.ContextInfo) {
		var next waE2E.ContextInfo
		if *ci != nil {
			next.ForwardingScore = (*ci).ForwardingScore
		}
		score := next.GetForwardingScore() + 1
		next.ForwardingScore = proto.Uint32(score)
		next.IsForwarded = proto.Bool(true)
		// Explicitly omit old StanzaID, Participant, QuotedMessage, MentionedJID.
		*ci = &next
	}
	switch {
	case inner.ExtendedTextMessage != nil:
		applyCtx(&inner.ExtendedTextMessage.ContextInfo)
	case inner.ImageMessage != nil:
		inner.ImageMessage.ViewOnce = nil
		applyCtx(&inner.ImageMessage.ContextInfo)
	case inner.VideoMessage != nil:
		inner.VideoMessage.ViewOnce = nil
		applyCtx(&inner.VideoMessage.ContextInfo)
	case inner.PtvMessage != nil:
		inner.PtvMessage.ViewOnce = nil
		applyCtx(&inner.PtvMessage.ContextInfo)
	case inner.AudioMessage != nil:
		inner.AudioMessage.ViewOnce = nil
		applyCtx(&inner.AudioMessage.ContextInfo)
	case inner.DocumentMessage != nil:
		applyCtx(&inner.DocumentMessage.ContextInfo)
	case inner.StickerMessage != nil:
		applyCtx(&inner.StickerMessage.ContextInfo)
	case inner.LocationMessage != nil:
		applyCtx(&inner.LocationMessage.ContextInfo)
	case inner.ContactMessage != nil:
		applyCtx(&inner.ContactMessage.ContextInfo)
	case inner.ContactsArrayMessage != nil:
		applyCtx(&inner.ContactsArrayMessage.ContextInfo)
	case inner.EventMessage != nil:
		applyCtx(&inner.EventMessage.ContextInfo)
	}
	return inner
}

func (w *whatsmeowClient) ForwardMessages(ctx context.Context, threadID string, req ForwardRequest) ([]Message, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return nil, ErrNotAuthenticated
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return nil, err
	}
	if to.Server == types.BroadcastServer && to != types.StatusBroadcastJID {
		return nil, ErrUnsupported
	}
	fromIsNewsletter := strings.HasSuffix(strings.TrimSpace(req.FromThreadID), "@newsletter")
	toIsNewsletter := to.Server == types.NewsletterServer

	out := make([]Message, 0, len(req.MessageIDs))
	acct := cli.Store.ID.ToNonAD().String()
	for _, msgID := range req.MessageIDs {
		orig, _, _, rawBytes, ok, err := getMessage(w.db, acct, req.FromThreadID, msgID)
		if err != nil || !ok {
			continue
		}
		if orig.ViewOnceUnavailable || orig.MessageType == "view_once_unavailable" || (orig.IsViewOnce && len(rawBytes) == 0) {
			return out, fmt.Errorf("%w: cannot forward unavailable view-once message", ErrViewOnceUnavailable)
		}
		var fwdMsg *waE2E.Message
		if len(rawBytes) > 0 {
			var parsed waE2E.Message
			if err := proto.Unmarshal(rawBytes, &parsed); err == nil {
				fwdMsg = &parsed
			}
		}
		if fwdMsg == nil {
			fwdMsg = &waE2E.Message{Conversation: proto.String(orig.Text)}
		}
		if fromIsNewsletter != toIsNewsletter && messageHasMedia(fwdMsg) {
			return out, fmt.Errorf("%w: cross-forwarding media between newsletters and encrypted chats is not supported", ErrUnsupported)
		}
		fwdMsg = markMessageForwarded(fwdMsg)
		resp, err := cli.SendMessage(ctx, to, fwdMsg)
		if err != nil {
			return out, err
		}
		orig.ID = resp.ID
		orig.ThreadID = threadID
		orig.IsOutgoing = true
		orig.IsViewOnce = false
		orig.Timestamp = resp.Timestamp.Unix()
		orig.Status = "sent"
		orig.ReplyToID = ""
		orig.Mentions = nil
		if w.db != nil {
			raw, _ := proto.Marshal(fwdMsg)
			_ = upsertMessage(w.db, acct, orig, nil, nil, raw)
		}
		out = append(out, orig)
	}
	return out, nil
}

func (w *whatsmeowClient) MarkRead(ctx context.Context, threadID string, req ReadRequest) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return err
	}
	now := time.Now()
	if len(req.MessageIDs) > 0 {
		receiptType := types.ReceiptTypeRead
		if req.Played {
			receiptType = types.ReceiptTypePlayed
		}
		if to.Server == types.GroupServer {
			acct := cli.Store.ID.ToNonAD().String()
			bySender := make(map[string][]types.MessageID)
			senderOrder := make([]string, 0)
			for _, id := range req.MessageIDs {
				m, _, _, _, ok, _ := getMessage(w.db, acct, threadID, id)
				if !ok || m.IsOutgoing || m.SenderID == "" {
					continue
				}
				if _, exists := bySender[m.SenderID]; !exists {
					senderOrder = append(senderOrder, m.SenderID)
				}
				bySender[m.SenderID] = append(bySender[m.SenderID], types.MessageID(id))
			}
			for _, senderStr := range senderOrder {
				senderJID, err := parseTargetJID(senderStr)
				if err != nil {
					continue
				}
				if err := cli.MarkRead(ctx, bySender[senderStr], now, to, senderJID.ToNonAD(), receiptType); err != nil {
					return err
				}
			}
		} else {
			if err := cli.MarkRead(ctx, req.MessageIDs, now, to, types.EmptyJID, receiptType); err != nil {
				return err
			}
		}
	}
	if req.Played {
		// Do not mark the whole chat read when only sending a played receipt.
		return nil
	}
	patch := appstate.BuildMarkChatAsRead(to, true, now, nil)
	return cli.SendAppState(ctx, patch)
}

func (w *whatsmeowClient) SendTyping(ctx context.Context, threadID string, req TypingRequest) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return err
	}
	state := types.ChatPresencePaused
	if req.Typing {
		state = types.ChatPresenceComposing
	}
	media := types.ChatPresenceMediaText
	if req.Media == "audio" {
		media = types.ChatPresenceMediaAudio
	}
	return cli.SendChatPresence(ctx, to, state, media)
}

func (w *whatsmeowClient) DownloadMedia(ctx context.Context, threadID, msgID string) (MediaDownload, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return MediaDownload{}, ErrNotAuthenticated
	}
	acct := cli.Store.ID.ToNonAD().String()
	m, _, _, rawBytes, ok, err := getMessage(w.db, acct, threadID, msgID)
	if err != nil || !ok {
		return MediaDownload{}, ErrNotFound
	}
	if m.ViewOnceUnavailable {
		return MediaDownload{}, ErrViewOnceUnavailable
	}
	if len(rawBytes) == 0 {
		return MediaDownload{}, ErrNotFound
	}
	var parsed waE2E.Message
	if err := proto.Unmarshal(rawBytes, &parsed); err != nil {
		return MediaDownload{}, err
	}
	inner := unwrapMessage(&parsed)
	var data []byte
	if ptv := inner.GetPtvMessage(); ptv != nil {
		data, err = cli.Download(ctx, ptv)
	} else {
		data, err = cli.DownloadAny(ctx, inner)
	}
	if err != nil {
		return MediaDownload{}, err
	}
	return MediaDownload{
		Data:     data,
		MimeType: m.MimeType,
		FileName: m.FileName,
	}, nil
}

func (w *whatsmeowClient) SetMuted(ctx context.Context, threadID string, muted bool, durationSeconds int64) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return err
	}
	var dur time.Duration
	if muted && durationSeconds > 0 {
		dur = time.Duration(durationSeconds) * time.Second
	}
	return cli.SendAppState(ctx, appstate.BuildMute(to, muted, dur))
}

func (w *whatsmeowClient) SetPinned(ctx context.Context, threadID string, pinned bool) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return err
	}
	return cli.SendAppState(ctx, appstate.BuildPin(to, pinned))
}

func (w *whatsmeowClient) SetArchived(ctx context.Context, threadID string, archived bool) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return err
	}
	return cli.SendAppState(ctx, appstate.BuildArchive(to, archived, time.Now(), nil))
}

func (w *whatsmeowClient) MarkUnread(ctx context.Context, threadID string, unread bool) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return err
	}
	return cli.SendAppState(ctx, appstate.BuildMarkChatAsRead(to, !unread, time.Now(), nil))
}

func (w *whatsmeowClient) DeleteChat(ctx context.Context, threadID string) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return err
	}
	return cli.SendAppState(ctx, appstate.BuildDeleteChat(to, time.Now(), nil, false))
}

func (w *whatsmeowClient) SetChatLabel(ctx context.Context, threadID, labelID string, labeled bool) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return err
	}
	return cli.SendAppState(ctx, appstate.BuildLabelChat(to, labelID, labeled))
}

func (w *whatsmeowClient) SetDisappearingTimer(ctx context.Context, threadID string, seconds int) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	if seconds < 0 {
		return fmt.Errorf("%w: disappearing timer seconds must be non-negative", ErrInvalidInput)
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return err
	}
	return cli.SetDisappearingTimer(ctx, to, time.Duration(seconds)*time.Second, time.Now())
}

func (w *whatsmeowClient) SetDefaultDisappearingTimer(ctx context.Context, seconds int) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	if seconds < 0 {
		return fmt.Errorf("%w: default disappearing timer seconds must be non-negative", ErrInvalidInput)
	}
	return cli.SetDefaultDisappearingTimer(ctx, time.Duration(seconds)*time.Second)
}

func (w *whatsmeowClient) GetProfile(ctx context.Context, threadID string) (ProfileInfo, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return ProfileInfo{}, ErrNotAuthenticated
	}
	jid, err := parseTargetJID(threadID)
	if err != nil {
		return ProfileInfo{}, err
	}
	p := ProfileInfo{ID: jid.ToNonAD().String(), Phone: phoneFromJID(jid.ToNonAD().String())}
	if jid.Server == types.GroupServer {
		gi, err := cli.GetGroupInfo(ctx, jid)
		if err != nil {
			return p, err
		}
		p.IsGroup = true
		p.DisplayName = gi.Name
		p.Topic = gi.Topic
		p.MemberCount = len(gi.Participants)
	} else {
		info, err := cli.GetUserInfo(ctx, []types.JID{jid})
		if err == nil {
			if ui, ok := info[jid]; ok {
				p.About = ui.Status
				if !ui.LID.IsEmpty() {
					p.LID = ui.LID.ToNonAD().String()
				}
				if ui.VerifiedName != nil && ui.VerifiedName.Details != nil {
					p.BusinessName = ui.VerifiedName.Details.GetVerifiedName()
				}
			}
		}
		if c, err := cli.Store.Contacts.GetContact(ctx, jid); err == nil && c.Found {
			p.PushName = c.PushName
			if c.FullName != "" {
				p.DisplayName = c.FullName
			} else if c.PushName != "" {
				p.DisplayName = c.PushName
			}
		}
	}
	if pic, err := cli.GetProfilePictureInfo(ctx, jid, &whatsmeow.GetProfilePictureParams{Preview: false, IsCommunity: p.IsGroup && p.Topic != ""}); err == nil && pic != nil {
		p.AvatarURL = pic.URL
	} else if pic, err := cli.GetProfilePictureInfo(ctx, jid, &whatsmeow.GetProfilePictureParams{Preview: true}); err == nil && pic != nil {
		p.AvatarURL = pic.URL
	}
	return p, nil
}

func (w *whatsmeowClient) GetProfilePicture(ctx context.Context, jidStr string, preview bool, isCommunity bool, existingID string) (string, string, bool, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return "", "", false, ErrNotAuthenticated
	}
	jid, err := parseTargetJID(jidStr)
	if err != nil {
		return "", "", false, err
	}
	params := &whatsmeow.GetProfilePictureParams{
		Preview:     preview,
		IsCommunity: isCommunity,
		ExistingID:  existingID,
	}
	pic, err := cli.GetProfilePictureInfo(ctx, jid, params)
	if err != nil {
		if errors.Is(err, whatsmeow.ErrProfilePictureNotSet) || errors.Is(err, whatsmeow.ErrProfilePictureUnauthorized) {
			return "", "", true, nil
		}
		return "", "", false, err
	}
	if pic == nil {
		return "", existingID, false, nil
	}
	return pic.URL, pic.ID, false, nil
}

func (w *whatsmeowClient) GetMembers(ctx context.Context, threadID string) ([]Member, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return nil, ErrNotAuthenticated
	}
	jid, err := parseTargetJID(threadID)
	if err != nil {
		return nil, err
	}
	if jid.Server != types.GroupServer {
		return []Member{}, nil
	}
	gi, err := cli.GetGroupInfo(ctx, jid)
	if err != nil {
		return nil, err
	}
	acct := ""
	selfJID := ""
	selfLID := ""
	if cli.Store != nil {
		if cli.Store.ID != nil {
			selfJID = cli.Store.ID.ToNonAD().String()
			acct = selfJID
		}
		if !cli.Store.LID.IsEmpty() {
			selfLID = cli.Store.LID.ToNonAD().String()
		}
	}
	out := make([]Member, 0, len(gi.Participants))
	for _, p := range gi.Participants {
		primaryJID := p.JID.ToNonAD()
		pnJID := p.PhoneNumber.ToNonAD()
		lidJID := p.LID.ToNonAD()
		if pnJID.IsEmpty() && primaryJID.Server == types.DefaultUserServer {
			pnJID = primaryJID
		}
		if lidJID.IsEmpty() && primaryJID.Server == types.HiddenUserServer {
			lidJID = primaryJID
		}
		if w.db != nil && acct != "" && !lidJID.IsEmpty() && !pnJID.IsEmpty() {
			_ = upsertLIDMapping(w.db, acct, lidJID.String(), pnJID.String())
		}
		idStr := primaryJID.String()
		if !pnJID.IsEmpty() {
			idStr = pnJID.String()
		}
		m := Member{
			ID:           idStr,
			LID:          lidJID.String(),
			Phone:        phoneFromJID(pnJID.String()),
			DisplayName:  strings.TrimSpace(p.DisplayName),
			IsAdmin:      p.IsAdmin,
			IsSuperAdmin: p.IsSuperAdmin,
			IsSelf: (selfJID != "" && (idStr == selfJID || pnJID.String() == selfJID)) ||
				(selfLID != "" && lidJID.String() == selfLID),
		}
		if cli.Store != nil && cli.Store.Contacts != nil {
			seen := make(map[string]bool, 3)
			for _, candidate := range []types.JID{primaryJID, pnJID, lidJID} {
				cs := candidate.String()
				if candidate.IsEmpty() || seen[cs] {
					continue
				}
				seen[cs] = true
				c, cerr := cli.Store.Contacts.GetContact(ctx, candidate)
				if cerr != nil || !c.Found {
					continue
				}
				if m.PushName == "" && strings.TrimSpace(c.PushName) != "" {
					m.PushName = strings.TrimSpace(c.PushName)
				}
				if m.BusinessName == "" && strings.TrimSpace(c.BusinessName) != "" {
					m.BusinessName = strings.TrimSpace(c.BusinessName)
				}
				if m.DisplayName == "" {
					if fn := strings.TrimSpace(c.FullName); fn != "" {
						m.DisplayName = fn
					} else if first := strings.TrimSpace(c.FirstName); first != "" {
						m.DisplayName = first
					}
				}
			}
		}
		if m.DisplayName == "" {
			if m.BusinessName != "" {
				m.DisplayName = m.BusinessName
			} else if m.PushName != "" {
				m.DisplayName = m.PushName
			} else if m.Phone != "" {
				m.DisplayName = m.Phone
			} else {
				m.DisplayName = m.ID
			}
		}
		out = append(out, m)
	}
	return out, nil
}

func (w *whatsmeowClient) CreatePoll(ctx context.Context, threadID string, req CreatePollRequest) (Message, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return Message{}, ErrNotAuthenticated
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return Message{}, err
	}
	msg := cli.BuildPollCreation(req.Question, req.Options, req.SelectableCount)
	resp, err := cli.SendMessage(ctx, to, msg)
	if err != nil {
		return Message{}, err
	}
	self := cli.Store.ID.ToNonAD()
	info := types.MessageInfo{
		MessageSource: types.MessageSource{Chat: to, Sender: self, IsFromMe: true, IsGroup: to.Server == types.GroupServer},
		ID:            resp.ID,
		Timestamp:     resp.Timestamp,
	}
	dto, secret, opts := protoToMessage(info, msg)
	if w.db != nil {
		raw, _ := proto.Marshal(msg)
		_ = upsertMessage(w.db, self.String(), dto, secret, opts, raw)
	}
	return dto, nil
}

func (w *whatsmeowClient) VotePoll(ctx context.Context, threadID, msgID string, selectedOptions []string) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	to, err := parseTargetJID(threadID)
	if err != nil {
		return err
	}
	orig, sender, fromMe, err := w.resolveMessageTarget(cli, threadID, msgID)
	if err != nil {
		return err
	}
	pollInfo := &types.MessageInfo{
		MessageSource: types.MessageSource{
			Chat:     to,
			Sender:   sender,
			IsFromMe: fromMe,
			IsGroup:  to.Server == types.GroupServer,
		},
		ID: msgID,
	}
	voteMsg, err := cli.BuildPollVote(ctx, pollInfo, selectedOptions)
	if errors.Is(err, whatsmeow.ErrOriginalMessageSecretNotFound) && orig.SenderLID != "" {
		if lidJID, parseErr := parseTargetJID(orig.SenderLID); parseErr == nil {
			pollInfo.Sender = lidJID.ToNonAD()
			voteMsg, err = cli.BuildPollVote(ctx, pollInfo, selectedOptions)
		}
	}
	if err != nil {
		return err
	}
	_, err = cli.SendMessage(ctx, to, voteMsg)
	return err
}

func (w *whatsmeowClient) CreateGroup(ctx context.Context, req CreateGroupRequest) (Thread, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return Thread{}, ErrNotAuthenticated
	}
	jids, err := parseJIDSlice(req.Participants)
	if err != nil {
		return Thread{}, err
	}
	gi, err := cli.CreateGroup(ctx, whatsmeow.ReqCreateGroup{
		Name:         req.Name,
		Participants: jids,
	})
	if err != nil {
		return Thread{}, err
	}
	return groupInfoToThread(gi), nil
}

func (w *whatsmeowClient) UpdateGroupTopic(ctx context.Context, groupID, topic string) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	jid, err := parseTargetJID(groupID)
	if err != nil {
		return err
	}
	return cli.SetGroupTopic(ctx, jid, "", "", topic)
}

func (w *whatsmeowClient) UpdateGroupSettings(ctx context.Context, groupID string, req GroupSettingsRequest) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	jid, err := parseTargetJID(groupID)
	if err != nil {
		return err
	}
	if req.Announce != nil {
		if err := cli.SetGroupAnnounce(ctx, jid, *req.Announce); err != nil {
			return err
		}
	}
	if req.Locked != nil {
		if err := cli.SetGroupLocked(ctx, jid, *req.Locked); err != nil {
			return err
		}
	}
	if req.JoinApproval != nil {
		if err := cli.SetGroupJoinApprovalMode(ctx, jid, *req.JoinApproval); err != nil {
			return err
		}
	}
	if req.MemberAddMode != nil {
		mode := types.GroupMemberAddMode(*req.MemberAddMode)
		if mode != types.GroupMemberAddModeAdmin && mode != types.GroupMemberAddModeAllMember {
			return fmt.Errorf("%w: invalid memberAddMode %q", ErrInvalidInput, *req.MemberAddMode)
		}
		if err := cli.SetGroupMemberAddMode(ctx, jid, mode); err != nil {
			return err
		}
	}
	return nil
}

func (w *whatsmeowClient) GetGroupInviteLink(ctx context.Context, groupID string) (string, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return "", ErrNotAuthenticated
	}
	jid, err := parseTargetJID(groupID)
	if err != nil {
		return "", err
	}
	return cli.GetGroupInviteLink(ctx, jid, false)
}

func (w *whatsmeowClient) RevokeGroupInviteLink(ctx context.Context, groupID string) (string, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return "", ErrNotAuthenticated
	}
	jid, err := parseTargetJID(groupID)
	if err != nil {
		return "", err
	}
	return cli.GetGroupInviteLink(ctx, jid, true)
}

func (w *whatsmeowClient) JoinGroupWithLink(ctx context.Context, inviteLinkOrCode string) (Thread, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return Thread{}, ErrNotAuthenticated
	}
	code := extractInviteCode(inviteLinkOrCode)
	gid, err := cli.JoinGroupWithLink(ctx, code)
	if err != nil {
		return Thread{}, err
	}
	gi, err := cli.GetGroupInfo(ctx, gid)
	if err != nil {
		return Thread{ID: gid.ToNonAD().String(), Type: "group", Title: gid.ToNonAD().String()}, nil
	}
	return groupInfoToThread(gi), nil
}

func (w *whatsmeowClient) GetGroupJoinRequests(ctx context.Context, groupID string) ([]GroupJoinRequestItem, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return nil, ErrNotAuthenticated
	}
	jid, err := parseTargetJID(groupID)
	if err != nil {
		return nil, err
	}
	reqs, err := cli.GetGroupRequestParticipants(ctx, jid)
	if err != nil {
		return nil, err
	}
	out := make([]GroupJoinRequestItem, 0, len(reqs))
	for _, r := range reqs {
		out = append(out, GroupJoinRequestItem{JID: r.JID.ToNonAD().String(), RequestedAt: r.RequestedAt.Unix()})
	}
	return out, nil
}

func (w *whatsmeowClient) UpdateGroupJoinRequests(ctx context.Context, groupID string, req GroupJoinRequestsDecisionRequest) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	jid, err := parseTargetJID(groupID)
	if err != nil {
		return err
	}
	jids, err := parseJIDSlice(req.Participants)
	if err != nil {
		return err
	}
	action := whatsmeow.ParticipantChangeApprove
	if req.Action == "reject" {
		action = whatsmeow.ParticipantChangeReject
	}
	_, err = cli.UpdateGroupRequestParticipants(ctx, jid, jids, action)
	return err
}

func (w *whatsmeowClient) UpdateGroupParticipants(ctx context.Context, groupID string, req GroupParticipantsRequest) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	jid, err := parseTargetJID(groupID)
	if err != nil {
		return err
	}
	jids, err := parseJIDSlice(req.Participants)
	if err != nil {
		return err
	}
	_, err = cli.UpdateGroupParticipants(ctx, jid, jids, whatsmeow.ParticipantChange(req.Action))
	return err
}

func (w *whatsmeowClient) LeaveGroup(ctx context.Context, groupID string) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	jid, err := parseTargetJID(groupID)
	if err != nil {
		return err
	}
	return cli.LeaveGroup(ctx, jid)
}

func (w *whatsmeowClient) GetCommunities(ctx context.Context) ([]Community, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return nil, ErrNotAuthenticated
	}
	groups, err := cli.GetJoinedGroups(ctx)
	if err != nil {
		return nil, err
	}
	subCounts := make(map[string]int)
	var parents []*types.GroupInfo
	for _, g := range groups {
		if g.IsParent {
			parents = append(parents, g)
		}
		if !g.LinkedParentJID.IsEmpty() {
			subCounts[g.LinkedParentJID.ToNonAD().String()]++
		}
	}
	out := make([]Community, 0, len(parents))
	for _, g := range parents {
		id := g.JID.ToNonAD().String()
		out = append(out, Community{
			ID:            id,
			Name:          g.Name,
			Topic:         g.Topic,
			SubgroupCount: subCounts[id],
			MemberCount:   len(g.Participants),
		})
	}
	return out, nil
}

func (w *whatsmeowClient) GetCommunitySubgroups(ctx context.Context, communityID string) ([]CommunitySubgroup, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return nil, ErrNotAuthenticated
	}
	jid, err := parseTargetJID(communityID)
	if err != nil {
		return nil, err
	}
	sgs, err := cli.GetSubGroups(ctx, jid)
	if err != nil {
		return nil, err
	}
	out := make([]CommunitySubgroup, 0, len(sgs))
	for _, sg := range sgs {
		out = append(out, CommunitySubgroup{
			ID:                sg.JID.ToNonAD().String(),
			Name:              sg.Name,
			IsDefaultSubGroup: sg.IsDefaultSubGroup,
		})
	}
	return out, nil
}

func (w *whatsmeowClient) GetNewsletters(ctx context.Context) ([]Newsletter, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return nil, ErrNotAuthenticated
	}
	items, err := cli.GetSubscribedNewsletters(ctx)
	if err != nil {
		return nil, err
	}
	out := make([]Newsletter, 0, len(items))
	for _, it := range items {
		out = append(out, newsletterMetaToDTO(it))
	}
	return out, nil
}

func (w *whatsmeowClient) FollowNewsletter(ctx context.Context, id string) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	jid, err := parseTargetJID(id)
	if err != nil {
		return err
	}
	return cli.FollowNewsletter(ctx, jid)
}

func (w *whatsmeowClient) UnfollowNewsletter(ctx context.Context, id string) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	jid, err := parseTargetJID(id)
	if err != nil {
		return err
	}
	return cli.UnfollowNewsletter(ctx, jid)
}

func (w *whatsmeowClient) MuteNewsletter(ctx context.Context, id string, muted bool) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	jid, err := parseTargetJID(id)
	if err != nil {
		return err
	}
	return cli.NewsletterToggleMute(ctx, jid, muted)
}

func (w *whatsmeowClient) GetNewsletterMessages(ctx context.Context, id string, limit int, beforeServerID int) ([]Message, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return nil, ErrNotAuthenticated
	}
	jid, err := parseTargetJID(id)
	if err != nil {
		return nil, err
	}
	if limit <= 0 {
		limit = 25
	} else if limit > 200 {
		limit = 200
	}
	params := &whatsmeow.GetNewsletterMessagesParams{Count: limit}
	if beforeServerID > 0 {
		params.Before = types.MessageServerID(beforeServerID)
	}
	items, err := cli.GetNewsletterMessages(ctx, jid, params)
	if err != nil {
		return nil, err
	}
	acct := cli.Store.ID.ToNonAD().String()
	out := make([]Message, 0, len(items))
	for _, nm := range items {
		info := types.MessageInfo{
			MessageSource: types.MessageSource{Chat: jid, Sender: jid},
			ID:            nm.MessageID,
			ServerID:      nm.MessageServerID,
			Timestamp:     nm.Timestamp,
		}
		m, secret, opts := protoToMessage(info, nm.Message)
		m.ServerID = int(nm.MessageServerID)
		m.ViewsCount = nm.ViewsCount
		m.ForwardsCount = nm.ForwardsCount
		m.ReactionCounts = nm.ReactionCounts
		if w.db != nil {
			var raw []byte
			if nm.Message != nil {
				raw, _ = proto.Marshal(nm.Message)
			}
			_ = upsertMessageRefresh(w.db, acct, m, secret, opts, raw)
		}
		out = append(out, m)
	}
	return out, nil
}

func (w *whatsmeowClient) ReactNewsletterMessage(ctx context.Context, id, _ string, serverID int, emoji string) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	jid, err := parseTargetJID(id)
	if err != nil {
		return err
	}
	// 5th arg is the reaction's own message ID; pass "" so whatsmeow generates a fresh random ID.
	return cli.NewsletterSendReaction(ctx, jid, types.MessageServerID(serverID), emoji, "")
}

func parseBackgroundARGB(hexStr string) (uint32, bool) {
	s := strings.TrimPrefix(strings.TrimSpace(hexStr), "#")
	if len(s) == 6 {
		s = "FF" + s
	}
	if len(s) != 8 {
		return 0, false
	}
	val, err := strconv.ParseUint(s, 16, 32)
	if err != nil {
		return 0, false
	}
	return uint32(val), true
}

func (w *whatsmeowClient) PostStatusUpdate(ctx context.Context, req PostStatusRequest) (StatusUpdate, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return StatusUpdate{}, ErrNotAuthenticated
	}
	if req.MediaBase64 == "" && strings.TrimSpace(req.Text) == "" {
		return StatusUpdate{}, fmt.Errorf("%w: text or media is required for status update", ErrInvalidInput)
	}
	mimeType := req.MimeType
	mediaType := mediaTypeFromMIME(mimeType)
	var msg *waE2E.Message
	var err error
	if req.MediaBase64 != "" {
		if mimeType == "" {
			if raw, decErr := base64.StdEncoding.DecodeString(req.MediaBase64); decErr == nil {
				mimeType = http.DetectContentType(raw)
				mediaType = mediaTypeFromMIME(mimeType)
			}
		}
		msg, _, err = w.buildOutgoingMessage(ctx, cli, types.StatusBroadcastJID, SendMessageRequest{
			Text:        req.Text,
			MediaType:   mediaType,
			MediaBase64: req.MediaBase64,
			MimeType:    mimeType,
			Caption:     req.Text,
		})
	} else if argb, ok := parseBackgroundARGB(req.BackgroundHex); ok {
		msg = &waE2E.Message{
			ExtendedTextMessage: &waE2E.ExtendedTextMessage{
				Text:           proto.String(req.Text),
				BackgroundArgb: proto.Uint32(argb),
			},
		}
	} else {
		msg, _, err = w.buildOutgoingMessage(ctx, cli, types.StatusBroadcastJID, SendMessageRequest{
			Text: req.Text,
		})
	}
	if err != nil {
		return StatusUpdate{}, err
	}
	resp, err := cli.SendMessage(ctx, types.StatusBroadcastJID, msg)
	if err != nil {
		return StatusUpdate{}, err
	}
	self := cli.Store.ID.ToNonAD()
	return StatusUpdate{
		ID:            resp.ID,
		SenderID:      self.String(),
		SenderName:    cli.Store.PushName,
		Text:          req.Text,
		BackgroundHex: req.BackgroundHex,
		MediaType:     mediaType,
		MimeType:      mimeType,
		Timestamp:     resp.Timestamp.Unix(),
		ExpiresAt:     resp.Timestamp.Unix() + 86400,
	}, nil
}

func (w *whatsmeowClient) GetPrivacySettings(ctx context.Context) (PrivacySettings, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return PrivacySettings{}, ErrNotAuthenticated
	}
	ps, err := cli.TryFetchPrivacySettings(ctx, false)
	if err != nil {
		return PrivacySettings{}, err
	}
	return privacySettingsToDTO(*ps), nil
}

func (w *whatsmeowClient) SetPrivacySetting(ctx context.Context, key, value string) (PrivacySettings, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return PrivacySettings{}, ErrNotAuthenticated
	}
	psType, ok := mapPrivacyKey(key)
	if !ok {
		return PrivacySettings{}, fmt.Errorf("%w: unknown privacy setting %q", ErrInvalidInput, key)
	}
	updated, err := cli.SetPrivacySetting(ctx, psType, types.PrivacySetting(value))
	if err != nil {
		return PrivacySettings{}, err
	}
	return privacySettingsToDTO(updated), nil
}

func (w *whatsmeowClient) GetBlocklist(ctx context.Context) (BlocklistResponse, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return BlocklistResponse{}, ErrNotAuthenticated
	}
	dhash, _ := loadConfig(w.db, configKeyBlocklistDHash)
	bl, err := cli.GetBlocklist(ctx, dhash)
	if err != nil {
		return BlocklistResponse{}, err
	}
	if bl == nil {
		return BlocklistResponse{}, ErrNotModified
	}
	return blocklistToResponse(bl), nil
}

func (w *whatsmeowClient) UpdateBlocklist(ctx context.Context, rawJID, action string) (BlocklistResponse, error) {
	cli := w.loggedInClient()
	if cli == nil {
		return BlocklistResponse{}, ErrNotAuthenticated
	}
	jid, err := parseTargetJID(rawJID)
	if err != nil {
		return BlocklistResponse{}, err
	}
	dhash, _ := loadConfig(w.db, configKeyBlocklistDHash)
	act := events.BlocklistChangeActionBlock
	if action == "unblock" {
		act = events.BlocklistChangeActionUnblock
	}
	bl, err := cli.UpdateBlocklist(ctx, jid, act, dhash)
	if err != nil {
		return BlocklistResponse{}, err
	}
	if bl == nil {
		return BlocklistResponse{}, ErrNotModified
	}
	return blocklistToResponse(bl), nil
}

func blocklistToResponse(bl *types.Blocklist) BlocklistResponse {
	if bl == nil {
		return BlocklistResponse{JIDs: []string{}}
	}
	jids := make([]string, 0, len(bl.Items))
	for _, it := range bl.Items {
		if !it.PN.IsEmpty() {
			jids = append(jids, it.PN.ToNonAD().String())
		} else if !it.LID.IsEmpty() {
			jids = append(jids, it.LID.ToNonAD().String())
		}
	}
	return BlocklistResponse{JIDs: jids, DHash: bl.DHash}
}

func (w *whatsmeowClient) SetPresence(ctx context.Context, available bool) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	p := types.PresenceUnavailable
	if available {
		p = types.PresenceAvailable
	}
	return cli.SendPresence(ctx, p)
}

func (w *whatsmeowClient) SubscribePresence(ctx context.Context, rawJID string) error {
	cli := w.loggedInClient()
	if cli == nil {
		return ErrNotAuthenticated
	}
	jid, err := parseTargetJID(rawJID)
	if err != nil {
		return err
	}
	return cli.SubscribePresence(ctx, jid)
}

func parseTargetJID(raw string) (types.JID, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return types.EmptyJID, fmt.Errorf("%w: empty JID", ErrInvalidInput)
	}
	if !strings.ContainsRune(raw, '@') {
		digits := strings.TrimPrefix(raw, "+")
		raw = digits + "@" + types.DefaultUserServer
	}
	jid, err := types.ParseJID(raw)
	if err != nil {
		return types.EmptyJID, fmt.Errorf("%w: invalid JID %q", ErrInvalidInput, raw)
	}
	return jid, nil
}

func parseJIDSlice(raws []string) ([]types.JID, error) {
	out := make([]types.JID, 0, len(raws))
	for _, r := range raws {
		j, err := parseTargetJID(r)
		if err != nil {
			return nil, err
		}
		out = append(out, j)
	}
	return out, nil
}

func extractInviteCode(input string) string {
	s := strings.TrimSpace(input)
	if s == "" {
		return ""
	}
	candidate := s
	lower := strings.ToLower(candidate)
	if !strings.Contains(candidate, "://") && (strings.HasPrefix(lower, "chat.whatsapp.com/") || strings.HasPrefix(lower, "www.chat.whatsapp.com/")) {
		candidate = "https://" + candidate
	}
	if u, err := url.Parse(candidate); err == nil && u.Host != "" {
		p := strings.Trim(u.Path, "/")
		if idx := strings.LastIndexByte(p, '/'); idx >= 0 {
			return p[idx+1:]
		}
		return p
	}
	return strings.Trim(s, "/")
}

func groupInfoToThread(gi *types.GroupInfo) Thread {
	if gi == nil {
		return Thread{}
	}
	return Thread{
		ID:                gi.JID.ToNonAD().String(),
		Title:             gi.Name,
		Type:              "group",
		Topic:             gi.Topic,
		MemberCount:       len(gi.Participants),
		IsParentCommunity: gi.IsParent,
		LinkedParentID:    gi.LinkedParentJID.ToNonAD().String(),
		IsDefaultSubGroup: gi.IsDefaultSubGroup,
		IsAnnounce:        gi.IsAnnounce,
		IsLocked:          gi.IsLocked,
		IsJoinApproval:    gi.IsJoinApprovalRequired,
		MemberAddMode:     string(gi.MemberAddMode),
		EphemeralSeconds:  int(gi.DisappearingTimer),
	}
}

func newsletterMetaToDTO(meta *types.NewsletterMetadata) Newsletter {
	if meta == nil {
		return Newsletter{}
	}
	nl := Newsletter{
		ID:                meta.ID.String(),
		Name:              meta.ThreadMeta.Name.Text,
		Description:       meta.ThreadMeta.Description.Text,
		InviteCode:        meta.ThreadMeta.InviteCode,
		SubscriberCount:   meta.ThreadMeta.SubscriberCount,
		VerificationState: string(meta.ThreadMeta.VerificationState),
	}
	if meta.ThreadMeta.Picture != nil {
		nl.PictureURL = meta.ThreadMeta.Picture.URL
	}
	if meta.ViewerMeta != nil {
		nl.Muted = meta.ViewerMeta.Mute == types.NewsletterMuteOn
		nl.Role = string(meta.ViewerMeta.Role)
	}
	return nl
}

func privacySettingsToDTO(ps types.PrivacySettings) PrivacySettings {
	return PrivacySettings{
		GroupAdd:     string(ps.GroupAdd),
		LastSeen:     string(ps.LastSeen),
		Status:       string(ps.Status),
		Profile:      string(ps.Profile),
		ReadReceipts: string(ps.ReadReceipts),
		Online:       string(ps.Online),
		CallAdd:      string(ps.CallAdd),
		Messages:     string(ps.Messages),
		Defense:      string(ps.Defense),
		Stickers:     string(ps.Stickers),
	}
}

func mapPrivacyKey(key string) (types.PrivacySettingType, bool) {
	switch key {
	case "groupAdd":
		return types.PrivacySettingTypeGroupAdd, true
	case "lastSeen":
		return types.PrivacySettingTypeLastSeen, true
	case "status":
		return types.PrivacySettingTypeStatus, true
	case "profile":
		return types.PrivacySettingTypeProfile, true
	case "readReceipts":
		return types.PrivacySettingTypeReadReceipts, true
	case "online":
		return types.PrivacySettingTypeOnline, true
	case "callAdd":
		return types.PrivacySettingTypeCallAdd, true
	case "messages":
		return types.PrivacySettingTypeMessages, true
	case "defense":
		return types.PrivacySettingTypeDefense, true
	case "stickers":
		return types.PrivacySettingTypeStickers, true
	default:
		return "", false
	}
}

func mediaTypeFromMIME(mime string) string {
	switch {
	case strings.HasPrefix(mime, "image/"):
		return "image"
	case strings.HasPrefix(mime, "video/"):
		return "video"
	case strings.HasPrefix(mime, "audio/"):
		return "audio"
	case mime != "":
		return "document"
	default:
		return ""
	}
}
