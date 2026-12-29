package telegram

import (
	"context"
	"errors"
)

var (
	// ErrPasswordRequired signals Telegram 2FA cloud password is required to finish login.
	ErrPasswordRequired = errors.New("telegram 2FA password required")
	// ErrNotAuthenticated signals no active MTProto session exists.
	ErrNotAuthenticated = errors.New("telegram client is not authenticated")
	// ErrNoAPICredentials signals apiId/apiHash have not been configured.
	ErrNoAPICredentials = errors.New("telegram API credentials are required")
	// ErrNotFound signals a requested peer, message, or resource does not exist.
	ErrNotFound = errors.New("telegram resource not found")
	// ErrAuthPending signals login flow is not complete yet.
	ErrAuthPending = errors.New("telegram authentication pending")
)

// AuthUser describes the signed-in Telegram account.
type AuthUser struct {
	AccountID   string
	Username    string
	DisplayName string
	Phone       string
	AvatarURL   string
	IsPremium   bool
}

// Client abstracts MTProto operations behind an interface so HTTP handlers,
// state transitions, and persistence can be thoroughly unit-tested with fakes.
type Client interface {
	Close() error

	// Auth
	Configure(apiID int, apiHash string) error
	HasCredentials() bool
	SendCode(ctx context.Context, phone string) (phoneCodeHash string, err error)
	SignIn(ctx context.Context, phone, code, phoneCodeHash string) (AuthUser, error)
	CheckPassword(ctx context.Context, password string) (AuthUser, error)
	StartQRLogin(ctx context.Context) (qrURL string, expiresAt int64, err error)
	PollQRLogin(ctx context.Context) (status string, user *AuthUser, qrURL string, expiresAt int64, err error)
	CancelAuth()
	LogOut(ctx context.Context) error
	GetSelf(ctx context.Context) (AuthUser, error)

	// Dialogs, search, resolve
	GetInbox(ctx context.Context, folderID int, limit int, cursor string) (InboxResponse, error)
	Search(ctx context.Context, query string, limit int) (SearchResponse, error)
	ResolveUsername(ctx context.Context, username string) (Thread, error)
	GetSavedMessages(ctx context.Context) (Thread, error)
	GetFolders(ctx context.Context) ([]Folder, error)

	// Messages
	GetMessages(ctx context.Context, threadID string, topicID int64, limit int, beforeID, afterID int64) (MessagesResponse, error)
	SendMessage(ctx context.Context, threadID string, req SendMessageRequest) (Message, error)
	SendMedia(ctx context.Context, threadID string, req SendMediaRequest) (Message, error)
	EditMessage(ctx context.Context, threadID string, msgID int64, req EditMessageRequest) (Message, error)
	DeleteMessage(ctx context.Context, threadID string, msgID int64, revoke bool) error
	ReactMessage(ctx context.Context, threadID string, msgID int64, req ReactRequest) error
	PinMessage(ctx context.Context, threadID string, msgID int64, req PinMessageRequest) error
	ForwardMessages(ctx context.Context, threadID string, req ForwardRequest) ([]Message, error)
	MarkRead(ctx context.Context, threadID string, req ReadRequest) error
	SendTyping(ctx context.Context, threadID string, req TypingRequest) error
	DownloadMedia(ctx context.Context, threadID string, msgID int64) (MediaDownload, error)
	DownloadAvatar(ctx context.Context, peerID string, photoID int64) (MediaDownload, error)

	// Thread actions & metadata
	SetMuted(ctx context.Context, threadID string, muted bool) error
	SetPinned(ctx context.Context, threadID string, pinned bool) error
	SetArchived(ctx context.Context, threadID string, archived bool) error
	GetMembers(ctx context.Context, threadID string) ([]Member, error)
	GetStickerPacks(ctx context.Context) ([]StickerPack, error)

	// Telegram-exclusive features
	GetTopics(ctx context.Context, threadID string) ([]ForumTopic, error)
	CreateTopic(ctx context.Context, threadID string, req CreateTopicRequest) (ForumTopic, error)
	SetTopicClosed(ctx context.Context, threadID string, topicID int64, closed bool) error
	GetScheduledMessages(ctx context.Context, threadID string) ([]ScheduledMessage, error)
	DeleteScheduledMessage(ctx context.Context, threadID string, msgID int64) error
	SendScheduledNow(ctx context.Context, threadID string, msgID int64) (Message, error)
	SetTTL(ctx context.Context, threadID string, seconds int) error
	CreatePoll(ctx context.Context, threadID string, req CreatePollRequest) (Message, error)
	VotePoll(ctx context.Context, threadID string, msgID int64, optionIndices []int) (Poll, error)
	GetComments(ctx context.Context, threadID string, msgID int64) ([]Message, error)
	GetBotCommands(ctx context.Context, threadID string) ([]BotCommand, error)
	InvokeCallback(ctx context.Context, threadID string, msgID int64, data string) (CallbackResponse, error)
}
