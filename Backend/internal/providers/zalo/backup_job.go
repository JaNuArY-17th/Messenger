package zalo

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"io"
	"net/http"
	"strings"
	"sync"
	"sync/atomic"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

type backupImportProgress struct {
	bytes atomic.Int64
	total int64
}
type backupProgressReader struct {
	ctx      context.Context
	reader   io.Reader
	progress *backupImportProgress
}

func (r *backupProgressReader) Read(p []byte) (int, error) {
	if err := r.ctx.Err(); err != nil {
		return 0, err
	}
	n, err := r.reader.Read(p)
	if r.progress != nil {
		r.progress.bytes.Add(int64(n))
	}
	return n, err
}

type backupImportJob struct {
	id, account, state, message, keySource string
	imported, skipped, linked              int
	progress                               backupImportProgress
	cancel                                 context.CancelFunc
}
type backupJobResult struct {
	ID          string `json:"id"`
	State       string `json:"state"`
	Message     string `json:"message,omitempty"`
	KeySource   string `json:"keySource,omitempty"`
	Imported    int    `json:"imported"`
	Skipped     int    `json:"skipped"`
	MediaLinked int    `json:"mediaLinked"`
	Bytes       int64  `json:"bytes"`
	Total       int64  `json:"total"`
}

var backupJobsStore sync.Map // *state -> map[string]*backupImportJob

func (s *state) accountBackupJobsLocked() map[string]*backupImportJob {
	if raw, ok := backupJobsStore.Load(s); ok {
		return raw.(map[string]*backupImportJob)
	}
	m := make(map[string]*backupImportJob)
	actual, _ := backupJobsStore.LoadOrStore(s, m)
	return actual.(map[string]*backupImportJob)
}

func (s *state) getAccountBackupJobLocked(account string) *backupImportJob {
	if account == "" {
		return nil
	}
	return s.accountBackupJobsLocked()[account]
}

func (s *state) setAccountBackupJobLocked(account string, job *backupImportJob) {
	s.accountBackupJobsLocked()[account] = job
	s.backupJob = job
}

func (j *backupImportJob) snapshot() backupJobResult {
	return backupJobResult{j.id, j.state, j.message, j.keySource, j.imported, j.skipped, j.linked, j.progress.bytes.Load(), j.progress.total}
}

func (s *state) startBackupImport(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Path string `json:"path"`
		Key  string `json:"key"`
	}
	if !decode(w, r, &in) || strings.TrimSpace(in.Path) == "" {
		http.Error(w, "Invalid backup import request", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	if account == "" {
		http.Error(w, "Not signed in", 401)
		return
	}
	archive, info, err := s.resolveSafeUserFile(in.Path, []string{".zip"}, true)
	if err != nil || info.Size() < 512 {
		http.Error(w, "Invalid backup file", 400)
		return
	}
	var token [16]byte
	if _, err = rand.Read(token[:]); err != nil {
		http.Error(w, "Could not start import", 500)
		return
	}
	s.backupJobMu.Lock()
	if cur := s.getAccountBackupJobLocked(account); cur != nil && (cur.state == "running" || cur.state == "canceling") {
		s.backupJobMu.Unlock()
		http.Error(w, "A backup import is already running", 409)
		return
	}
	parent := s.ctx
	if parent == nil {
		parent = context.Background()
	}
	ctx, cancel := context.WithCancel(parent)
	job := &backupImportJob{id: hex.EncodeToString(token[:]), account: account, state: "running", cancel: cancel}
	job.progress.total = info.Size()
	s.setAccountBackupJobLocked(account, job)
	result := job.snapshot()
	s.backupJobMu.Unlock()
	go func() {
		defer cancel()
		candidates := []string{}
		key := strings.TrimSpace(in.Key)
		source := "manual"
		if key != "" {
			candidates = append(candidates, key)
		} else {
			source = "auto"
			candidates = zaloPCBackupKeyCandidates(account)
			s.mu.RLock()
			client := s.client
			s.mu.RUnlock()
			if client != nil && client.GetOwnID() == account {
				if sc, e := client.GetContext(); e == nil {
					for _, typ := range []uint{zaloPCType, zaloWebType} {
						if ctx.Err() != nil {
							break
						}
						if d, e := fetchLoginInfoDKey(ctx, sc, typ); e == nil && d != "" {
							candidates = append(candidates, d)
						}
					}
				}
			}
		}
		var imported, skipped, linked int
		var importErr error = errInvalidBackupKey
		for _, candidate := range candidates {
			if ctx.Err() != nil {
				importErr = ctx.Err()
				break
			}
			job.progress.bytes.Store(0)
			imported, skipped, importErr = s.importZlZipBackupContext(ctx, archive, candidate, account, &linked, &job.progress)
			if !errors.Is(importErr, errInvalidBackupKey) {
				break
			}
		}
		s.backupJobMu.Lock()
		defer s.backupJobMu.Unlock()
		job.imported, job.skipped, job.linked = imported, skipped, linked
		job.keySource = source
		switch {
		case ctx.Err() != nil:
			job.state = "canceled"
		case errors.Is(importErr, errInvalidBackupKey) && source == "auto":
			job.state = "key_required"
			job.message = "Could not auto-detect backup key"
		case importErr != nil:
			job.state = "failed"
			job.message = "Could not import the selected backup file"
		default:
			job.state = "completed"
		}
	}()
	httpapi.WriteJSON(w, result)
}

func (s *state) backupImportStatus(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	s.backupJobMu.Lock()
	defer s.backupJobMu.Unlock()
	job := s.getAccountBackupJobLocked(account)
	if job == nil || job.account != account || job.id != r.PathValue("id") {
		http.Error(w, "Import not found", 404)
		return
	}
	httpapi.WriteJSON(w, job.snapshot())
}

func (s *state) currentBackupImport(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	s.backupJobMu.Lock()
	defer s.backupJobMu.Unlock()
	job := s.getAccountBackupJobLocked(account)
	if job == nil || job.account != account {
		http.Error(w, "Import not found", 404)
		return
	}
	httpapi.WriteJSON(w, job.snapshot())
}
func (s *state) cancelBackupImport(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	s.backupJobMu.Lock()
	defer s.backupJobMu.Unlock()
	job := s.getAccountBackupJobLocked(account)
	if job == nil || job.account != account || job.id != r.PathValue("id") {
		http.Error(w, "Import not found", 404)
		return
	}
	if job.state == "running" {
		job.state = "canceling"
		job.cancel()
	}
	httpapi.WriteJSON(w, job.snapshot())
}
