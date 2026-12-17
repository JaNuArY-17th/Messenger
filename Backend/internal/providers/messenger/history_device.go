package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"strings"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/securehistory"
)

func connectedHistoryClient(state *messengerRuntime) (*messagix.Client, int64, bool) {
	state.mu.RLock()
	defer state.mu.RUnlock()
	return state.client, state.userID, state.client != nil && state.status == "connected" && state.userID > 0
}

func readHistoryDevice(ctx context.Context, db *sql.DB, userID int64) (*securehistory.Device, error) {
	var raw string
	err := db.QueryRowContext(ctx, `SELECT value FROM backend_meta WHERE key=?`, historyDeviceKey(userID)).Scan(&raw)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var device securehistory.Device
	if err := json.Unmarshal([]byte(raw), &device); err != nil {
		return nil, err
	}
	return &device, nil
}

func saveHistoryDevice(ctx context.Context, db *sql.DB, userID int64, device *securehistory.Device) error {
	encoded, err := json.Marshal(device)
	if err != nil {
		return err
	}
	_, err = db.ExecContext(ctx, `INSERT INTO backend_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value`, historyDeviceKey(userID), string(encoded))
	return err
}

func historyDeviceKey(userID int64) string {
	return "secure_history_device:" + strconv.FormatInt(userID, 10)
}

func historyDeviceState(device *securehistory.Device) string {
	if device != nil && device.ID != "" {
		return "enrolled"
	}
	return "pin_required"
}

func encryptedBackfillState(ctx context.Context, db *sql.DB, userID int64) (string, error) {
	var total, complete, failed int
	if err := db.QueryRowContext(ctx, `SELECT COUNT(*) FROM threads WHERE is_e2ee=1`).Scan(&total); err != nil {
		return "unknown", err
	}
	if total == 0 {
		return "pending", nil
	}
	rows, err := db.QueryContext(ctx, `SELECT value FROM backend_meta WHERE key LIKE ?`, "secure_history_backfill:"+strconv.FormatInt(userID, 10)+":%")
	if err != nil {
		return "unknown", err
	}
	defer rows.Close()
	for rows.Next() {
		var raw string
		if err := rows.Scan(&raw); err != nil {
			return "unknown", err
		}
		var cursor encryptedBackfillCursor
		if json.Unmarshal([]byte(raw), &cursor) != nil {
			failed++
		} else if cursor.Complete {
			complete++
		}
	}
	if err := rows.Err(); err != nil {
		return "unknown", err
	}
	if failed > 0 {
		return "failed", nil
	}
	if complete >= total {
		return "complete", nil
	}
	return "running", nil
}

func digitsOnly(value string) bool {
	for _, char := range value {
		if char < '0' || char > '9' {
			return false
		}
	}
	return true
}

func writeHistoryStageError(w http.ResponseWriter, stage string, err error) {
	detail := ""
	switch {
	case errors.Is(err, context.DeadlineExceeded):
		detail = "timed_out"
	case errors.Is(err, securehistory.ErrNoPINBackup):
		detail = "no_backup"
	case err != nil && strings.Contains(err.Error(), "timed out"):
		detail = "timed_out"
	case err != nil:
		detail = strings.TrimSpace(err.Error())
		if len(detail) > 220 {
			detail = detail[:220]
		}
	}
	writeJSON(w, map[string]string{"state": stage, "error": detail})
}

func writeHistoryRestoreError(w http.ResponseWriter, err error) {
	var recoveryErr *securehistory.RecoveryError
	if errors.As(err, &recoveryErr) {
		writeJSON(w, map[string]any{"state": "invalid_pin", "error": recoveryErr.Code, "attemptsRemaining": recoveryErr.AttemptsRemaining})
		return
	}
	var enrollmentErr *securehistory.EnrollmentError
	if errors.As(err, &enrollmentErr) {
		writeJSON(w, map[string]string{"state": "enrollment_failed", "error": enrollmentErr.Code})
		return
	}
	if errors.Is(err, context.DeadlineExceeded) {
		writeJSON(w, map[string]string{"state": "restore_failed", "error": "timed_out"})
		return
	}
	writeJSON(w, map[string]string{"state": "restore_failed", "error": "Encrypted history restoration failed."})
}
