package messenger

import "messenger-native/backend/internal/provider"

type Runtime struct{}

func (Runtime) ID() provider.ID { return provider.Messenger }
func (Runtime) Capabilities() []provider.Capability {
	return []provider.Capability{provider.Drafts, provider.ThreadSearch, provider.Typing, provider.EncryptedHistory, provider.Polls, provider.Stickers, provider.Forwarding}
}
func (Runtime) Run(config provider.Config) {
	Run(config.CookieImport, config.Socket, config.Database)
}
