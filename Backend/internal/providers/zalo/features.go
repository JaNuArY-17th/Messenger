package zalo

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"strconv"
	"strings"

	"github.com/amrakk/zcago/api"
	"github.com/amrakk/zcago/model"
	"messenger-native/backend/internal/infrastructure/httpapi"
)

func randomID() string {
	b := make([]byte, 8)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

// --- Polls (zalolite re-notes/74) ---

func (s *state) createPoll(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	groupID, typ, ok := parseThread(key)
	if !ok || typ != model.ThreadTypeGroup {
		http.Error(w, "Invalid group", 400)
		return
	}
	var in struct {
		Question          string   `json:"question"`
		Options           []string `json:"options"`
		ExpiredTime       int64    `json:"expiredTime"`
		AllowMultiChoices bool     `json:"allowMultiChoices"`
		AllowAddNewOption bool     `json:"allowAddNewOption"`
		HideVotePreview   bool     `json:"hideVotePreview"`
		IsAnonymous       bool     `json:"isAnonymous"`
	}
	if !decode(w, r, &in) {
		return
	}

	if strings.TrimSpace(in.Question) == "" || len(in.Options) < 2 {
		http.Error(w, "Question and at least 2 options required", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	res, err := c.CreatePoll(r.Context(), groupID, api.CreatePollOptions{
		Question:          strings.TrimSpace(in.Question),
		Options:           in.Options,
		ExpiredTime:       in.ExpiredTime,
		AllowMultiChoices: in.AllowMultiChoices,
		AllowAddNewOption: in.AllowAddNewOption,
		HideVotePreview:   in.HideVotePreview,
		IsAnonymous:       in.IsAnonymous,
	})
	if err != nil {
		http.Error(w, "Create poll failed", 502)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, res)
}

func (s *state) getPollDetail(w http.ResponseWriter, r *http.Request) {
	pollID, err := strconv.Atoi(r.PathValue("pollID"))
	if err != nil || pollID <= 0 {
		http.Error(w, "Invalid poll ID", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	res, err := c.GetPollDetail(r.Context(), pollID)
	if err != nil {
		http.Error(w, "Poll unavailable", 502)
		return
	}
	httpapi.WriteJSON(w, res)
}

func (s *state) votePoll(w http.ResponseWriter, r *http.Request) {
	pollID, err := strconv.Atoi(r.PathValue("pollID"))
	if err != nil || pollID <= 0 {
		http.Error(w, "Invalid poll ID", 400)
		return
	}
	var in struct {
		OptionIDs []int `json:"optionIDs"`
	}
	if !decode(w, r, &in) || len(in.OptionIDs) == 0 {
		http.Error(w, "Invalid vote", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	res, err := c.VotePoll(r.Context(), strconv.Itoa(pollID), in.OptionIDs...)
	if err != nil {
		http.Error(w, "Vote failed", 502)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, res)
}

func (s *state) lockPoll(w http.ResponseWriter, r *http.Request) {
	pollID, err := strconv.Atoi(r.PathValue("pollID"))
	if err != nil || pollID <= 0 {
		http.Error(w, "Invalid poll ID", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	if _, err := c.LockPoll(r.Context(), pollID); err != nil {
		http.Error(w, "Lock poll failed", 502)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "locked"})
}

// --- Reminders ---

func (s *state) listReminders(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	threadID, typ, ok := parseThread(key)
	if !ok {
		http.Error(w, "Invalid thread", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	res, err := c.GetReminderList(r.Context(), threadID, typ, model.OffsetPaginationOptions{Page: 1, Count: 20})
	if err != nil {
		http.Error(w, "Reminders unavailable", 502)
		return
	}
	// ReminderResponse stores its payload in private fields.
	type reminder struct {
		ID        string `json:"id"`
		Title     string `json:"title"`
		StartTime int64  `json:"startTime"`
	}
	items := []reminder{}
	if res.User() != nil {
		for _, item := range *res.User() {
			items = append(items, reminder{ID: item.ReminderID, Title: item.Params.Title, StartTime: item.StartTime})
		}
	} else if res.Group() != nil {
		for _, item := range *res.Group() {
			items = append(items, reminder{ID: item.ID, Title: item.Params.Title, StartTime: item.StartTime})
		}
	}
	httpapi.WriteJSON(w, items)
}

func (s *state) createReminder(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	threadID, typ, ok := parseThread(key)
	var in struct {
		Title     string `json:"title"`
		Emoji     string `json:"emoji"`
		StartTime int64  `json:"startTime"`
	}
	if !decode(w, r, &in) || !ok || strings.TrimSpace(in.Title) == "" {
		http.Error(w, "Invalid reminder", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	res, err := c.CreateReminder(r.Context(), threadID, typ, api.CreateReminderOptions{
		Title:     strings.TrimSpace(in.Title),
		Emoji:     in.Emoji,
		StartTime: in.StartTime,
		Repeat:    model.RepeatNone,
	})
	if err != nil {
		http.Error(w, "Create reminder failed", 502)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, res)
}

func (s *state) removeReminder(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	threadID, typ, ok := parseThread(key)
	reminderID := strings.TrimSpace(r.PathValue("reminderID"))
	if !ok || reminderID == "" {
		http.Error(w, "Invalid reminder", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	if _, err := c.RemoveReminder(r.Context(), reminderID, typ, threadID); err != nil {
		http.Error(w, "Remove reminder failed", 502)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "removed"})
}

// --- Quick messages ---

func (s *state) listQuickMessages(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	res, err := c.GetQuickMessageList(r.Context())
	if err != nil {
		http.Error(w, "Quick messages unavailable", 502)
		return
	}
	httpapi.WriteJSON(w, res)
}

func validPrivacySetting(key string, value int) bool {
	switch key {
	case "show_online_status", "display_seen_status", "add_friend_via_phone", "add_friend_via_qr", "add_friend_via_group", "add_friend_via_contact", "display_on_recommend_friend":
		return value == 0 || value == 1
	case "view_birthday":
		return value >= 0 && value <= 2
	case "receive_message":
		return value == 1 || value == 2
	case "accept_stranger_call":
		return value >= 2 && value <= 4
	}
	return false
}

func publicPrivacySettings(raw json.RawMessage) (map[string]int, error) {
	var data map[string]json.RawMessage
	if err := json.Unmarshal(raw, &data); err != nil {
		return nil, err
	}
	out := map[string]int{}
	for key, value := range data {
		if string(value) == "null" {
			continue
		}
		var number int
		if err := json.Unmarshal(value, &number); err != nil {
			var boolean bool
			if json.Unmarshal(value, &boolean) != nil {
				continue
			}
			if boolean {
				number = 1
			}
		}
		if validPrivacySetting(key, number) || (key == "setting_2FA_status" && (number == 0 || number == 1)) {
			out[key] = number
		}
	}
	return out, nil
}

func (s *state) getAccountSettings(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	sc, err := c.GetContext()
	if err != nil {
		http.Error(w, "Settings unavailable", 502)
		return
	}
	raw, err := serviceRequest(r.Context(), sc, "auth", "/api/setting/me", map[string]any{})
	if err != nil {
		http.Error(w, "Settings unavailable", 502)
		return
	}
	settings, err := publicPrivacySettings(raw)
	if err != nil {
		http.Error(w, "Invalid settings", 502)
		return
	}
	httpapi.WriteJSON(w, settings)
}

func (s *state) updateAccountSettings(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Type  string `json:"type"`
		Value int    `json:"value"`
	}
	if !decode(w, r, &in) || !validPrivacySetting(in.Type, in.Value) {
		http.Error(w, "Invalid setting", 400)
		return
	}
	// Never allow changing 2FA through the generic setting updater (re-notes/47).
	if in.Type == "setting_2FA_status" {
		http.Error(w, "Use /v1/zalo/settings/2fa for 2FA changes", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	if _, err := c.UpdateSetting(r.Context(), api.UpdateSettingType(in.Type), in.Value); err != nil {
		http.Error(w, "Update setting failed", 502)
		return
	}
	// Always re-read effective settings from server after mutation (re-notes/47).
	s.getAccountSettings(w, r)
}

func (s *state) updateTwoFactor(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Enable    bool   `json:"enable"`
		SubmitOTP bool   `json:"submitOTP"`
		OTP       string `json:"otp,omitempty"`
	}
	if !decode(w, r, &in) {
		return
	}
	if in.SubmitOTP {
		otp := strings.TrimSpace(in.OTP)
		if len(otp) < 4 || len(otp) > 12 || strings.Trim(otp, "0123456789") != "" {
			http.Error(w, "Invalid OTP", 400)
			return
		}
	}
	account := httpapi.AccountID(r.Context())
	s.mu.RLock()
	c := s.client
	s.mu.RUnlock()
	if c == nil || c.GetOwnID() != account {
		http.Error(w, "Not signed in", 401)
		return
	}
	sc, err := c.GetContext()
	if err != nil {
		http.Error(w, "Session unavailable", 409)
		return
	}
	updateType := 2
	if in.Enable {
		updateType = 1
	}
	submitOTP := 0
	if in.SubmitOTP {
		submitOTP = 1
	}
	payload := map[string]any{
		"updateType": updateType,
		"submitOTP":  submitOTP,
		"imei":       sc.IMEI(),
	}
	if in.SubmitOTP && strings.TrimSpace(in.OTP) != "" {
		payload["otp"] = strings.TrimSpace(in.OTP)
	}
	// Never log or persist OTP (zalolite re-notes/47).
	_, err = serviceRequest(r.Context(), sc, "auth", "/api/update/setting/2FA", payload)
	if err != nil {
		http.Error(w, "2FA request failed", 502)
		return
	}
	httpapi.WriteJSON(w, map[string]string{"state": "requested"})
}
