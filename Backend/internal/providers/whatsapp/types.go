package whatsapp

// HealthResponse matches GET /v1/health.
type HealthResponse struct {
	Status           string `json:"status"`
	ConnectionStatus string `json:"connectionStatus"`
	ProtocolVersion  int    `json:"protocolVersion"`
}

// RevisionResponse matches GET /v1/whatsapp/revision.
type RevisionResponse struct {
	Revision int64 `json:"revision"`
}

// HistorySyncStatus reports background history sync progress.
type HistorySyncStatus struct {
	Phase          string  `json:"phase"` // idle|bootstrap|recent|full|on_demand|complete
	Progress       float64 `json:"progress"`
	SyncedChats    int     `json:"syncedChats"`
	SyncedMessages int     `json:"syncedMessages"`
}

// StatusResponse matches GET /v1/whatsapp/status and POST /v1/whatsapp/auth/qr/poll.
type StatusResponse struct {
	Authenticated   bool              `json:"authenticated"`
	Connected       bool              `json:"connected"`
	ConnectionState string            `json:"connectionState"`
	AccountID       string            `json:"accountId"`
	JID             string            `json:"jid"`
	LID             string            `json:"lid"`
	Phone           string            `json:"phone"`
	DisplayName     string            `json:"displayName"`
	PushName        string            `json:"pushName"`
	AvatarURL       string            `json:"avatarUrl,omitempty"`
	AuthStep        string            `json:"authStep"` // idle|awaiting_qr|awaiting_pair_code|syncing|connected
	QRCode          string            `json:"qrCode"`
	PairCode        string            `json:"pairCode"`
	ExpiresAt       int64             `json:"expiresAt"`
	HistorySync     HistorySyncStatus `json:"historySync"`
	Error           string            `json:"error"`
	Revision        int64             `json:"revision"`
}

// QRStartResponse matches POST /v1/whatsapp/auth/qr/start.
type QRStartResponse struct {
	QRCode    string `json:"qrCode"`
	ExpiresAt int64  `json:"expiresAt"`
	Status    string `json:"status"`
}

// PairPhoneRequest matches POST /v1/whatsapp/auth/pair-phone.
type PairPhoneRequest struct {
	Phone                string `json:"phone"`
	ShowPushNotification *bool  `json:"showPushNotification,omitempty"`
}

// PairPhoneResponse matches POST /v1/whatsapp/auth/pair-phone response.
type PairPhoneResponse struct {
	PairCode  string `json:"pairCode"`
	ExpiresAt int64  `json:"expiresAt"`
	Status    string `json:"status"`
}

// AuthCancelResponse matches POST /v1/whatsapp/auth/cancel.
type AuthCancelResponse struct {
	Status string `json:"status"`
}

// OKResponse is a generic acknowledgement payload.
type OKResponse struct {
	OK       bool  `json:"ok"`
	Revision int64 `json:"revision"`
}

// RefreshAvatarsRequest matches POST /v1/whatsapp/avatars/refresh.
type RefreshAvatarsRequest struct {
	JIDs []string `json:"jids,omitempty"`
}

// RefreshAvatarsResponse matches POST /v1/whatsapp/avatars/refresh response.
type RefreshAvatarsResponse struct {
	Scheduled int   `json:"scheduled"`
	Revision  int64 `json:"revision"`
}

// Label represents a WhatsApp Business/chat label synced via App State.
type Label struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	Color      int32  `json:"color"`
	Deleted    bool   `json:"deleted,omitempty"`
	OrderIndex int32  `json:"orderIndex,omitempty"`
}

// Thread represents a WhatsApp chat (DM, group, community, newsletter, broadcast, or status).
type Thread struct {
	ID                   string   `json:"id"`
	LID                  string   `json:"lid,omitempty"`
	Phone                string   `json:"phone,omitempty"`
	Title                string   `json:"title"`
	Type                 string   `json:"type"` // dm|group|community|newsletter|broadcast|status
	AvatarURL            string   `json:"avatarUrl,omitempty"`
	IsPinned             bool     `json:"isPinned"`
	IsMuted              bool     `json:"isMuted"`
	MuteUntil            int64    `json:"muteUntil,omitempty"`
	IsArchived           bool     `json:"isArchived"`
	IsUnread             bool     `json:"isUnread"`
	UnreadCount          int      `json:"unreadCount"`
	MemberCount          int      `json:"memberCount,omitempty"`
	EphemeralSeconds     int      `json:"ephemeralSeconds,omitempty"`
	IsParentCommunity    bool     `json:"isParentCommunity,omitempty"`
	LinkedParentID       string   `json:"linkedParentId,omitempty"`
	IsDefaultSubGroup    bool     `json:"isDefaultSubGroup,omitempty"`
	IsAnnounce           bool     `json:"isAnnounce,omitempty"`
	IsLocked             bool     `json:"isLocked,omitempty"`
	IsJoinApproval       bool     `json:"isJoinApproval,omitempty"`
	MemberAddMode        string   `json:"memberAddMode,omitempty"`
	Topic                string   `json:"topic,omitempty"`
	LastMessageID        string   `json:"lastMessageId,omitempty"`
	LastMessagePreview   string   `json:"lastMessagePreview,omitempty"`
	LastMessageTimestamp int64    `json:"lastMessageTimestamp"`
	LastMessageFromMe    bool     `json:"lastMessageFromMe,omitempty"`
	LabelIDs             []string `json:"labelIds,omitempty"`
}

// InboxResponse matches GET /v1/whatsapp/inbox.
type InboxResponse struct {
	Threads    []Thread `json:"threads"`
	Labels     []Label  `json:"labels"`
	HasMore    bool     `json:"hasMore"`
	NextCursor string   `json:"nextCursor,omitempty"`
	Revision   int64    `json:"revision"`
}

// Reaction represents a reaction on a message.
type Reaction struct {
	SenderID  string `json:"senderId"`
	Emoji     string `json:"emoji"`
	Timestamp int64  `json:"timestamp"`
}

// LocationPayload represents a static or live location message.
type LocationPayload struct {
	Latitude  float64 `json:"latitude"`
	Longitude float64 `json:"longitude"`
	Name      string  `json:"name,omitempty"`
	Address   string  `json:"address,omitempty"`
	URL       string  `json:"url,omitempty"`
	IsLive    bool    `json:"isLive,omitempty"`
	Comment   string  `json:"comment,omitempty"`
}

// ContactCardPayload represents a shared vCard contact message.
type ContactCardPayload struct {
	DisplayName string `json:"displayName"`
	VCard       string `json:"vcard"`
}

// EventPayload represents a WhatsApp in-chat event message.
type EventPayload struct {
	Name        string `json:"name"`
	Description string `json:"description,omitempty"`
	StartTime   int64  `json:"startTime,omitempty"`
	EndTime     int64  `json:"endTime,omitempty"`
	JoinLink    string `json:"joinLink,omitempty"`
	IsCanceled  bool   `json:"isCanceled,omitempty"`
}

// PollOption represents one option in a poll message.
type PollOption struct {
	Name   string   `json:"name"`
	Votes  int      `json:"votes"`
	Voters []string `json:"voters,omitempty"`
}

// Poll represents a poll message payload.
type Poll struct {
	Question        string       `json:"question"`
	SelectableCount int          `json:"selectableCount"`
	Options         []PollOption `json:"options"`
}

// Message represents a WhatsApp message returned by REST endpoints.
type Message struct {
	ID                  string               `json:"id"`
	ThreadID            string               `json:"threadId"`
	ServerID            int                  `json:"serverId,omitempty"`
	SenderID            string               `json:"senderId"`
	SenderLID           string               `json:"senderLid,omitempty"`
	SenderName          string               `json:"senderName,omitempty"`
	IsOutgoing          bool                 `json:"isOutgoing"`
	Timestamp           int64                `json:"timestamp"`
	Text                string               `json:"text"`
	MessageType         string               `json:"messageType"` // text|image|video|ptv|audio|voice|document|sticker|location|contact|event|poll|call|revoked|view_once_unavailable|system
	ReplyToID           string               `json:"replyToId,omitempty"`
	Mentions            []string             `json:"mentions,omitempty"`
	IsEdited            bool                 `json:"isEdited,omitempty"`
	IsRevoked           bool                 `json:"isRevoked,omitempty"`
	IsStarred           bool                 `json:"isStarred,omitempty"`
	IsKept              bool                 `json:"isKept,omitempty"`
	IsViewOnce          bool                 `json:"isViewOnce,omitempty"`
	ViewOnceUnavailable bool                 `json:"viewOnceUnavailable,omitempty"`
	EphemeralSeconds    int                  `json:"ephemeralSeconds,omitempty"`
	MediaType           string               `json:"mediaType,omitempty"`
	MimeType            string               `json:"mimeType,omitempty"`
	FileName            string               `json:"fileName,omitempty"`
	MediaSize           int64                `json:"mediaSize,omitempty"`
	MediaDuration       int                  `json:"mediaDuration,omitempty"`
	MediaURL            string               `json:"mediaUrl,omitempty"`
	IsVoiceNote         bool                 `json:"isVoiceNote,omitempty"`
	IsVideoNote         bool                 `json:"isVideoNote,omitempty"`
	Caption             string               `json:"caption,omitempty"`
	Reactions           []Reaction           `json:"reactions,omitempty"`
	LabelIDs            []string             `json:"labelIds,omitempty"`
	Location            *LocationPayload     `json:"location,omitempty"`
	Contacts            []ContactCardPayload `json:"contacts,omitempty"`
	Event               *EventPayload        `json:"event,omitempty"`
	Poll                *Poll                `json:"poll,omitempty"`
	Status              string               `json:"status,omitempty"` // sent|delivered|read|played
	ViewsCount          int                  `json:"viewsCount,omitempty"`
	ForwardsCount       int                  `json:"forwardsCount,omitempty"`
	ReactionCounts      map[string]int       `json:"reactionCounts,omitempty"`
}

// MessagesResponse matches GET /v1/whatsapp/threads/{id}/messages.
type MessagesResponse struct {
	Messages []Message `json:"messages"`
	HasMore  bool      `json:"hasMore"`
	Revision int64     `json:"revision"`
}

// SearchResponse matches GET /v1/whatsapp/search.
type SearchResponse struct {
	Threads  []Thread  `json:"threads"`
	Messages []Message `json:"messages"`
}

// HistoryRequest matches POST /v1/whatsapp/history/request.
type HistoryRequest struct {
	ThreadID               string `json:"threadId"`
	OldestMessageID        string `json:"oldestMessageId"`
	OldestMessageTimestamp int64  `json:"oldestMessageTimestamp"`
	FromMe                 bool   `json:"fromMe"`
	Count                  int    `json:"count"`
}

// SendMessageRequest matches POST /v1/whatsapp/threads/{id}/send.
type SendMessageRequest struct {
	Text             string               `json:"text,omitempty"`
	ReplyToID        string               `json:"replyToId,omitempty"`
	Mentions         []string             `json:"mentions,omitempty"`
	ViewOnce         bool                 `json:"viewOnce,omitempty"`
	EphemeralSeconds int                  `json:"ephemeralSeconds,omitempty"`
	MediaType        string               `json:"mediaType,omitempty"` // image|video|audio|document|sticker
	MediaBase64      string               `json:"mediaBase64,omitempty"`
	MimeType         string               `json:"mimeType,omitempty"`
	FileName         string               `json:"fileName,omitempty"`
	Caption          string               `json:"caption,omitempty"`
	IsVoiceNote      bool                 `json:"isVoiceNote,omitempty"`
	IsVideoNote      bool                 `json:"isVideoNote,omitempty"`
	Location         *LocationPayload     `json:"location,omitempty"`
	Contacts         []ContactCardPayload `json:"contacts,omitempty"`
	Event            *EventPayload        `json:"event,omitempty"`
}

// EditMessageRequest matches POST /v1/whatsapp/threads/{id}/messages/{msgId}/edit.
type EditMessageRequest struct {
	Text string `json:"text"`
}

// ReactRequest matches POST /v1/whatsapp/threads/{id}/messages/{msgId}/react.
type ReactRequest struct {
	Emoji string `json:"emoji"`
}

// StarRequest matches POST /v1/whatsapp/threads/{id}/messages/{msgId}/star.
type StarRequest struct {
	Starred bool `json:"starred"`
}

// KeepRequest matches POST /v1/whatsapp/threads/{id}/messages/{msgId}/keep.
type KeepRequest struct {
	Keep bool `json:"keep"`
}

// ViewOnceRevealResponse matches POST /v1/whatsapp/threads/{id}/messages/{msgId}/view-once/reveal.
type ViewOnceRevealResponse struct {
	Revealed    bool   `json:"revealed"`
	MediaURL    string `json:"mediaUrl,omitempty"`
	Unavailable bool   `json:"unavailable"`
}

// ReceiptItem represents a single per-user receipt on a message.
type ReceiptItem struct {
	UserID    string `json:"userId"`
	UserName  string `json:"userName"`
	Status    string `json:"status"` // delivered|read|played
	Timestamp int64  `json:"timestamp"`
}

// ReceiptsResponse matches GET /v1/whatsapp/threads/{id}/messages/{msgId}/receipts.
type ReceiptsResponse struct {
	Receipts []ReceiptItem `json:"receipts"`
}

// ForwardRequest matches POST /v1/whatsapp/threads/{id}/forward.
type ForwardRequest struct {
	FromThreadID string   `json:"fromThreadId"`
	MessageIDs   []string `json:"messageIds"`
}

// ReadRequest matches POST /v1/whatsapp/threads/{id}/read.
type ReadRequest struct {
	MessageIDs []string `json:"messageIds,omitempty"`
	Played     bool     `json:"played,omitempty"`
}

// TypingRequest matches POST /v1/whatsapp/threads/{id}/typing.
type TypingRequest struct {
	Typing bool   `json:"typing"`
	Media  string `json:"media,omitempty"` // text|audio
}

// MuteRequest matches POST /v1/whatsapp/threads/{id}/mute.
type MuteRequest struct {
	Muted           bool  `json:"muted"`
	DurationSeconds int64 `json:"durationSeconds,omitempty"`
}

// PinRequest matches POST /v1/whatsapp/threads/{id}/pin.
type PinRequest struct {
	Pinned bool `json:"pinned"`
}

// ArchiveRequest matches POST /v1/whatsapp/threads/{id}/archive.
type ArchiveRequest struct {
	Archived bool `json:"archived"`
}

// UnreadRequest matches POST /v1/whatsapp/threads/{id}/unread.
type UnreadRequest struct {
	Unread bool `json:"unread"`
}

// LabelThreadRequest matches POST /v1/whatsapp/threads/{id}/label.
type LabelThreadRequest struct {
	LabelID string `json:"labelId"`
	Labeled bool   `json:"labeled"`
}

// DisappearingRequest matches PUT /v1/whatsapp/threads/{id}/disappearing and /settings/disappearing.
type DisappearingRequest struct {
	Seconds int `json:"seconds"`
}

// DisappearingResponse matches GET/PUT disappearing settings.
type DisappearingResponse struct {
	Seconds int `json:"seconds"`
}

// Member represents a group/chat participant.
type Member struct {
	ID           string `json:"id"`
	LID          string `json:"lid,omitempty"`
	Phone        string `json:"phone,omitempty"`
	DisplayName  string `json:"displayName"`
	PushName     string `json:"pushName,omitempty"`
	BusinessName string `json:"businessName,omitempty"`
	IsAdmin      bool   `json:"isAdmin"`
	IsSuperAdmin bool   `json:"isSuperAdmin"`
	IsSelf       bool   `json:"isSelf,omitempty"`
	AvatarURL    string `json:"avatarUrl,omitempty"`
}

// MembersResponse wraps members list.
type MembersResponse struct {
	Members []Member `json:"members"`
}

// ProfileInfo matches GET /v1/whatsapp/threads/{id}/profile.
type ProfileInfo struct {
	ID           string `json:"id"`
	LID          string `json:"lid,omitempty"`
	Phone        string `json:"phone,omitempty"`
	DisplayName  string `json:"displayName"`
	PushName     string `json:"pushName,omitempty"`
	BusinessName string `json:"businessName,omitempty"`
	About        string `json:"about,omitempty"`
	AvatarURL    string `json:"avatarUrl,omitempty"`
	IsGroup      bool   `json:"isGroup,omitempty"`
	Topic        string `json:"topic,omitempty"`
	MemberCount  int    `json:"memberCount,omitempty"`
}

// CreatePollRequest matches POST /v1/whatsapp/threads/{id}/polls.
type CreatePollRequest struct {
	Question        string   `json:"question"`
	Options         []string `json:"options"`
	SelectableCount int      `json:"selectableCount"`
}

// PollVoteRequest matches POST /v1/whatsapp/threads/{id}/messages/{msgId}/poll-vote.
type PollVoteRequest struct {
	SelectedOptions []string `json:"selectedOptions"`
}

// MediaDownload holds raw media bytes and metadata.
type MediaDownload struct {
	Data     []byte
	MimeType string
	FileName string
}

// StarredResponse matches GET /v1/whatsapp/starred.
type StarredResponse struct {
	Messages []Message `json:"messages"`
}

// CreateGroupRequest matches POST /v1/whatsapp/groups.
type CreateGroupRequest struct {
	Name         string   `json:"name"`
	Participants []string `json:"participants"`
}

// GroupTopicRequest matches PUT /v1/whatsapp/groups/{id}/topic.
type GroupTopicRequest struct {
	Topic string `json:"topic"`
}

// GroupSettingsRequest matches PUT /v1/whatsapp/groups/{id}/settings.
type GroupSettingsRequest struct {
	Announce      *bool   `json:"announce,omitempty"`
	Locked        *bool   `json:"locked,omitempty"`
	JoinApproval  *bool   `json:"joinApproval,omitempty"`
	MemberAddMode *string `json:"memberAddMode,omitempty"` // admin_add|all_member_add
}

// InviteLinkResponse matches GET/POST invite link endpoints.
type InviteLinkResponse struct {
	InviteLink string `json:"inviteLink"`
}

// JoinGroupRequest matches POST /v1/whatsapp/groups/join.
type JoinGroupRequest struct {
	InviteLinkOrCode string `json:"inviteLinkOrCode"`
}

// GroupJoinRequestItem represents a pending group join request.
type GroupJoinRequestItem struct {
	JID         string `json:"jid"`
	RequestedAt int64  `json:"requestedAt"`
}

// GroupJoinRequestsResponse matches GET /v1/whatsapp/groups/{id}/requests.
type GroupJoinRequestsResponse struct {
	Requests []GroupJoinRequestItem `json:"requests"`
}

// GroupJoinRequestsDecisionRequest matches POST /v1/whatsapp/groups/{id}/requests/decision.
type GroupJoinRequestsDecisionRequest struct {
	Participants []string `json:"participants"`
	Action       string   `json:"action"` // approve|reject
}

// GroupParticipantsRequest matches POST /v1/whatsapp/groups/{id}/participants.
type GroupParticipantsRequest struct {
	Participants []string `json:"participants"`
	Action       string   `json:"action"` // add|remove|promote|demote
}

// Community represents a WhatsApp Community parent group.
type Community struct {
	ID            string `json:"id"`
	Name          string `json:"name"`
	Topic         string `json:"topic,omitempty"`
	SubgroupCount int    `json:"subgroupCount"`
	MemberCount   int    `json:"memberCount"`
}

// CommunitiesResponse matches GET /v1/whatsapp/communities.
type CommunitiesResponse struct {
	Communities []Community `json:"communities"`
}

// CommunitySubgroup represents a linked subgroup in a Community.
type CommunitySubgroup struct {
	ID                string `json:"id"`
	Name              string `json:"name"`
	IsDefaultSubGroup bool   `json:"isDefaultSubGroup"`
}

// CommunitySubgroupsResponse matches GET /v1/whatsapp/communities/{id}/subgroups.
type CommunitySubgroupsResponse struct {
	Subgroups []CommunitySubgroup `json:"subgroups"`
}

// Newsletter represents a WhatsApp Channel (@newsletter).
type Newsletter struct {
	ID                string `json:"id"`
	Name              string `json:"name"`
	Description       string `json:"description,omitempty"`
	InviteCode        string `json:"inviteCode,omitempty"`
	SubscriberCount   int    `json:"subscriberCount"`
	VerificationState string `json:"verificationState,omitempty"`
	Role              string `json:"role,omitempty"`
	Muted             bool   `json:"muted"`
	PictureURL        string `json:"pictureUrl,omitempty"`
}

// NewslettersResponse matches GET /v1/whatsapp/newsletters.
type NewslettersResponse struct {
	Newsletters []Newsletter `json:"newsletters"`
}

// NewsletterMuteRequest matches POST /v1/whatsapp/newsletters/{id}/mute.
type NewsletterMuteRequest struct {
	Muted bool `json:"muted"`
}

// NewsletterReactRequest matches POST /v1/whatsapp/newsletters/{id}/messages/{msgId}/react.
type NewsletterReactRequest struct {
	Emoji    string `json:"emoji"`
	ServerID int    `json:"serverId"`
}

// NewsletterMessagesResponse matches GET /v1/whatsapp/newsletters/{id}/messages.
type NewsletterMessagesResponse struct {
	Messages []Message `json:"messages"`
}

// StatusUpdate represents a WhatsApp Status/Story item.
type StatusUpdate struct {
	ID            string `json:"id"`
	SenderID      string `json:"senderId"`
	SenderName    string `json:"senderName,omitempty"`
	Text          string `json:"text,omitempty"`
	BackgroundHex string `json:"backgroundHex,omitempty"`
	MediaType     string `json:"mediaType,omitempty"`
	MimeType      string `json:"mimeType,omitempty"`
	Timestamp     int64  `json:"timestamp"`
	ExpiresAt     int64  `json:"expiresAt"`
}

// StatusUpdatesResponse matches GET /v1/whatsapp/status-updates.
type StatusUpdatesResponse struct {
	Updates []StatusUpdate `json:"updates"`
}

// PostStatusRequest matches POST /v1/whatsapp/status-updates.
type PostStatusRequest struct {
	Text          string `json:"text,omitempty"`
	BackgroundHex string `json:"backgroundHex,omitempty"`
	MediaBase64   string `json:"mediaBase64,omitempty"`
	MimeType      string `json:"mimeType,omitempty"`
}

// BroadcastsResponse matches GET /v1/whatsapp/broadcasts.
type BroadcastsResponse struct {
	Broadcasts []Thread `json:"broadcasts"`
}

// PrivacySettings maps all 10 WhatsApp privacy setting keys.
type PrivacySettings struct {
	GroupAdd     string `json:"groupAdd"`
	LastSeen     string `json:"lastSeen"`
	Status       string `json:"status"`
	Profile      string `json:"profile"`
	ReadReceipts string `json:"readReceipts"`
	Online       string `json:"online"`
	CallAdd      string `json:"callAdd"`
	Messages     string `json:"messages"`
	Defense      string `json:"defense"`
	Stickers     string `json:"stickers"`
}

// BlocklistResponse matches GET /v1/whatsapp/blocklist.
type BlocklistResponse struct {
	JIDs  []string `json:"jids"`
	DHash string   `json:"dhash,omitempty"`
}

// BlocklistUpdateRequest matches POST /v1/whatsapp/blocklist.
type BlocklistUpdateRequest struct {
	JID    string `json:"jid"`
	Action string `json:"action"` // block|unblock
}

// PresenceRequest matches POST /v1/whatsapp/presence.
type PresenceRequest struct {
	Available bool `json:"available"`
}

// PresenceSubscribeRequest matches POST /v1/whatsapp/presence/subscribe.
type PresenceSubscribeRequest struct {
	JID string `json:"jid"`
}

// CheckNumbersRequest matches POST /v1/whatsapp/check-numbers.
type CheckNumbersRequest struct {
	Phones []string `json:"phones"`
}

// NumberCheckResult represents one IsOnWhatsApp entry.
type NumberCheckResult struct {
	Query       string `json:"query"`
	JID         string `json:"jid,omitempty"`
	IsIn        bool   `json:"isIn"`
	PhoneNumber string `json:"phoneNumber,omitempty"`
}

// CheckNumbersResponse matches POST /v1/whatsapp/check-numbers response.
type CheckNumbersResponse struct {
	Results []NumberCheckResult `json:"results"`
}

// IdentityResolveResponse matches GET /v1/whatsapp/identity/resolve?jid=.
type IdentityResolveResponse struct {
	Input string `json:"input"`
	JID   string `json:"jid"`
	LID   string `json:"lid,omitempty"`
	Phone string `json:"phone,omitempty"`
}

// LinkedDevice describes a linked companion device JID.
type LinkedDevice struct {
	JID      string `json:"jid"`
	DeviceID uint16 `json:"deviceId"`
	User     string `json:"user"`
	Server   string `json:"server"`
}

// IdentityDevicesResponse matches GET /v1/whatsapp/identity/devices.
type IdentityDevicesResponse struct {
	Devices []LinkedDevice `json:"devices"`
}

// LabelsResponse matches GET /v1/whatsapp/labels.
type LabelsResponse struct {
	Labels []Label `json:"labels"`
}
