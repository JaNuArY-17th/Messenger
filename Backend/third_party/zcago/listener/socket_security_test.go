package listener

import "testing"

func TestTrustedSocketHost(t *testing.T) {
	for host, want := range map[string]bool{"ws.zalo.me": true, "ZALOAPP.COM": true, "zalo.me.evil.example": false, "evilzalo.me": false, "127.0.0.1": false} {
		if got := trustedSocketHost(host); got != want {
			t.Errorf("%s: %v", host, got)
		}
	}
}
