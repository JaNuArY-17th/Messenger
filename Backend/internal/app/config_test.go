package app

import (
	"bytes"
	"messenger-native/backend/internal/provider"
	"testing"
)

func TestDefaultProvider(t *testing.T) {
	c, err := ParseConfig([]string{"-socket", "s", "-database", "d"}, &bytes.Buffer{})
	if err != nil || c.Provider != provider.Messenger {
		t.Fatalf("%+v %v", c, err)
	}
}
func TestUnsupportedProviderBeforeOpeningDatabase(t *testing.T) {
	if Run([]string{"-provider", "unknown", "-socket", "/nonexistent/s", "-database", "/nonexistent/d"}) != 2 {
		t.Fatal("expected unsupported provider")
	}
}
func TestCookieImportConfig(t *testing.T) {
	c, err := ParseConfig([]string{"cookie-import", "--login"}, &bytes.Buffer{})
	if err != nil || len(c.CookieImport) != 2 || c.Provider != provider.Messenger {
		t.Fatalf("%+v %v", c, err)
	}
}

func TestZaloRegistered(t *testing.T) {
	runtime, ok := registeredProviders()[provider.Zalo]
	if !ok || runtime.ID() != provider.Zalo {
		t.Fatal("Zalo provider is not registered")
	}
}

func TestWhatsAppRegistered(t *testing.T) {
	runtime, ok := registeredProviders()[provider.WhatsApp]
	if !ok || runtime.ID() != provider.WhatsApp {
		t.Fatal("WhatsApp provider is not registered")
	}
	if len(runtime.Capabilities()) != 24 {
		t.Fatalf("expected 24 WhatsApp capabilities, got %d", len(runtime.Capabilities()))
	}
}

func TestDefaultBrowserCookieImportRejectsInvalidSite(t *testing.T) {
	if code := Run([]string{"cookie-import", "--from-default-browser", "--site", "zalo"}); code != 2 {
		t.Fatalf("expected exit code 2, got %d", code)
	}
}
