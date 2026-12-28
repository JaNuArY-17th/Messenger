package provider

type ID string

const (
	Messenger ID = "messenger"
	Instagram ID = "instagram"
	Zalo      ID = "zalo"
	Telegram  ID = "telegram"
	WhatsApp  ID = "whatsapp"
)

// Config describes one provider process. Paths and encryption keys belong to that process.
type Config struct {
	Socket       string
	Database     string
	CookieImport []string
}

type Capability string

const (
	Drafts            Capability = "drafts"
	ThreadSearch      Capability = "thread_search"
	Typing            Capability = "typing"
	EncryptedHistory  Capability = "encrypted_history"
	Polls             Capability = "polls"
	Stickers          Capability = "stickers"
	Forwarding        Capability = "forwarding"
	ForumTopics       Capability = "forum_topics"
	Folders           Capability = "folders"
	ScheduledMessages Capability = "scheduled_messages"
	AutoDelete        Capability = "auto_delete"
	Channels             Capability = "channels"
	BotCommands          Capability = "bot_commands"
	SavedMessages        Capability = "saved_messages"
	PairPhone            Capability = "pair_phone"
	HistorySync          Capability = "history_sync"
	Communities          Capability = "communities"
	Newsletters          Capability = "newsletters"
	StatusStories        Capability = "status_stories"
	BroadcastLists       Capability = "broadcast_lists"
	ViewOnce             Capability = "view_once"
	DisappearingMessages Capability = "disappearing_messages"
	StarredMessages      Capability = "starred_messages"
	KeepInChat           Capability = "keep_in_chat"
	GroupSafetyControls  Capability = "group_safety_controls"
	LocationMessages     Capability = "location_messages"
	ContactCards         Capability = "contact_cards"
	PlayedReceipts       Capability = "played_receipts"
	NumberLookup         Capability = "number_lookup"
	PrivacyControls      Capability = "privacy_controls"
	Labels               Capability = "labels"
	LIDResolution        Capability = "lid_resolution"
)

// Runtime owns the SDK, database schema, synchronization and shutdown for one provider.
type Runtime interface {
	ID() ID
	Capabilities() []Capability
	Run(Config)
}
