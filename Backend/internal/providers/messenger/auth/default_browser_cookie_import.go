package auth

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/binary"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

const (
	SiteMessenger = "messenger"
	SiteInstagram = "instagram"

	safariBundleID             = "com.apple.Safari"
	cfAbsoluteTimeEpochOffset  = 978307200.0
	defaultBrowserPollInterval = time.Second
	defaultBrowserLoginTimeout = 180 * time.Second
)

type defaultBrowserKind string

const (
	browserKindChromium defaultBrowserKind = "chromium"
	browserKindSafari   defaultBrowserKind = "safari"
)

type defaultBrowserTarget struct {
	name            string
	bundleID        string
	kind            defaultBrowserKind
	keychainService string
	userDataDir     string
	appPath         string
}

var chromiumBundleProfiles = map[string]browserProfile{
	"com.microsoft.edgemac":      chromiumProfiles[0],
	"com.microsoft.edgemac.beta": {"Microsoft Edge Beta", "Microsoft Edge Safe Storage", "Library/Application Support/Microsoft Edge Beta", "/Applications/Microsoft Edge Beta.app/Contents/MacOS/Microsoft Edge Beta"},
	"com.microsoft.edgemac.dev":  {"Microsoft Edge Dev", "Microsoft Edge Safe Storage", "Library/Application Support/Microsoft Edge Dev", "/Applications/Microsoft Edge Dev.app/Contents/MacOS/Microsoft Edge Dev"},
	"com.google.chrome":          chromiumProfiles[1],
	"com.google.chrome.beta":     {"Google Chrome Beta", "Chrome Safe Storage", "Library/Application Support/Google/Chrome Beta", "/Applications/Google Chrome Beta.app/Contents/MacOS/Google Chrome Beta"},
	"com.brave.browser":          chromiumProfiles[2],
	"company.thebrowser.browser": chromiumProfiles[3],
}

// ParseDefaultBrowserCookieArgs parses flags following "cookie-import" for --from-default-browser mode.
func ParseDefaultBrowserCookieArgs(args []string) (site string, browserApp string, err error) {
	flags := flag.NewFlagSet("cookie-import", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	fromDefault := flags.Bool("from-default-browser", false, "Import cookies from the default browser")
	siteFlag := flags.String("site", "", "Target site: messenger or instagram")
	browserAppFlag := flags.String("browser-app", "", "Path to the default browser .app bundle")
	if err := flags.Parse(args); err != nil {
		return "", "", err
	}
	if flags.NArg() != 0 {
		return "", "", fmt.Errorf("unexpected argument %q", flags.Arg(0))
	}
	if !*fromDefault {
		return "", "", errors.New("expected --from-default-browser")
	}
	normalized := strings.ToLower(strings.TrimSpace(*siteFlag))
	if normalized != SiteMessenger && normalized != SiteInstagram {
		return "", "", fmt.Errorf("invalid --site %q (expected messenger or instagram)", *siteFlag)
	}
	return normalized, strings.TrimSpace(*browserAppFlag), nil
}

func defaultBrowserSiteURL(site string) (string, error) {
	switch strings.ToLower(strings.TrimSpace(site)) {
	case SiteMessenger:
		return "https://www.messenger.com/", nil
	case SiteInstagram:
		return "https://www.instagram.com/", nil
	default:
		return "", fmt.Errorf("unsupported site %q", site)
	}
}

func resolveBrowserTarget(bundleID, appPath string) (defaultBrowserTarget, bool) {
	normalized := strings.ToLower(strings.TrimSpace(bundleID))
	if normalized == strings.ToLower(safariBundleID) {
		return defaultBrowserTarget{
			name:     "Safari",
			bundleID: safariBundleID,
			kind:     browserKindSafari,
			appPath:  appPath,
		}, true
	}
	if profile, ok := chromiumBundleProfiles[normalized]; ok {
		return defaultBrowserTarget{
			name:            profile.name,
			bundleID:        normalized,
			kind:            browserKindChromium,
			keychainService: profile.keychainService,
			userDataDir:     profile.userDataDir,
			appPath:         appPath,
		}, true
	}
	return defaultBrowserTarget{}, false
}

func fallbackBrowserTargets() []defaultBrowserTarget {
	targets := make([]defaultBrowserTarget, 0, len(chromiumProfiles)+1)
	for _, profile := range chromiumProfiles {
		targets = append(targets, defaultBrowserTarget{
			name:            profile.name,
			kind:            browserKindChromium,
			keychainService: profile.keychainService,
			userDataDir:     profile.userDataDir,
		})
	}
	targets = append(targets, defaultBrowserTarget{
		name:     "Safari",
		bundleID: safariBundleID,
		kind:     browserKindSafari,
	})
	return targets
}

func readAppBundleID(appPath string) string {
	if appPath == "" {
		return ""
	}
	plistPath := filepath.Join(appPath, "Contents", "Info.plist")
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "/usr/libexec/PlistBuddy", "-c", "Print :CFBundleIdentifier", plistPath).Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(out))
}

func RunDefaultBrowserCookieImport(ctx context.Context, site, browserApp string, stdout io.Writer) error {
	if runtime.GOOS == "windows" {
		return errBrowserLoginWindows
	}
	if runtime.GOOS != "darwin" {
		return errors.New("browser cookie import is supported on macOS only")
	}
	siteURL, err := defaultBrowserSiteURL(site)
	if err != nil {
		return err
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	var targets []defaultBrowserTarget
	if browserApp != "" {
		if target, ok := resolveBrowserTarget(readAppBundleID(browserApp), browserApp); ok {
			targets = []defaultBrowserTarget{target}
		}
	}
	if len(targets) == 0 {
		targets = fallbackBrowserTargets()
	}

	tryRead := func() ([]browserCookie, bool, error) {
		var fatalErr error
		for _, target := range targets {
			cookies, readErr := readTargetCookies(home, target, site)
			if readErr != nil {
				if isFatalCookieImportError(readErr) {
					fatalErr = readErr
				}
				continue
			}
			if hasRequiredSiteCookies(cookies, site) {
				return cookies, true, nil
			}
		}
		return nil, false, fatalErr
	}

	writeCookies := func(cookies []browserCookie) error {
		enc := json.NewEncoder(stdout)
		enc.SetEscapeHTML(false)
		if err := enc.Encode(cookies); err != nil {
			return fmt.Errorf("encode browser session: %w", err)
		}
		return nil
	}

	// Check existing cookies first so we don't open an unnecessary tab when already signed in.
	if cookies, ok, err := tryRead(); ok {
		return writeCookies(cookies)
	} else if err != nil {
		return err
	}

	if err := openDefaultBrowserURL(browserApp, siteURL); err != nil {
		return fmt.Errorf("open default browser: %w", err)
	}

	deadline := time.NewTimer(defaultBrowserLoginTimeout)
	defer deadline.Stop()
	ticker := time.NewTicker(defaultBrowserPollInterval)
	defer ticker.Stop()

	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-deadline.C:
			return fmt.Errorf("timed out waiting for %s browser sign-in", site)
		case <-ticker.C:
			if cookies, ok, err := tryRead(); ok {
				return writeCookies(cookies)
			} else if err != nil {
				return err
			}
		}
	}
}

func isFatalCookieImportError(err error) bool {
	if err == nil {
		return false
	}
	return errors.Is(err, os.ErrPermission) ||
		errors.Is(err, errKeychainDenied) ||
		errors.Is(err, errKeychainTimeout) ||
		strings.HasPrefix(err.Error(), "permission_denied:") ||
		strings.HasPrefix(err.Error(), "keychain_denied:")
}

func openDefaultBrowserURL(appPath, siteURL string) error {
	var cmd *exec.Cmd
	if appPath != "" {
		cmd = exec.Command("open", "-a", appPath, siteURL)
	} else {
		cmd = exec.Command("open", siteURL)
	}
	cmd.Stdout, cmd.Stderr = io.Discard, io.Discard
	return cmd.Run()
}

func readTargetCookies(home string, target defaultBrowserTarget, site string) ([]browserCookie, error) {
	switch target.kind {
	case browserKindSafari:
		return readSafariCookiesForSite(home, site)
	case browserKindChromium:
		root := filepath.Join(home, target.userDataDir)
		if _, err := os.ReadDir(root); err != nil && errors.Is(err, os.ErrPermission) {
			return nil, fmt.Errorf("permission_denied: cannot read %s data (%w)", target.name, err)
		}
		var allRows []cookieRow
		var fatalErr error
		for _, dbPath := range chromiumCookieDBs(root) {
			rows, err := readChromiumSiteCookieRows(dbPath, target.keychainService, site)
			if err != nil {
				if isFatalCookieImportError(err) {
					fatalErr = err
				}
				continue
			}
			allRows = append(allRows, rows...)
		}
		if len(allRows) == 0 && fatalErr != nil {
			return nil, fatalErr
		}
		return selectSiteCookies(allRows, site), nil
	default:
		return nil, fmt.Errorf("unsupported browser kind %q", target.kind)
	}
}

func readChromiumSiteCookieRows(path, keychainService, site string) ([]cookieRow, error) {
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

	var names []string
	var whereHost string
	switch site {
	case SiteMessenger:
		names = cookieNames
		whereHost = "(host_key LIKE '%messenger.com%' OR host_key LIKE '%facebook.com%')"
	case SiteInstagram:
		names = instagramCookieNames
		whereHost = "host_key IN ('.instagram.com','instagram.com','www.instagram.com')"
	default:
		return nil, fmt.Errorf("unsupported site %q", site)
	}

	placeholders := strings.TrimSuffix(strings.Repeat("?, ", len(names)), ", ")
	args := make([]any, len(names))
	for i, name := range names {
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

	query := `SELECT ` + selectCols + ` FROM cookies WHERE name IN (` + placeholders + `) AND ` + whereHost
	rows, err := db.Query(query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	nowChromiumMicros := time.Now().UnixMicro() + 11644473600*1_000_000
	var raw []cookieRow
	var key []byte
	for rows.Next() {
		var row cookieRow
		var hasExpires, expiresUTC, lastUpdateUTC int64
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
		if row.value == "" && len(row.encrypted) > 0 {
			if key == nil {
				key, err = chromiumSafeStorageKeyStrict(keychainService)
				if err != nil {
					return nil, err
				}
			}
			row.value = decryptChromiumCookie(row.encrypted, key)
		}
		if row.value != "" {
			raw = append(raw, row)
		}
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return raw, nil
}

func selectSiteCookies(rows []cookieRow, site string) []browserCookie {
	switch site {
	case SiteMessenger:
		cookies := selectBestCookies(rows)
		if !hasRequiredSiteCookies(cookies, SiteMessenger) {
			return nil
		}
		return cookies
	case SiteInstagram:
		cookies := selectInstagramCookies(rows)
		if !hasRequiredSiteCookies(cookies, SiteInstagram) {
			return nil
		}
		return cookies
	default:
		return nil
	}
}

func hasRequiredSiteCookies(cookies []browserCookie, site string) bool {
	switch site {
	case SiteMessenger:
		return hasCookie(cookies, "c_user") && hasCookie(cookies, "xs") && hasCookie(cookies, "datr")
	case SiteInstagram:
		return hasCookie(cookies, "sessionid") && hasCookie(cookies, "csrftoken") && hasCookie(cookies, "ds_user_id")
	default:
		return false
	}
}

func readSafariCookiesForSite(home, site string) ([]browserCookie, error) {
	candidates := []string{
		filepath.Join(home, "Library/Cookies/Cookies.binarycookies"),
		filepath.Join(home, "Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies"),
	}
	now := time.Now()
	var allRows []cookieRow
	var readAny bool
	var lastErr error
	const maxBinaryCookiesBytes = 32 << 20
	for _, path := range candidates {
		info, statErr := os.Stat(path)
		if statErr != nil {
			if errors.Is(statErr, os.ErrPermission) {
				return nil, fmt.Errorf("permission_denied: cannot read Safari cookies (%w)", statErr)
			}
			lastErr = statErr
			continue
		}
		if !info.Mode().IsRegular() || info.Size() > maxBinaryCookiesBytes {
			continue
		}
		data, err := os.ReadFile(path)
		if err != nil {
			if errors.Is(err, os.ErrPermission) {
				return nil, fmt.Errorf("permission_denied: cannot read Safari cookies (%w)", err)
			}
			lastErr = err
			continue
		}
		rows, err := parseSafariBinaryCookies(data, site, now)
		if err != nil {
			lastErr = err
			continue
		}
		readAny = true
		allRows = append(allRows, rows...)
	}
	if !readAny && lastErr != nil {
		return nil, lastErr
	}
	return selectSiteCookies(allRows, site), nil
}

func hostMatchesSite(host, site string) bool {
	normalized := strings.ToLower(strings.TrimSpace(host))
	trimmed := strings.TrimPrefix(normalized, ".")
	switch site {
	case SiteMessenger:
		return trimmed == "messenger.com" || strings.HasSuffix(trimmed, ".messenger.com") ||
			trimmed == "facebook.com" || strings.HasSuffix(trimmed, ".facebook.com")
	case SiteInstagram:
		return trimmed == "instagram.com" || trimmed == "www.instagram.com"
	default:
		return false
	}
}

func allowedCookieNamesForSite(site string) []string {
	switch site {
	case SiteMessenger:
		return cookieNames
	case SiteInstagram:
		return instagramCookieNames
	default:
		return nil
	}
}

func parseSafariBinaryCookies(data []byte, site string, now time.Time) ([]cookieRow, error) {
	if len(data) < 8 || string(data[:4]) != "cook" {
		return nil, errors.New("invalid binarycookies header")
	}
	allowedNames := allowedCookieNamesForSite(site)
	if len(allowedNames) == 0 {
		return nil, fmt.Errorf("unsupported site %q", site)
	}
	const maxBinaryCookiePages = 16384
	numPages := int(binary.BigEndian.Uint32(data[4:8]))
	if numPages < 0 || numPages > maxBinaryCookiePages {
		return nil, errors.New("invalid binarycookies page count")
	}
	headerEnd := 8 + numPages*4
	if headerEnd > len(data) {
		return nil, errors.New("truncated binarycookies page table")
	}
	pageSizes := make([]int, numPages)
	for i := 0; i < numPages; i++ {
		pageSizes[i] = int(binary.BigEndian.Uint32(data[8+i*4 : 12+i*4]))
		if pageSizes[i] < 0 {
			return nil, errors.New("negative binarycookies page size")
		}
	}

	nowUnix := float64(now.Unix())
	offset := headerEnd
	var out []cookieRow
	for _, pageSize := range pageSizes {
		if offset+pageSize > len(data) {
			return nil, errors.New("truncated binarycookies page")
		}
		page := data[offset : offset+pageSize]
		offset += pageSize
		if len(page) < 8 {
			continue
		}
		if page[0] != 0x00 || page[1] != 0x00 || page[2] != 0x01 || page[3] != 0x00 {
			continue
		}
		numCookies := int(binary.LittleEndian.Uint32(page[4:8]))
		tableEnd := 8 + numCookies*4
		if tableEnd > len(page) {
			continue
		}
		for i := 0; i < numCookies; i++ {
			recOffset := int(binary.LittleEndian.Uint32(page[8+i*4 : 12+i*4]))
			if recOffset < 0 || recOffset+56 > len(page) {
				continue
			}
			recSize := int(binary.LittleEndian.Uint32(page[recOffset : recOffset+4]))
			if recSize < 56 || recOffset+recSize > len(page) {
				continue
			}
			rec := page[recOffset : recOffset+recSize]
			urlOff := int(binary.LittleEndian.Uint32(rec[16:20]))
			nameOff := int(binary.LittleEndian.Uint32(rec[20:24]))
			valueOff := int(binary.LittleEndian.Uint32(rec[28:32]))
			expireCF := math.Float64frombits(binary.LittleEndian.Uint64(rec[40:48]))
			createCF := math.Float64frombits(binary.LittleEndian.Uint64(rec[48:56]))

			if expireCF > 0 {
				expireUnix := expireCF + cfAbsoluteTimeEpochOffset
				if expireUnix <= nowUnix {
					continue
				}
			}

			host := readCString(rec, urlOff)
			if !hostMatchesSite(host, site) {
				continue
			}
			name := readCString(rec, nameOff)
			if !contains(allowedNames, name) {
				continue
			}
			value := readCString(rec, valueOff)
			if value == "" {
				continue
			}
			var updatedAt int64
			if createCF > 0 && !math.IsNaN(createCF) && !math.IsInf(createCF, 0) {
				updatedAt = int64((createCF + cfAbsoluteTimeEpochOffset) * 1_000_000)
			}
			out = append(out, cookieRow{
				host:      host,
				name:      name,
				value:     value,
				updatedAt: updatedAt,
			})
		}
	}
	return out, nil
}

func readCString(buf []byte, offset int) string {
	if offset < 0 || offset >= len(buf) {
		return ""
	}
	end := bytes.IndexByte(buf[offset:], 0)
	if end < 0 {
		return string(buf[offset:])
	}
	return string(buf[offset : offset+end])
}
