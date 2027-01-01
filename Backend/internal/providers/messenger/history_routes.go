package messenger

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/securehistory"
)

type historyStatus struct {
	Available     bool   `json:"available"`
	Enrolled      bool   `json:"enrolled"`
	BackfillState string `json:"backfillState"`
	State         string `json:"state"`
}

func registerHistoryRoutes(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("GET /v1/history/status", func(w http.ResponseWriter, r *http.Request) {
		state.historyMu.Lock()
		defer state.historyMu.Unlock()
		client, userID, ok := connectedHistoryClient(state)
		if !ok {
			http.Error(w, "Messenger is not connected", http.StatusUnauthorized)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 45*time.Second)
		defer cancel()
		device, err := readHistoryDevice(ctx, state.db, userID)
		if err != nil {
			http.Error(w, "encrypted history state is unavailable", http.StatusInternalServerError)
			return
		}
		if device != nil && device.ID != "" {
			backfillState, err := encryptedBackfillState(ctx, state.db, userID)
			if err != nil {
				http.Error(w, "encrypted history progress is unavailable", http.StatusInternalServerError)
				return
			}
			writeJSON(w, historyStatus{Available: true, Enrolled: true, BackfillState: backfillState, State: "enrolled"})
			return
		}
		_, err = client.GetSecureHistoryClient().GetBackup(ctx)
		if errors.Is(err, securehistory.ErrNoPINBackup) {
			writeJSON(w, historyStatus{State: "unavailable"})
			return
		}
		if err != nil {
			http.Error(w, "encrypted history status is unavailable", http.StatusBadGateway)
			return
		}
		backfillState, err := encryptedBackfillState(ctx, state.db, userID)
		if err != nil {
			http.Error(w, "encrypted history progress is unavailable", http.StatusInternalServerError)
			return
		}
		writeJSON(w, historyStatus{Available: true, Enrolled: device != nil && device.ID != "", BackfillState: backfillState, State: historyDeviceState(device)})
	})

	mux.HandleFunc("POST /v1/history/reset", func(w http.ResponseWriter, r *http.Request) {
		state.historyMu.Lock()
		defer state.historyMu.Unlock()
		state.mu.RLock()
		userID := state.userID
		state.mu.RUnlock()
		if userID <= 0 {
			http.Error(w, "not signed in", http.StatusUnauthorized)
			return
		}
		if state.db != nil {
			if _, err := state.db.ExecContext(r.Context(), `DELETE FROM backend_meta WHERE key=? OR key LIKE ?`, historyDeviceKey(userID), fmt.Sprintf("secure_history_backfill:%d:%%", userID)); err != nil {
				http.Error(w, "history reset failed", http.StatusInternalServerError)
				return
			}
		}
		writeJSON(w, historyStatus{Available: true, Enrolled: false, State: "pin_required"})
	})

	mux.HandleFunc("POST /v1/history/restore", func(w http.ResponseWriter, r *http.Request) {
		var input struct {
			PIN          string `json:"pin"`
			RecoveryCode string `json:"recoveryCode"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
		if err := json.NewDecoder(r.Body).Decode(&input); err != nil {
			http.Error(w, "invalid restore request", http.StatusBadRequest)
			return
		}
		input.PIN = strings.TrimSpace(input.PIN)
		input.RecoveryCode = strings.ToUpper(strings.TrimSpace(input.RecoveryCode))
		if (input.PIN == "") == (input.RecoveryCode == "") {
			http.Error(w, "provide either a PIN or a recovery code", http.StatusBadRequest)
			return
		}
		if input.PIN != "" && (len(input.PIN) != 6 || !digitsOnly(input.PIN)) {
			http.Error(w, "PIN must contain exactly six digits", http.StatusBadRequest)
			return
		}
		if input.RecoveryCode != "" && len(input.RecoveryCode) != 40 {
			http.Error(w, "recovery code must contain 40 characters", http.StatusBadRequest)
			return
		}

		state.historyMu.Lock()
		defer state.historyMu.Unlock()
		client, userID, ok := connectedHistoryClient(state)
		if !ok {
			http.Error(w, "Messenger is not connected", http.StatusUnauthorized)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 90*time.Second)
		defer cancel()
		device, err := readHistoryDevice(ctx, state.db, userID)
		if err != nil {
			http.Error(w, "encrypted history state is unavailable", http.StatusInternalServerError)
			return
		}
		if device != nil && device.ID != "" {
			backfillState, _ := encryptedBackfillState(ctx, state.db, userID)
			writeJSON(w, historyStatus{Available: true, Enrolled: true, BackfillState: backfillState, State: "already_enrolled"})
			return
		}
		backup, err := client.GetSecureHistoryClient().GetBackup(ctx)
		if err != nil {
			writeHistoryStageError(w, "backup_load_failed", err)
			return
		}
		var recoveryCode []byte
		if input.PIN != "" {
			recovery, recoverErr := client.GetSecureHistoryClient().RecoverPIN(ctx, backup, input.PIN)
			if recoverErr != nil {
				writeHistoryRestoreError(w, recoverErr)
				return
			}
			recoveryCode = recovery.Code
		} else {
			recoveryCode = []byte(input.RecoveryCode)
		}

		historyClient := client.GetSecureHistoryClient()
		virtualDevice, err := historyClient.GetVirtualDevice(ctx, backup, userID, recoveryCode)
		if err != nil {
			writeHistoryRestoreError(w, err)
			return
		}
		epochs, err := virtualDevice.DeriveEpochs()
		if err != nil {
			writeHistoryStageError(w, "key_derivation_failed", err)
			return
		}
		waDevice, err := getOrRegisterE2EEDevice(ctx, state, client, userID)
		if err != nil {
			writeHistoryStageError(w, "device_registration_failed", err)
			return
		}
		enrollment, err := virtualDevice.PrepareDevice(backup.ID, historyClient.RegistrationID, waDevice.IdentityKey, epochs)
		if err != nil {
			writeHistoryStageError(w, "device_prepare_failed", err)
			return
		}
		enrolledDevice, err := historyClient.AddDevice(ctx, enrollment)
		if err != nil {
			writeHistoryRestoreError(w, err)
			return
		}
		if err := saveHistoryDevice(ctx, state.db, userID, enrolledDevice); err != nil {
			http.Error(w, "history device was enrolled but local state could not be saved", http.StatusInternalServerError)
			return
		}
		go runEncryptedHistoryBackfill(state, client, userID)
		writeJSON(w, historyStatus{Available: true, Enrolled: true, BackfillState: "pending", State: "enrolled"})
	})
}
