package whatsapp

import (
	"context"
	"errors"
)

var (
	// ErrNotAuthenticated signals no active linked WhatsApp device session exists.
	ErrNotAuthenticated = errors.New("whatsapp client is not authenticated")
	// ErrNotFound signals a requested chat, message, group, or newsletter was not found.
	ErrNotFound = errors.New("whatsapp resource not found")
	// ErrUnsupported signals an operation not supported by WhatsApp companion protocol
	// (e.g., sending to regular @broadcast lists or native VoIP audio/video calls).
	ErrUnsupported = errors.New("operation not supported by whatsapp")
	// ErrAuthPending signals QR or pairing code linking is not complete yet.
	ErrAuthPending = errors.New("whatsapp authentication pending")
	// ErrViewOnceUnavailable signals a view-once message has no ciphertext on companion devices.
	ErrViewOnceUnavailable = errors.New("view-once media unavailable on linked companion device")
	// ErrInvalidInput signals malformed request parameters.
	ErrInvalidInput = errors.New("invalid whatsapp request")
	// ErrDisconnected signals the underlying WhatsApp socket is not connected.
	ErrDisconnected = errors.New("whatsapp client is disconnected")
	// ErrNotModified signals server state matched the cached hash (e.g. blocklist dhash).
	ErrNotModified = errors.New("whatsapp resource not modified")
)

// AuthUser describes the paired WhatsApp account.
type AuthUser struct {
	AccountID   string
	JID         string
	LID         string
	Phone       string
	DisplayName string
	PushName    string
	AvatarURL   string
}

// QRLoginState describes the current QR linking state.
type QRLoginState struct {
	Status    string // idle|awaiting_qr|connected|timeout|error
	QRCode    string
	ExpiresAt int64
	Error     string
}

// Client abstracts WhatsApp operations behind an interface so HTTP handlers,
// event ingestion, state transitions, and persistence can be unit-tested offline.
type Client interface {
	Close() error
	Connect(ctx context.Context) error
	IsConnected() bool
	IsLoggedIn() bool
	SetEventHandler(func(any))

	// Auth
	StartQRLogin(ctx context.Context) (QRLoginState, error)
	PollQRLogin(ctx context.Context) (QRLoginState, *AuthUser, error)
	PairPhone(ctx context.Context, phone string, showPushNotification bool) (string, int64, error)
	CancelAuth()
	LogOut(ctx context.Context) error
	GetSelf(ctx context.Context) (AuthUser, error)

	// History & Discovery
	RequestHistorySync(ctx context.Context, req HistoryRequest) error
	CheckOnWhatsApp(ctx context.Context, phones []string) ([]NumberCheckResult, error)
	ResolveIdentity(ctx context.Context, jid string) (IdentityResolveResponse, error)
	GetLinkedDevices(ctx context.Context) ([]LinkedDevice, error)

	// Messaging
	SendMessage(ctx context.Context, threadID string, req SendMessageRequest) (Message, error)
	EditMessage(ctx context.Context, threadID, msgID, text string) (Message, error)
	DeleteMessage(ctx context.Context, threadID, msgID string, forEveryone bool) error
	ReactMessage(ctx context.Context, threadID, msgID, emoji string) error
	StarMessage(ctx context.Context, threadID, msgID string, starred bool) error
	KeepMessage(ctx context.Context, threadID, msgID string, keep bool) error
	ForwardMessages(ctx context.Context, threadID string, req ForwardRequest) ([]Message, error)
	MarkRead(ctx context.Context, threadID string, req ReadRequest) error
	SendTyping(ctx context.Context, threadID string, req TypingRequest) error
	DownloadMedia(ctx context.Context, threadID, msgID string) (MediaDownload, error)

	// Chat settings & App State
	SetMuted(ctx context.Context, threadID string, muted bool, durationSeconds int64) error
	SetPinned(ctx context.Context, threadID string, pinned bool) error
	SetArchived(ctx context.Context, threadID string, archived bool) error
	MarkUnread(ctx context.Context, threadID string, unread bool) error
	DeleteChat(ctx context.Context, threadID string) error
	SetChatLabel(ctx context.Context, threadID, labelID string, labeled bool) error
	SetDisappearingTimer(ctx context.Context, threadID string, seconds int) error
	SetDefaultDisappearingTimer(ctx context.Context, seconds int) error
	GetProfile(ctx context.Context, threadID string) (ProfileInfo, error)
	GetProfilePicture(ctx context.Context, jidStr string, preview bool, isCommunity bool, existingID string) (url string, pictureID string, notSet bool, err error)
	GetMembers(ctx context.Context, threadID string) ([]Member, error)

	// Polls
	CreatePoll(ctx context.Context, threadID string, req CreatePollRequest) (Message, error)
	VotePoll(ctx context.Context, threadID, msgID string, selectedOptions []string) error

	// Groups & Safety
	CreateGroup(ctx context.Context, req CreateGroupRequest) (Thread, error)
	UpdateGroupTopic(ctx context.Context, groupID, topic string) error
	UpdateGroupSettings(ctx context.Context, groupID string, req GroupSettingsRequest) error
	GetGroupInviteLink(ctx context.Context, groupID string) (string, error)
	RevokeGroupInviteLink(ctx context.Context, groupID string) (string, error)
	JoinGroupWithLink(ctx context.Context, inviteLinkOrCode string) (Thread, error)
	GetGroupJoinRequests(ctx context.Context, groupID string) ([]GroupJoinRequestItem, error)
	UpdateGroupJoinRequests(ctx context.Context, groupID string, req GroupJoinRequestsDecisionRequest) error
	UpdateGroupParticipants(ctx context.Context, groupID string, req GroupParticipantsRequest) error
	LeaveGroup(ctx context.Context, groupID string) error

	// Communities
	GetCommunities(ctx context.Context) ([]Community, error)
	GetCommunitySubgroups(ctx context.Context, communityID string) ([]CommunitySubgroup, error)

	// Newsletters / Channels
	GetNewsletters(ctx context.Context) ([]Newsletter, error)
	FollowNewsletter(ctx context.Context, id string) error
	UnfollowNewsletter(ctx context.Context, id string) error
	MuteNewsletter(ctx context.Context, id string, muted bool) error
	GetNewsletterMessages(ctx context.Context, id string, limit int, beforeServerID int) ([]Message, error)
	ReactNewsletterMessage(ctx context.Context, id, msgID string, serverID int, emoji string) error

	// Status / Stories
	PostStatusUpdate(ctx context.Context, req PostStatusRequest) (StatusUpdate, error)

	// Privacy, Blocklist, Presence
	GetPrivacySettings(ctx context.Context) (PrivacySettings, error)
	SetPrivacySetting(ctx context.Context, key, value string) (PrivacySettings, error)
	GetBlocklist(ctx context.Context) (BlocklistResponse, error)
	UpdateBlocklist(ctx context.Context, jid, action string) (BlocklistResponse, error)
	SetPresence(ctx context.Context, available bool) error
	SubscribePresence(ctx context.Context, jid string) error
}
