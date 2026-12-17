package provider

type ID string

const (
	Messenger ID = "messenger"
	Instagram ID = "instagram"
	Zalo      ID = "zalo"
)

// Config describes one provider process. Paths and encryption keys belong to that process.
type Config struct {
	Socket       string
	Database     string
	CookieImport []string
}

type Capability string

const (
	Drafts           Capability = "drafts"
	ThreadSearch     Capability = "thread_search"
	Typing           Capability = "typing"
	EncryptedHistory Capability = "encrypted_history"
	Polls            Capability = "polls"
	Stickers         Capability = "stickers"
	Forwarding       Capability = "forwarding"
)

// Runtime owns the SDK, database schema, synchronization and shutdown for one provider.
type Runtime interface {
	ID() ID
	Capabilities() []Capability
	Run(Config)
}
