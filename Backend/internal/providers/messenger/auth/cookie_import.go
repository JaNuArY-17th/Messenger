package auth

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha1"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"time"

	"golang.org/x/crypto/pbkdf2"
	_ "modernc.org/sqlite"
)

type browserCookie struct {
	Name  string `json:"name"`
	Value string `json:"value"`
}

type browserProfile struct {
	name, keychainService, userDataDir, executable string
}

var chromiumProfiles = []browserProfile{
	{"Microsoft Edge", "Microsoft Edge Safe Storage", "Library/Application Support/Microsoft Edge", "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"},
	{"Google Chrome", "Chrome Safe Storage", "Library/Application Support/Google/Chrome", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"},
	{"Brave", "Brave Safe Storage", "Library/Application Support/BraveSoftware/Brave-Browser", "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser"},
	{"Arc", "Arc Safe Storage", "Library/Application Support/Arc/User Data", "/Applications/Arc.app/Contents/MacOS/Arc"},
}

// Chromium on Windows keeps the cookie database locked while the browser runs
// and protects its contents, so a sign-in there cannot be observed from outside.
// The app signs in through its own window and posts to /v1/login/cookies.
var errBrowserLoginWindows = errors.New("browser login is not supported on Windows, use in-app login")

var cookieNames = []string{"c_user", "xs", "datr", "sb", "fr", "wd", "ps_l", "ps_n"}

func RunCookieImport(ctx context.Context, mode string, stdout, stderr io.Writer) error {
	switch runtime.GOOS {
	case "darwin":
	case "windows":
		if mode == "--login" {
			return errBrowserLoginWindows
		}
	default:
		return errors.New("browser cookie import is supported on macOS and Windows only")
	}
	var cookies []browserCookie
	var err error
	switch mode {
	case "--from-browser":
		cookies, _, err = findExistingBrowserCookies()
	case "--login":
		cookies, _, err = loginAndCaptureBrowserCookies(ctx)
	default:
		return errors.New("expected --from-browser or --login")
	}
	if err != nil {
		return err
	}
	if len(cookies) < 2 || !hasCookie(cookies, "c_user") || !hasCookie(cookies, "xs") {
		if runtime.GOOS == "windows" {
			return errors.New("no active Messenger session was found in Firefox; other browsers are not supported on Windows, use in-app login")
		}
		return errors.New("no active Messenger browser session was found")
	}
	enc := json.NewEncoder(stdout)
	enc.SetEscapeHTML(false)
	if err = enc.Encode(cookies); err != nil {
		return fmt.Errorf("encode browser session: %w", err)
	}
	return nil
}

func findExistingBrowserCookies() ([]browserCookie, string, error) {
	if runtime.GOOS == "windows" { // Firefox only: Chromium cookies are protected by the browser.
		config, err := os.UserConfigDir()
		if err != nil {
			return nil, "", err
		}
		cookies, err := readFirefoxCookies(filepath.Join(config, "Mozilla", "Firefox", "Profiles"))
		if err == nil && hasCookie(cookies, "c_user") && hasCookie(cookies, "xs") {
			return cookies, "Firefox", nil
		}
		return nil, "", nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return nil, "", err
	}
	for _, browser := range chromiumProfiles {
		root := filepath.Join(home, browser.userDataDir)
		for _, path := range chromiumCookieDBs(root) {
			cookies, readErr := readChromiumCookies(path, browser.keychainService)
			if readErr == nil && hasCookie(cookies, "c_user") && hasCookie(cookies, "xs") {
				return cookies, browser.name, nil
			}
		}
	}
	cookies, err := readFirefoxCookies(filepath.Join(home, "Library/Application Support/Firefox/Profiles"))
	if err == nil && hasCookie(cookies, "c_user") && hasCookie(cookies, "xs") {
		return cookies, "Firefox", nil
	}
	return nil, "", nil
}

func chromiumCookieDBs(root string) []string {
	entries, err := os.ReadDir(root)
	if err != nil {
		return nil
	}
	profiles := []string{filepath.Join(root, "Default")}
	for _, entry := range entries {
		if entry.IsDir() && strings.HasPrefix(entry.Name(), "Profile ") {
			profiles = append(profiles, filepath.Join(root, entry.Name()))
		}
	}
	var paths []string
	for _, profile := range profiles {
		for _, rel := range []string{filepath.Join("Network", "Cookies"), "Cookies"} {
			path := filepath.Join(profile, rel)
			if info, err := os.Stat(path); err == nil && !info.IsDir() {
				paths = append(paths, path)
			}
		}
	}
	return paths
}

func readChromiumCookies(path, keychainService string) ([]browserCookie, error) {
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
	placeholders := strings.TrimSuffix(strings.Repeat("?, ", len(cookieNames)), ", ")
	args := make([]any, len(cookieNames))
	for i, name := range cookieNames {
		args[i] = name
	}
	hasExpiryCols := tableHasColumn(db, "cookies", "expires_utc") && tableHasColumn(db, "cookies", "has_expires")
	hasUpdatedCol := tableHasColumn(db, "cookies", "last_update_utc")
	selectCols := "host_key, name, value, encrypted_value"
	if hasExpiryCols {
		selectCols += ", has_expires, expires_utc"
	}
	if hasUpdatedCol {
		selectCols += ", last_update_utc"
	}
	rows, err := db.Query(`SELECT `+selectCols+` FROM cookies WHERE name IN (`+placeholders+`) AND (host_key LIKE '%messenger.com%' OR host_key LIKE '%facebook.com%')`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	nowChromiumMicros := time.Now().UnixMicro() + 11644473600*1_000_000
	var raw []cookieRow
	for rows.Next() {
		var row cookieRow
		var hasExpires int64
		var expiresUTC int64
		var lastUpdateUTC int64
		dest := []any{&row.host, &row.name, &row.value, &row.encrypted}
		if hasExpiryCols {
			dest = append(dest, &hasExpires, &expiresUTC)
		}
		if hasUpdatedCol {
			dest = append(dest, &lastUpdateUTC)
		}
		if err := rows.Scan(dest...); err != nil {
			return nil, err
		}
		if hasExpiryCols && hasExpires != 0 && expiresUTC > 0 && expiresUTC <= nowChromiumMicros {
			continue
		}
		row.updatedAt = lastUpdateUTC
		raw = append(raw, row)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	var key []byte
	for i := range raw {
		if raw[i].value == "" && len(raw[i].encrypted) > 0 {
			if key == nil {
				key, err = chromiumSafeStorageKey(keychainService)
				if err != nil {
					return nil, err
				}
			}
			raw[i].value = decryptChromiumCookie(raw[i].encrypted, key)
		}
	}
	return selectBestCookies(raw), nil
}

type cookieRow struct {
	host, name, value string
	encrypted         []byte
	updatedAt         int64
}

func tableHasColumn(db *sql.DB, table, column string) bool {
	rows, err := db.Query(`PRAGMA table_info(` + table + `)`)
	if err != nil {
		return false
	}
	defer rows.Close()
	for rows.Next() {
		var cid int
		var name, ctype string
		var notnull int
		var dflt sql.NullString
		var pk int
		if rows.Scan(&cid, &name, &ctype, &notnull, &dflt, &pk) == nil && name == column {
			return true
		}
	}
	return false
}

var (
	errKeychainDenied  = errors.New("keychain_denied: macOS denied access to browser Safe Storage key")
	errKeychainTimeout = errors.New("keychain_denied: timed out waiting for Keychain Safe Storage approval")
)

const keychainLookupTimeout = 30 * time.Second

func classifyKeychainLookupError(err error, exitCode int) error {
	if err == nil {
		return nil
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return errKeychainTimeout
	}
	// Exit status 44 (errSecItemNotFound) means the browser uses the legacy default key.
	if exitCode == 44 {
		return nil
	}
	return fmt.Errorf("%w (exit %d)", errKeychainDenied, exitCode)
}

func chromiumSafeStorageKeyStrict(service string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(context.Background(), keychainLookupTimeout)
	defer cancel()
	secret, err := exec.CommandContext(ctx, "/usr/bin/security", "find-generic-password", "-w", "-s", service).Output()
	if err != nil {
		exitCode := -1
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) {
			exitCode = exitErr.ExitCode()
		}
		if ctx.Err() == context.DeadlineExceeded {
			return nil, errKeychainTimeout
		}
		if classified := classifyKeychainLookupError(err, exitCode); classified != nil {
			return nil, classified
		}
		return deriveChromiumSafeStorageKey([]byte("peanuts")), nil
	}
	password := []byte("peanuts")
	if strings.TrimSpace(string(secret)) != "" {
		password = []byte(strings.TrimSpace(string(secret)))
	}
	return deriveChromiumSafeStorageKey(password), nil
}

func chromiumSafeStorageKey(service string) ([]byte, error) {
	key, err := chromiumSafeStorageKeyStrict(service)
	if err != nil {
		return deriveChromiumSafeStorageKey([]byte("peanuts")), nil
	}
	return key, nil
}

func deriveChromiumSafeStorageKey(password []byte) []byte {
	return pbkdf2.Key(password, []byte("saltysalt"), 1003, 16, sha1.New)
}

func decryptChromiumCookie(encrypted, key []byte) string {
	if len(encrypted) == 0 {
		return ""
	}
	if !strings.HasPrefix(string(encrypted), "v10") && !strings.HasPrefix(string(encrypted), "v11") {
		return string(encrypted)
	}
	data := encrypted[3:]
	block, err := aes.NewCipher(key)
	if err != nil || len(data) == 0 || len(data)%aes.BlockSize != 0 {
		return ""
	}
	plain := make([]byte, len(data))
	cipher.NewCBCDecrypter(block, []byte("                ")).CryptBlocks(plain, data)
	pad := int(plain[len(plain)-1])
	if pad == 0 || pad > aes.BlockSize || pad > len(plain) {
		return ""
	}
	for _, b := range plain[len(plain)-pad:] {
		if int(b) != pad {
			return ""
		}
	}
	plain = plain[:len(plain)-pad]
	if len(plain) > 32 {
		plain = plain[32:] // Chromium v24+ prepends a host hash.
	}
	return string(plain)
}

func readFirefoxCookies(profilesDir string) ([]browserCookie, error) {
	entries, err := os.ReadDir(profilesDir)
	if err != nil {
		return nil, err
	}
	sort.Slice(entries, func(i, j int) bool { return entries[i].Name() < entries[j].Name() })
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		dbPath, cleanup, err := copyCookieDB(filepath.Join(profilesDir, entry.Name(), "cookies.sqlite"))
		if err != nil {
			continue
		}
		db, err := sql.Open("sqlite", dbPath)
		if err == nil {
			placeholders := strings.TrimSuffix(strings.Repeat("?, ", len(cookieNames)), ", ")
			args := make([]any, len(cookieNames))
			for i, name := range cookieNames {
				args[i] = name
			}
			hasExpiry := tableHasColumn(db, "moz_cookies", "expiry")
			hasLastAccessed := tableHasColumn(db, "moz_cookies", "lastAccessed")
			selectCols := "host, name, value"
			if hasExpiry {
				selectCols += ", expiry"
			}
			if hasLastAccessed {
				selectCols += ", lastAccessed"
			}
			rows, queryErr := db.Query(`SELECT `+selectCols+` FROM moz_cookies WHERE name IN (`+placeholders+`) AND (host LIKE '%messenger.com%' OR host LIKE '%facebook.com%')`, args...)
			if queryErr == nil {
				nowUnix := time.Now().Unix()
				var raw []cookieRow
				for rows.Next() {
					var row cookieRow
					var expiry, lastAccessed int64
					dest := []any{&row.host, &row.name, &row.value}
					if hasExpiry {
						dest = append(dest, &expiry)
					}
					if hasLastAccessed {
						dest = append(dest, &lastAccessed)
					}
					if rows.Scan(dest...) == nil {
						if hasExpiry && expiry > 0 && expiry <= nowUnix {
							continue
						}
						row.updatedAt = lastAccessed
						raw = append(raw, row)
					}
				}
				_ = rows.Close()
				_ = db.Close()
				cleanup()
				if result := selectBestCookies(raw); len(result) > 0 {
					return result, nil
				}
				continue
			}
			_ = db.Close()
		}
		cleanup()
	}
	return nil, nil
}

func copyCookieDB(source string) (string, func(), error) {
	info, err := os.Stat(source)
	if err != nil || info.IsDir() {
		return "", func() {}, errors.New("cookie database unavailable")
	}
	dir, err := os.MkdirTemp("", "messenger-cookie-import-")
	if err != nil {
		return "", func() {}, err
	}
	_ = os.Chmod(dir, 0o700)
	dest := filepath.Join(dir, "cookies.sqlite")
	const maxCookieDBBytes = 128 << 20
	copyOne := func(src, dst string) error {
		info, err := os.Lstat(src)
		if err != nil {
			return err
		}
		if !info.Mode().IsRegular() || info.Size() > maxCookieDBBytes {
			return errors.New("cookie database must be a regular file within size limit")
		}
		in, err := os.Open(src)
		if err != nil {
			return err
		}
		defer in.Close()
		out, err := os.OpenFile(dst, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o600)
		if err != nil {
			return err
		}
		written, copyErr := io.Copy(out, io.LimitReader(in, maxCookieDBBytes+1))
		closeErr := out.Close()
		if copyErr != nil {
			return copyErr
		}
		if written > maxCookieDBBytes {
			return errors.New("cookie database exceeded size limit")
		}
		return closeErr
	}
	if err := copyOne(source, dest); err != nil {
		os.RemoveAll(dir)
		return "", func() {}, err
	}
	for _, suffix := range []string{"-wal", "-shm", "-journal"} {
		_ = copyOne(source+suffix, dest+suffix)
	}
	return dest, func() { _ = os.RemoveAll(dir) }, nil
}

func selectBestCookies(rows []cookieRow) []browserCookie {
	best := make(map[string]struct {
		rank      int
		updatedAt int64
		value     string
	})
	for _, row := range rows {
		if row.value == "" || !contains(cookieNames, row.name) {
			continue
		}
		rank := cookieDomainRank(row.host)
		prev, ok := best[row.name]
		if !ok || row.updatedAt > prev.updatedAt || (row.updatedAt == prev.updatedAt && rank < prev.rank) {
			best[row.name] = struct {
				rank      int
				updatedAt int64
				value     string
			}{rank, row.updatedAt, row.value}
		}
	}
	if _, ok := best["c_user"]; !ok {
		return nil
	}
	if _, ok := best["xs"]; !ok {
		return nil
	}
	out := make([]browserCookie, 0, len(cookieNames))
	for _, name := range cookieNames {
		if item, ok := best[name]; ok {
			out = append(out, browserCookie{Name: name, Value: item.value})
		}
	}
	return out
}

func cookieDomainRank(host string) int {
	host = strings.ToLower(host)
	for i, domain := range []string{".messenger.com", "www.messenger.com", "messenger.com", ".facebook.com", "www.facebook.com", "facebook.com"} {
		if host == domain {
			return i
		}
	}
	if strings.Contains(host, "messenger.com") {
		return 6
	}
	if strings.Contains(host, "facebook.com") {
		return 7
	}
	return 8
}

func contains(values []string, value string) bool {
	for _, candidate := range values {
		if value == candidate {
			return true
		}
	}
	return false
}

func hasCookie(cookies []browserCookie, name string) bool {
	for _, cookie := range cookies {
		if cookie.Name == name && cookie.Value != "" {
			return true
		}
	}
	return false
}

func loginAndCaptureBrowserCookies(ctx context.Context) ([]browserCookie, string, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return nil, "", err
	}
	var browser *browserProfile
	for i := range chromiumProfiles {
		if info, err := os.Stat(chromiumProfiles[i].executable); err == nil && !info.IsDir() {
			browser = &chromiumProfiles[i]
			break
		}
	}
	if browser == nil {
		return nil, "", errors.New("install Chrome, Edge, Brave, or Arc to use browser login")
	}
	profileDir := filepath.Join(home, "Library/Application Support/MessengerNative/BrowserAuthProfile")
	if err := os.MkdirAll(profileDir, 0o700); err != nil {
		return nil, "", err
	}
	cmd := exec.CommandContext(ctx, browser.executable,
		"--user-data-dir="+profileDir,
		"--app=https://www.messenger.com/",
		"--no-first-run",
		"--no-default-browser-check",
	)
	cmd.Stdout, cmd.Stderr = io.Discard, io.Discard
	if err := cmd.Start(); err != nil {
		return nil, "", err
	}
	defer func() {
		if cmd.Process != nil {
			_ = cmd.Process.Kill()
		}
		_ = cmd.Wait()
	}()
	cookieDB := filepath.Join(profileDir, "Default", "Cookies")
	deadline := time.NewTimer(180 * time.Second)
	defer deadline.Stop()
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	for {
		if cookies, err := readChromiumCookies(cookieDB, browser.keychainService); err == nil && hasCookie(cookies, "c_user") && hasCookie(cookies, "xs") {
			return cookies, browser.name, nil
		}
		select {
		case <-ctx.Done():
			return nil, "", ctx.Err()
		case <-deadline.C:
			return nil, "", errors.New("timed out waiting for Messenger browser sign-in")
		case <-ticker.C:
		}
	}
}
