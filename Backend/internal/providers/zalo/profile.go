package zalo

import (
	"encoding/json"
	"net/http"
	"strings"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

type zaloDetailedProfile struct {
	UserID      string `json:"userID"`
	DisplayName string `json:"displayName"`
	AvatarURL   string `json:"avatarURL,omitempty"`
	CoverURL    string `json:"coverURL,omitempty"`
	Status      string `json:"status,omitempty"`
	Gender      int    `json:"gender,omitempty"`
	SDOB        string `json:"sdob,omitempty"`
	IsOfficial  bool   `json:"isOfficial,omitempty"`
	Friendship  string `json:"friendship,omitempty"`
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

	out := zaloDetailedProfile{UserID: uid}
	if s.db != nil {
		_ = s.db.QueryRowContext(r.Context(), "SELECT title, avatar FROM zalo_contacts WHERE account=? AND id=?", account, uid).Scan(&out.DisplayName, &out.AvatarURL)
	}

	// Best-effort full social profile
	if raw, err := serviceRequest(r.Context(), sc, "profile", "/api/social/friend/getprofiles", map[string]any{
		"phonebook_version": 0,
		"friend_pversion_map": []string{
			uid + "_0",
		},
		"avatar_size": 240,
		"language":    "vi",
		"show_online_status": 1,
		"imei":        sc.IMEI(),
	}); err == nil && len(raw) > 0 {
		var envelope struct {
			ChangedProfiles map[string]map[string]any `json:"changed_profiles"`
		}
		if json.Unmarshal(raw, &envelope) == nil {
			if p := envelope.ChangedProfiles[uid]; len(p) > 0 {
				if n := richString(p["displayName"]); n != "" {
					out.DisplayName = n
				} else if n := richString(p["zaloName"]); n != "" {
					out.DisplayName = n
				}
				if av := richTrustedMediaURL(richString(p["avatar"])); av != "" {
					out.AvatarURL = av
				}
				if cov := richTrustedMediaURL(richString(p["cover"])); cov != "" {
					out.CoverURL = cov
				}
				out.Status = richString(p["status"])
				out.Gender = anyInt(p["gender"])
				out.SDOB = richString(p["sdob"])
				if p["oaInfo"] != nil || p["oa_status"] != nil {
					out.IsOfficial = true
				}
			}
		}
	}

	// Fallback via SDK GetUserInfo if display name still empty
	if out.DisplayName == "" {
		if info, err := c.GetUserInfo(r.Context(), uid); err == nil && info != nil {
			if p, ok := info.ChangedProfiles[uid]; ok {
				out.DisplayName = p.DisplayName
				if out.AvatarURL == "" {
					out.AvatarURL = p.Avatar
				}
				if out.CoverURL == "" {
					out.CoverURL = p.Cover
				}
				if out.Status == "" {
					out.Status = p.Status
				}
			}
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
