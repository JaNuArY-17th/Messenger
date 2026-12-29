package telegram

// StatusResponse matches GET /v1/telegram/status and auth transition responses.
type StatusResponse struct {
	Authenticated     bool   `json:"authenticated"`
	Connected         bool   `json:"connected"`
	ConnectionState   string `json:"connectionState"`
	AccountID         string `json:"accountId"`
	Username          string `json:"username"`
	DisplayName       string `json:"displayName"`
	Phone             string `json:"phone"`
	AvatarURL         string `json:"avatarUrl,omitempty"`
	IsPremium         bool   `json:"isPremium"`
	HasAPICredentials bool   `json:"hasApiCredentials"`
	AuthStep          string `json:"authStep"`
	QRURL             string `json:"qrUrl,omitempty"`
	QRExpiresAt       int64  `json:"qrExpiresAt,omitempty"`
	Error             string `json:"error,omitempty"`
	Revision          int64  `json:"revision"`
}

// HealthResponse matches GET /v1/health.
type HealthResponse struct {
	Status           string `json:"status"`
	ConnectionStatus string `json:"connectionStatus"`
	ProtocolVersion  int    `json:"protocolVersion"`
}

// RevisionResponse matches GET /v1/telegram/revision.
type RevisionResponse struct {
	Revision int64 `json:"revision"`
}

// AuthConfigRequest matches POST /v1/telegram/auth/config.
type AuthConfigRequest struct {
	APIID   int    `json:"apiId"`
	APIHash string `json:"apiHash"`
}

// AuthPhoneRequest matches POST /v1/telegram/auth/phone.
type AuthPhoneRequest struct {
	Phone   string `json:"phone"`
	APIID   int    `json:"apiId,omitempty"`
	APIHash string `json:"apiHash,omitempty"`
}

// AuthCodeRequest matches POST /v1/telegram/auth/code.
type AuthCodeRequest struct {
	Code string `json:"code"`
}

// AuthPasswordRequest matches POST /v1/telegram/auth/password.
type AuthPasswordRequest struct {
	Password string `json:"password"`
}

// QRLoginResponse matches POST /v1/telegram/auth/qr/start and /poll.
type QRLoginResponse struct {
	QRURL     string `json:"qrUrl,omitempty"`
	ExpiresAt int64  `json:"expiresAt,omitempty"`
	Status    string `json:"status"`
}

// Folder represents a Telegram dialog filter / chat folder.
type Folder struct {
	ID              int      `json:"id"`
	Title           string   `json:"title"`
	Emoji           string   `json:"emoji,omitempty"`
	PinnedThreadIDs []string `json:"pinnedThreadIds,omitempty"`
	IncludeContacts bool     `json:"includeContacts,omitempty"`
	IncludeGroups   bool     `json:"includeGroups,omitempty"`
	IncludeChannels bool     `json:"includeChannels,omitempty"`
	IncludeBots     bool     `json:"includeBots,omitempty"`
	ExcludeMuted    bool     `json:"excludeMuted,omitempty"`
	ExcludeArchived bool     `json:"excludeArchived,omitempty"`
}

// Thread represents a Telegram dialog/chat in inbox, search, and resolve responses.
type Thread struct {
	ID                  string `json:"id"`
	Title               string `json:"title"`
	Type                string `json:"type"` // dm|group|supergroup|channel|saved
	Username            string `json:"username,omitempty"`
	AvatarURL           string `json:"avatarUrl,omitempty"`
	IsVerified          bool   `json:"isVerified"`
	IsForum             bool   `json:"isForum"`
	IsBroadcast         bool   `json:"isBroadcast"`
	IsPinned            bool   `json:"isPinned"`
	IsMuted             bool   `json:"isMuted"`
	IsArchived          bool   `json:"isArchived"`
	UnreadCount         int    `json:"unreadCount"`
	MemberCount         int    `json:"memberCount,omitempty"`
	LastMessagePreview  string `json:"lastMessagePreview"`
	LastMessageTimestamp int64 `json:"lastMessageTimestamp"`
	AutoDeleteSeconds   int    `json:"autoDeleteSeconds,omitempty"`
	FolderIDs           []int  `json:"folderIds,omitempty"`
	LastSeenText        string `json:"lastSeenText,omitempty"`
}

// InboxResponse matches GET /v1/telegram/inbox.
type InboxResponse struct {
	Threads    []Thread `json:"threads"`
	Folders    []Folder `json:"folders"`
	HasMore    bool     `json:"hasMore"`
	NextCursor string   `json:"nextCursor"`
	Revision   int64    `json:"revision"`
}

// MessageEntity represents a rich formatting entity in a Telegram message.
type MessageEntity struct {
	Type          string `json:"type"` // bold|italic|underline|strikethrough|code|pre|blockquote|spoiler|text_url|mention|hashtag|custom_emoji
	Offset        int    `json:"offset"`
	Length        int    `json:"length"`
	URL           string `json:"url,omitempty"`
	Language      string `json:"language,omitempty"`
	CustomEmojiID string `json:"customEmojiId,omitempty"`
}

// Media represents an attachment on a Telegram message.
type Media struct {
	Kind              string `json:"kind"` // photo|video|voice|video_note|document|sticker|gif
	MimeType          string `json:"mimeType"`
	FileName          string `json:"fileName,omitempty"`
	Size              int64  `json:"size,omitempty"`
	Width             int    `json:"width,omitempty"`
	Height            int    `json:"height,omitempty"`
	Duration          int    `json:"duration,omitempty"`
	Waveform          []byte `json:"waveform,omitempty"`
	IsAnimatedSticker bool   `json:"isAnimatedSticker,omitempty"`
	IsVideoSticker    bool   `json:"isVideoSticker,omitempty"`
	HasSpoiler        bool   `json:"hasSpoiler,omitempty"`
	URL               string `json:"url,omitempty"`
}

// Reaction represents an aggregated reaction count on a message.
type Reaction struct {
	Emoji         string `json:"emoji"`
	CustomEmojiID string `json:"customEmojiId,omitempty"`
	IsCustom      bool   `json:"isCustom,omitempty"`
	Count         int    `json:"count"`
	Chosen        bool   `json:"chosen,omitempty"`
}

// PollOption represents one answer option in a Telegram poll.
type PollOption struct {
	Index  int    `json:"index"`
	Text   string `json:"text"`
	Voters int    `json:"voters"`
	Chosen bool   `json:"chosen,omitempty"`
}

// Poll represents a native Telegram poll or quiz.
type Poll struct {
	ID                 string       `json:"id"`
	Question           string       `json:"question"`
	Options            []PollOption `json:"options"`
	IsClosed           bool         `json:"isClosed,omitempty"`
	IsQuiz             bool         `json:"isQuiz,omitempty"`
	IsMultiple         bool         `json:"isMultiple,omitempty"`
	IsAnonymous        bool         `json:"isAnonymous,omitempty"`
	TotalVoters        int          `json:"totalVoters"`
	CorrectOptionIndex *int         `json:"correctOptionIndex,omitempty"`
	Explanation        string       `json:"explanation,omitempty"`
}

// InlineButton represents a Telegram bot inline keyboard button.
type InlineButton struct {
	Text string `json:"text"`
	URL  string `json:"url,omitempty"`
	Data string `json:"data,omitempty"`
}

// Message represents a Telegram message returned by message list/send/edit/comments routes.
type Message struct {
	ID              int64           `json:"id"`
	ThreadID        string          `json:"threadId"`
	SenderID        string          `json:"senderId"`
	SenderName      string          `json:"senderName"`
	SenderAvatarURL string          `json:"senderAvatarUrl,omitempty"`
	IsOutgoing      bool            `json:"isOutgoing"`
	Timestamp     int64           `json:"timestamp"`
	Text          string          `json:"text"`
	Entities      []MessageEntity `json:"entities,omitempty"`
	ReplyToID     int64           `json:"replyToId,omitempty"`
	TopicID       int64           `json:"topicId,omitempty"`
	EditTimestamp int64           `json:"editTimestamp,omitempty"`
	IsPinned      bool            `json:"isPinned"`
	IsSilent      bool            `json:"isSilent"`
	HasSpoiler    bool            `json:"hasSpoiler"`
	ViewCount     int             `json:"viewCount,omitempty"`
	ForwardFrom   string          `json:"forwardFrom,omitempty"`
	Media         *Media          `json:"media,omitempty"`
	Reactions     []Reaction      `json:"reactions,omitempty"`
	Poll          *Poll           `json:"poll,omitempty"`
	Buttons       [][]InlineButton `json:"buttons,omitempty"`
}

// MessagesResponse matches GET /v1/telegram/threads/{id}/messages.
type MessagesResponse struct {
	Messages     []Message `json:"messages"`
	HasMore      bool      `json:"hasMore"`
	NextBeforeID int64     `json:"nextBeforeId,omitempty"`
}

// SearchResponse matches GET /v1/telegram/search.
type SearchResponse struct {
	Threads  []Thread  `json:"threads"`
	Messages []Message `json:"messages"`
}

// SendMessageRequest matches POST /v1/telegram/threads/{id}/send.
type SendMessageRequest struct {
	Text         string          `json:"text"`
	Entities     []MessageEntity `json:"entities,omitempty"`
	ReplyToID    int64           `json:"replyToId,omitempty"`
	TopicID      int64           `json:"topicId,omitempty"`
	Silent       bool            `json:"silent,omitempty"`
	Spoiler      bool            `json:"spoiler,omitempty"`
	ScheduleDate int64           `json:"scheduleDate,omitempty"`
	ParseMode    string          `json:"parseMode,omitempty"`
}

// SendMediaRequest holds multipart upload fields for POST /v1/telegram/threads/{id}/send-media.
type SendMediaRequest struct {
	Kind      string // photo|video|voice|video_note|document|gif
	FileName  string
	MimeType  string
	Data      []byte
	Caption   string
	ReplyToID int64
	TopicID   int64
	Silent    bool
	Spoiler   bool
}

// EditMessageRequest matches POST /v1/telegram/threads/{id}/messages/{msgId}/edit.
type EditMessageRequest struct {
	Text    string `json:"text"`
	Spoiler bool   `json:"spoiler,omitempty"`
}

// ReactRequest matches POST /v1/telegram/threads/{id}/messages/{msgId}/react.
type ReactRequest struct {
	Emoji    string `json:"emoji"`
	IsCustom bool   `json:"isCustom,omitempty"`
}

// PinMessageRequest matches POST /v1/telegram/threads/{id}/messages/{msgId}/pin.
type PinMessageRequest struct {
	Unpin  bool `json:"unpin,omitempty"`
	Silent bool `json:"silent,omitempty"`
}

// ForwardRequest matches POST /v1/telegram/threads/{id}/forward.
type ForwardRequest struct {
	FromThreadID string  `json:"fromThreadId"`
	MessageIDs   []int64 `json:"messageIds"`
	TopicID      int64   `json:"topicId,omitempty"`
	DropAuthor   bool    `json:"dropAuthor,omitempty"`
	Silent       bool    `json:"silent,omitempty"`
}

// ReadRequest matches POST /v1/telegram/threads/{id}/read.
type ReadRequest struct {
	MaxMessageID int64 `json:"maxMessageId,omitempty"`
	TopicID      int64 `json:"topicId,omitempty"`
}

// TypingRequest matches POST /v1/telegram/threads/{id}/typing.
type TypingRequest struct {
	Action  string `json:"action,omitempty"`
	TopicID int64  `json:"topicId,omitempty"`
}

// MuteRequest matches POST /v1/telegram/threads/{id}/mute.
type MuteRequest struct {
	Muted bool `json:"muted"`
}

// PinThreadRequest matches POST /v1/telegram/threads/{id}/pin.
type PinThreadRequest struct {
	Pinned bool `json:"pinned"`
}

// ArchiveRequest matches POST /v1/telegram/threads/{id}/archive.
type ArchiveRequest struct {
	Archived bool `json:"archived"`
}

// Member represents a chat member returned by GET /v1/telegram/threads/{id}/members.
type Member struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Username  string `json:"username,omitempty"`
	Role      string `json:"role,omitempty"` // creator|admin|member
	IsBot     bool   `json:"isBot,omitempty"`
	AvatarURL string `json:"avatarUrl,omitempty"`
}

// Sticker represents a sticker or custom emoji item in a pack.
type Sticker struct {
	ID         string `json:"id"`
	Emoji      string `json:"emoji,omitempty"`
	IsAnimated bool   `json:"isAnimated,omitempty"`
	IsVideo    bool   `json:"isVideo,omitempty"`
	MimeType   string `json:"mimeType,omitempty"`
}

// StickerPack represents an installed sticker or custom emoji pack.
type StickerPack struct {
	ID            string    `json:"id"`
	Title         string    `json:"title"`
	ShortName     string    `json:"shortName"`
	IsCustomEmoji bool      `json:"isCustomEmoji,omitempty"`
	Count         int       `json:"count"`
	Stickers      []Sticker `json:"stickers,omitempty"`
}

// ForumTopic represents a topic inside a Telegram forum supergroup.
type ForumTopic struct {
	ID                   int64  `json:"id"`
	ThreadID             string `json:"threadId"`
	Title                string `json:"title"`
	IconColor            int    `json:"iconColor,omitempty"`
	IconEmoji            string `json:"iconEmoji,omitempty"`
	IsClosed             bool   `json:"isClosed"`
	IsPinned             bool   `json:"isPinned"`
	UnreadCount          int    `json:"unreadCount"`
	LastMessagePreview   string `json:"lastMessagePreview,omitempty"`
	LastMessageTimestamp int64  `json:"lastMessageTimestamp,omitempty"`
}

// CreateTopicRequest matches POST /v1/telegram/threads/{id}/topics.
type CreateTopicRequest struct {
	Title     string `json:"title"`
	IconEmoji string `json:"iconEmoji,omitempty"`
}

// CloseTopicRequest matches POST /v1/telegram/threads/{id}/topics/{topicId}/close.
type CloseTopicRequest struct {
	Closed bool `json:"closed"`
}

// ScheduledMessage represents a message scheduled to be sent later.
type ScheduledMessage struct {
	ID           int64  `json:"id"`
	ThreadID     string `json:"threadId"`
	Text         string `json:"text"`
	ScheduleDate int64  `json:"scheduleDate"`
	TopicID      int64  `json:"topicId,omitempty"`
}

// TTLRequest matches PUT /v1/telegram/threads/{id}/ttl.
type TTLRequest struct {
	Seconds int `json:"seconds"`
}

// CreatePollRequest matches POST /v1/telegram/threads/{id}/polls.
type CreatePollRequest struct {
	Question           string   `json:"question"`
	Options            []string `json:"options"`
	IsQuiz             bool     `json:"isQuiz,omitempty"`
	IsMultiple         bool     `json:"isMultiple,omitempty"`
	IsAnonymous        *bool    `json:"isAnonymous,omitempty"`
	CorrectOptionIndex *int     `json:"correctOptionIndex,omitempty"`
	Explanation        string   `json:"explanation,omitempty"`
	ReplyToID          int64    `json:"replyToId,omitempty"`
	TopicID            int64    `json:"topicId,omitempty"`
	Silent             bool     `json:"silent,omitempty"`
	ScheduleDate       int64    `json:"scheduleDate,omitempty"`
}

// PollVoteRequest matches POST /v1/telegram/threads/{id}/messages/{msgId}/poll-vote.
type PollVoteRequest struct {
	OptionIndices []int `json:"optionIndices"`
}

// BotCommand represents a command offered by a Telegram bot.
type BotCommand struct {
	Command     string `json:"command"`
	Description string `json:"description"`
}

// CallbackRequest matches POST /v1/telegram/threads/{id}/messages/{msgId}/callback.
type CallbackRequest struct {
	Data string `json:"data"`
}

// CallbackResponse matches the result of invoking a bot inline button callback.
type CallbackResponse struct {
	Message   string `json:"message,omitempty"`
	Alert     bool   `json:"alert,omitempty"`
	URL       string `json:"url,omitempty"`
	CacheTime int    `json:"cacheTime,omitempty"`
}

// MediaDownload holds bytes and metadata served from GET /v1/telegram/threads/{id}/media/{msgId}.
type MediaDownload struct {
	Data     []byte
	MimeType string
	FileName string
}
