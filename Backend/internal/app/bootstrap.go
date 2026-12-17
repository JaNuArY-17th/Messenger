package app

import (
	"flag"
	"fmt"
	"messenger-native/backend/internal/provider"
	"messenger-native/backend/internal/providers/messenger"
	"os"
)

func registeredProviders() map[provider.ID]provider.Runtime {
	runtime := messenger.Runtime{}
	return map[provider.ID]provider.Runtime{runtime.ID(): runtime}
}

func Run(args []string) int {
	config, err := ParseConfig(args, os.Stderr)
	if err != nil {
		if err == flag.ErrHelp {
			return 0
		}
		fmt.Fprintln(os.Stderr, err)
		return 2
	}
	runtime, ok := registeredProviders()[config.Provider]
	if !ok {
		fmt.Fprintf(os.Stderr, "unsupported provider %q\n", config.Provider)
		return 2
	}
	runtime.Run(provider.Config{Socket: config.Socket, Database: config.Database, CookieImport: config.CookieImport})
	return 0
}
