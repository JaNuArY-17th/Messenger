package auth

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

var instagramCookieNames = []string{"sessionid", "csrftoken", "ds_user_id", "mid", "ig_did", "rur", "shbid", "shbts"}

func selectInstagramCookies(rows []cookieRow) []browserCookie {
	values := map[string]string{}
	for _, row := range rows {
		host := strings.TrimPrefix(strings.ToLower(row.host), ".")
		if host != "instagram.com" && host != "www.instagram.com" {
			continue
		}
		if row.value != "" && contains(instagramCookieNames, row.name) {
			values[row.name] = row.value
		}
	}
	for _, name := range []string{"sessionid", "csrftoken", "ds_user_id"} {
		if values[name] == "" {
			return nil
		}
	}
	result := []browserCookie{}
	for _, name := range instagramCookieNames {
		if values[name] != "" {
			result = append(result, browserCookie{Name: name, Value: values[name]})
		}
	}
	return result
}

func readInstagramChromiumCookies(path, service string) ([]browserCookie, error) {
	dbPath, cleanup, err := copyCookieDB(path)
	if err != nil {
		return nil, err
	}
	defer cleanup()
	db, err := sql.Open("sqlite", dbPath)
	if err != nil {
		return nil, err
	}
	defer db.Close()
	rows, err := db.Query(`SELECT host_key, name, value, encrypted_value FROM cookies WHERE host_key IN ('.instagram.com','instagram.com','www.instagram.com') AND name IN ('sessionid','csrftoken','ds_user_id','mid','ig_did','rur','shbid','shbts')`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var raw []cookieRow
	var key []byte
	for rows.Next() {
		var row cookieRow
		if err := rows.Scan(&row.host, &row.name, &row.value, &row.encrypted); err != nil {
			return nil, err
		}
		if row.value == "" && len(row.encrypted) > 0 {
			if key == nil {
				key, err = chromiumSafeStorageKey(service)
				if err != nil {
					return nil, err
				}
			}
			row.value = decryptChromiumCookie(row.encrypted, key)
		}
		raw = append(raw, row)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return selectInstagramCookies(raw), nil
}

// RunInstagramBrowserLogin opens an isolated browser profile for an explicit sign-in.
func RunInstagramBrowserLogin(ctx context.Context, stdout io.Writer) error {
	if runtime.GOOS != "darwin" {
		return errors.New("browser login is supported on macOS only")
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	var browser *browserProfile
	for i := range chromiumProfiles {
		if info, err := os.Stat(chromiumProfiles[i].executable); err == nil && !info.IsDir() {
			browser = &chromiumProfiles[i]
			break
		}
	}
	if browser == nil {
		return errors.New("Install Chrome, Edge, Brave, or Arc to use browser login")
	}
	profile := filepath.Join(home, "Library/Application Support/MessengerNative/InstagramBrowserAuthProfile")
	if err := os.MkdirAll(profile, 0700); err != nil {
		return err
	}
	cmd := exec.CommandContext(ctx, browser.executable, "--user-data-dir="+profile,
		"--app=https://www.instagram.com/accounts/login/", "--no-first-run", "--no-default-browser-check")
	cmd.Stdout, cmd.Stderr = io.Discard, io.Discard
	if err := cmd.Start(); err != nil {
		return err
	}
	defer func() {
		if cmd.Process != nil {
			_ = cmd.Process.Kill()
		}
		_ = cmd.Wait()
	}()
	paths := []string{filepath.Join(profile, "Default/Network/Cookies"), filepath.Join(profile, "Default/Cookies")}
	deadline := time.NewTimer(180 * time.Second)
	defer deadline.Stop()
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	for {
		for _, path := range paths {
			if cookies, err := readInstagramChromiumCookies(path, browser.keychainService); err == nil && len(cookies) > 0 {
				return json.NewEncoder(stdout).Encode(cookies)
			}
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-deadline.C:
			return errors.New("Timed out waiting for Instagram sign-in")
		case <-ticker.C:
		}
	}
}
