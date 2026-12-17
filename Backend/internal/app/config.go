package app

import (
	"flag"
	"fmt"
	"io"
	"messenger-native/backend/internal/provider"
)

type Config struct {
	Provider     provider.ID
	Socket       string
	Database     string
	CookieImport []string
}

func ParseConfig(args []string, output io.Writer) (Config, error) {
	if len(args) > 0 && args[0] == "cookie-import" {
		if len(args) != 2 {
			return Config{}, fmt.Errorf("cookie-import expects --from-browser or --login")
		}
		return Config{Provider: provider.Messenger, CookieImport: args}, nil
	}
	flags := flag.NewFlagSet("MessengerBackend", flag.ContinueOnError)
	flags.SetOutput(output)
	id := flags.String("provider", string(provider.Messenger), "Messaging provider")
	socket := flags.String("socket", "", "Unix socket path for the local API")
	database := flags.String("database", "", "SQLite database path")
	if err := flags.Parse(args); err != nil {
		return Config{}, err
	}

	if *socket == "" || *database == "" || flags.NArg() != 0 {
		return Config{}, fmt.Errorf("-socket and -database are required")
	}
	return Config{Provider: provider.ID(*id), Socket: *socket, Database: *database}, nil
}
