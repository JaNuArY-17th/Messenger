package zalo

import (
	"encoding/json"
	"net/http"
	"strings"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

type zaloDetailedProfile struct {
	UserID       string `json:"userID"`
	DisplayName  string `json:"displayName"`
	ZaloName     string `json:"zaloName,omitempty"`
	AvatarURL    string `json:"avatarURL,omitempty"`
	CoverURL     string `json:"coverURL,omitempty"`
	PhoneNumber  string `json:"phoneNumber,omitempty"`
	Status       string `json:"status,omitempty"`
	Gender       *int   `json:"gender,omitempty"`
	SDOB         string `json:"sdob,omitempty"`
	IsOfficial   bool   `json:"isOfficial"`
	Friendship   string `json:"friendship,omitempty"`
	FullProfile  bool   `json:"fullProfile"`
	ProfileState string `json:"profileState"`
}

func profileMap(raw []byte, userID string, collectionKeys ...string) map[string]any {
	var root any
	if json.Unmarshal(raw, &root) != nil {
		return nil
	}
	ids := []string{userID, userID + "_0"}
	var find func(any) map[string]any
	find = func(value any) map[string]any {
		switch node := value.(type) {
		case map[string]any:
			for _, key := range collectionKeys {
				if profiles, ok := node[key].(map[string]any); ok {
					for _, id := range ids {
						if profile, ok := profiles[id].(map[string]any); ok {
							return profile
						}
					}
				}
			}
			for _, child := range node {
				if profile := find(child); profile != nil {
					return profile
				}
			}
		case []any:
			for _, child := range node {
				if profile := find(child); profile != nil {
					return profile
				}
			}
		case string:
			if json.Valid([]byte(node)) {
				var nested any
				if json.Unmarshal([]byte(node), &nested) == nil {
					return find(nested)
				}
			}
		}
		return nil
	}
	return find(root)
}

func profileText(profile map[string]any, keys ...string) string {
	for _, key := range keys {
		if value := richString(profile[key]); value != "" {
			return value
		}
	}
	return ""
}

func isOfficialProfile(profile map[string]any) bool {
	if anyInt(profile["type"]) > 0 {
		return true
	}
	if info, ok := profile["oaInfo"].(map[string]any); ok && len(info) > 0 {
		return true
	}
	return profile["oa_status"] != nil
}

func applySocialProfile(out *zaloDetailedProfile, profile map[string]any) {
	if profile == nil {
		return
	}
	out.FullProfile = true
	out.ProfileState = "full"
	out.ZaloName = profileText(profile, "zaloName")
	if name := profileText(profile, "displayName", "zaloName"); name != "" {
		out.DisplayName = name
	}
	if avatar := richTrustedMediaURL(profileText(profile, "avatar", "avt")); avatar != "" {
		out.AvatarURL = avatar
	}
	if cover := richTrustedMediaURL(profileText(profile, "cover")); cover != "" {
		out.CoverURL = cover
	}
	out.PhoneNumber = profileText(profile, "phoneNumber", "phone")
	out.Status = profileText(profile, "status", "statusMsg")
	if value, exists := profile["gender"]; exists && value != nil {
		gender := anyInt(value)
		out.Gender = &gender
	}
	out.SDOB = profileText(profile, "sdob", "birthday")
	out.IsOfficial = isOfficialProfile(profile)
}

func applyMiniProfile(out *zaloDetailedProfile, profile map[string]any) {
	if profile == nil {
		return
	}
	if name := profileText(profile, "displayName", "zaloName"); name != "" {
		out.DisplayName = name
	}
	if name := profileText(profile, "zaloName"); name != "" {
		out.ZaloName = name
	}
	if avatar := richTrustedMediaURL(profileText(profile, "avatar", "avt")); avatar != "" {
		out.AvatarURL = avatar
	}
	if out.DisplayName != "" || out.AvatarURL != "" {
		out.ProfileState = "limited"
	}
}

func (s *state) getProfile(w http.ResponseWriter, r *http.Request) {
	uid := strings.TrimPrefix(strings.TrimSpace(r.PathValue("id")), "u-")
	if uid == "" {
		http.Error(w, "Invalid user ID", 400)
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
	sc, err := c.GetContext()
	if err != nil {
		http.Error(w, "Not signed in", 401)
		return
	}

	out := zaloDetailedProfile{UserID: uid, ProfileState: "unavailable"}
	if s.db != nil {
		_ = s.db.QueryRowContext(r.Context(), "SELECT title, avatar FROM zalo_contacts WHERE account=? AND id=?", account, uid).Scan(&out.DisplayName, &out.AvatarURL)
		if out.DisplayName != "" || out.AvatarURL != "" {
			out.ProfileState = "cached"
		}
	}

	// Best-effort full social profile
	if raw, err := serviceRequest(r.Context(), sc, "profile", "/api/social/friend/getprofiles", map[string]any{
		"phonebook_version": 0,
		"friend_pversion_map": []string{
			uid + "_0",
		},
		"avatar_size":        240,
		"language":           "vi",
		"show_online_status": 1,
		"imei":               sc.IMEI(),
	}); err == nil && len(raw) > 0 {
		applySocialProfile(&out, profileMap(raw, uid, "changed_profiles"))
	}

	// The SDK profile endpoint can provide fields when the primary response omitted them.
	if !out.FullProfile {
		if info, err := c.GetUserInfo(r.Context(), uid); err == nil && info != nil {
			p, ok := info.ChangedProfiles[uid]
			if !ok {
				p, ok = info.ChangedProfiles[uid+"_0"]
			}
			if ok {
				applySocialProfile(&out, map[string]any{
					"displayName": p.DisplayName, "zaloName": p.ZaloName, "avatar": p.Avatar,
					"cover": p.Cover, "phoneNumber": p.PhoneNumber, "status": p.Status,
					"gender": int(p.Gender), "sdob": p.Sdob,
				})
			}
		}
	}

	// Zalo's group member endpoint returns mini profiles (name/avatar) for contacts
	// whose extended social profile is unavailable.
	if !out.FullProfile {
		if raw, err := servicePostRequest(r.Context(), sc, "profile", "/api/social/group/members", map[string]any{
			"friend_pversion_map": []string{uid + "_0"},
		}); err == nil && len(raw) > 0 {
			applyMiniProfile(&out, profileMap(raw, uid, "profiles"))
		}
	}

	// Best-effort friendship status
	if !out.IsOfficial && uid != account {
		if raw, err := serviceRequest(r.Context(), sc, "friend", "/api/friend/reqstatus", map[string]any{
			"fid":  uid,
			"imei": sc.IMEI(),
		}); err == nil && len(raw) > 0 {
			var st struct {
				IsFriend    int `json:"is_friend"`
				IsRequested int `json:"is_requested"`
				IsRequest   int `json:"is_request"`
			}
			if json.Unmarshal(raw, &st) == nil {
				switch {
				case st.IsFriend == 1:
					out.Friendship = "friend"
				case st.IsRequested == 1:
					out.Friendship = "incoming"
				case st.IsRequest == 1:
					out.Friendship = "outgoing"
				default:
					out.Friendship = "none"
				}
			}
		}
	}
	httpapi.WriteJSON(w, out)
}
