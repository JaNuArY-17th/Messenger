package app

import (
	"context"
	"flag"
	"fmt"
	"messenger-native/backend/internal/provider"
	"messenger-native/backend/internal/providers/instagram"
	"messenger-native/backend/internal/providers/messenger"
	"messenger-native/backend/internal/providers/messenger/auth"
	"messenger-native/backend/internal/providers/telegram"
	"messenger-native/backend/internal/providers/whatsapp"
	"messenger-native/backend/internal/providers/zalo"
	"os"
)

func registeredProviders() map[provider.ID]provider.Runtime {
	runtime := messenger.Runtime{}
	ig := instagram.Runtime{}
	za := zalo.Runtime{}
	tg := telegram.Runtime{}
	wa := whatsapp.Runtime{}
	return map[provider.ID]provider.Runtime{
		runtime.ID(): runtime,
		ig.ID():      ig,
		za.ID():      za,
		tg.ID():      tg,
		wa.ID():      wa,
	}
}

func Run(args []string) int {
	if len(args) > 0 && args[0] == "zalo-mcp" {
		flags := flag.NewFlagSet("zalo-mcp", flag.ContinueOnError)
		flags.SetOutput(os.Stderr)
		socket := flags.String("socket", "", "Running Zalo backend socket")
		account := flags.String("account", "", "Selected Zalo account")
		if flags.Parse(args[1:]) != nil || flags.NArg() != 0 {
			return 2
		}
		if err := zaloMCP(*socket, *account, os.Stdin, os.Stdout); err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 1
		}
		return 0
	}
	if len(args) > 0 && args[0] == "cookie-import" && len(args) >= 2 && args[1] == "--from-default-browser" {
		site, browserApp, err := auth.ParseDefaultBrowserCookieArgs(args[1:])
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 2
		}
		if err := auth.RunDefaultBrowserCookieImport(context.Background(), site, browserApp, os.Stdout); err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 1
		}
		return 0
	}
	if len(args) > 0 && args[0] == "instagram-cookie-login" {
		if len(args) != 1 {
			fmt.Fprintln(os.Stderr, "instagram-cookie-login takes no arguments")
			return 2
		}
		if err := auth.RunInstagramBrowserLogin(context.Background(), os.Stdout); err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 1
		}
		return 0
	}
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
