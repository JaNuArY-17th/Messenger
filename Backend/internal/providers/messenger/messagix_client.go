package messenger

import (
	"os"

	"github.com/rs/zerolog"
	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/cookies"
	"go.mau.fi/util/exhttp"
)

const nativeMailboxEnabled = true

func newMessagixLogger() zerolog.Logger {
	return zerolog.New(os.Stderr).Level(zerolog.WarnLevel).With().Timestamp().Logger()
}

func newMessagixClient(jar *cookies.Cookies, logger zerolog.Logger) *messagix.Client {
	return messagix.NewClient(jar, logger, &messagix.Config{
		ClientSettings: exhttp.SensibleClientSettings,
		NativeMailbox:  nativeMailboxEnabled,
	})
}
