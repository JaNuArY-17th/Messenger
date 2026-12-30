package zalo

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
)

func isWithinDir(root, target string) bool {
	if root == "" || target == "" {
		return false
	}
	rel, err := filepath.Rel(root, target)
	if err != nil {
		return false
	}
	return rel == "." || (rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator)))
}

func isForbiddenHomeSubpath(home, target string) bool {
	if home == "" {
		return false
	}
	rel, err := filepath.Rel(home, target)
	if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return false
	}
	parts := strings.Split(rel, string(filepath.Separator))
	if len(parts) == 0 {
		return false
	}
	switch parts[0] {
	case ".ssh", ".gnupg", ".aws", ".kube", ".docker", ".config":
		return true
	case "Library":
		if len(parts) > 1 && parts[1] == "Keychains" {
			return true
		}
	}
	return false
}

func (s *state) allowedUploadRoots() []string {
	var roots []string
	if s != nil && s.dataDir != "" {
		if resolved, err := filepath.EvalSymlinks(s.dataDir); err == nil {
			roots = append(roots, resolved)
		} else {
			roots = append(roots, filepath.Clean(s.dataDir))
		}
		customStickers := filepath.Join(filepath.Dir(s.dataDir), "CustomStickers")
		if resolved, err := filepath.EvalSymlinks(customStickers); err == nil {
			roots = append(roots, resolved)
		} else {
			roots = append(roots, filepath.Clean(customStickers))
		}
	}
	return roots
}

// resolveSafeUploadFile validates that rawPath is an existing, non-symlink regular file
// inside an app-managed upload/staging directory and within maxBytes (if maxBytes > 0).
func (s *state) resolveSafeUploadFile(rawPath string, maxBytes int64) (string, os.FileInfo, error) {
	clean := filepath.Clean(strings.TrimSpace(rawPath))
	if clean == "" || clean == "." || strings.ContainsRune(rawPath, 0) || !filepath.IsAbs(clean) {
		return "", nil, errors.New("invalid path")
	}
	linfo, err := os.Lstat(clean)
	if err != nil || linfo.Mode()&os.ModeSymlink != 0 || !linfo.Mode().IsRegular() {
		return "", nil, errors.New("invalid file")
	}
	if maxBytes > 0 && (linfo.Size() <= 0 || linfo.Size() > maxBytes) {
		return "", nil, errors.New("invalid file size")
	}
	resolved, err := filepath.EvalSymlinks(clean)
	if err != nil {
		return "", nil, errors.New("invalid file")
	}
	for _, root := range s.allowedUploadRoots() {
		if isWithinDir(root, resolved) {
			return resolved, linfo, nil
		}
	}
	return "", nil, errors.New("path outside allowed directory")
}

// resolveSafeUserFile validates user-selected paths for backup/export operations:
// rejects symlinks, requires absolute path, optional extension allowlist, and restricts
// to app dataDir or non-sensitive user home subdirectories.
func (s *state) resolveSafeUserFile(rawPath string, allowedExts []string, mustExist bool) (string, os.FileInfo, error) {
	clean := filepath.Clean(strings.TrimSpace(rawPath))
	if clean == "" || clean == "." || strings.ContainsRune(rawPath, 0) || !filepath.IsAbs(clean) {
		return "", nil, errors.New("invalid path")
	}
	if len(allowedExts) > 0 {
		lower := strings.ToLower(clean)
		matched := false
		for _, ext := range allowedExts {
			if strings.HasSuffix(lower, ext) {
				matched = true
				break
			}
		}
		if !matched {
			return "", nil, errors.New("unsupported file extension")
		}
	}

	home, _ := os.UserHomeDir()
	resolvedHome := home
	if home != "" {
		if r, err := filepath.EvalSymlinks(home); err == nil {
			resolvedHome = r
		}
	}

	var resolvedTarget string
	var info os.FileInfo
	if mustExist {
		linfo, err := os.Lstat(clean)
		if err != nil || linfo.Mode()&os.ModeSymlink != 0 || !linfo.Mode().IsRegular() {
			return "", nil, errors.New("invalid file")
		}
		resolved, err := filepath.EvalSymlinks(clean)
		if err != nil {
			return "", nil, errors.New("invalid file")
		}
		resolvedTarget = resolved
		info = linfo
	} else {
		if linfo, err := os.Lstat(clean); err == nil {
			if linfo.Mode()&os.ModeSymlink != 0 {
				return "", nil, errors.New("symlink not allowed")
			}
		}
		parentDir := filepath.Dir(clean)
		resolvedParent, err := filepath.EvalSymlinks(parentDir)
		if err != nil {
			return "", nil, errors.New("invalid parent directory")
		}
		resolvedTarget = filepath.Join(resolvedParent, filepath.Base(clean))
	}

	for _, root := range s.allowedUploadRoots() {
		if isWithinDir(root, resolvedTarget) {
			return resolvedTarget, info, nil
		}
	}
	if resolvedHome != "" && isWithinDir(resolvedHome, resolvedTarget) && !isForbiddenHomeSubpath(resolvedHome, resolvedTarget) {
		return resolvedTarget, info, nil
	}
	if tmpDir := os.TempDir(); tmpDir != "" {
		resolvedTmp := tmpDir
		if r, err := filepath.EvalSymlinks(tmpDir); err == nil {
			resolvedTmp = r
		}
		if isWithinDir(resolvedTmp, resolvedTarget) {
			return resolvedTarget, info, nil
		}
	}
	return "", nil, errors.New("path outside allowed directory")
}
