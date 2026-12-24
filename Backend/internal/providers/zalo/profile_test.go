package zalo

import "testing"

func TestProfileMapFindsVersionedAndNestedProfiles(t *testing.T) {
	raw := []byte(`{"data":{"changed_profiles":{"123_0":{"displayName":"Lan","phoneNumber":"0912345678"}}}}`)
	profile := profileMap(raw, "123", "changed_profiles")
	if profileText(profile, "displayName") != "Lan" {
		t.Fatalf("expected versioned nested profile, got %#v", profile)
	}
}

func TestApplySocialProfileMapsAllSupportedFields(t *testing.T) {
	profile := map[string]any{
		"displayName": "Lan Nguyen",
		"zaloName":    "Lan",
		"avatar":      "https://profile.zalo.me/avatar.png",
		"cover":       "https://profile.zalo.me/cover.png",
		"phoneNumber": "0912345678",
		"statusMsg":   "Xin chào",
		"gender":      float64(0),
		"sdob":        "01/02/1990",
		"type":        float64(0),
	}
	var got zaloDetailedProfile
	applySocialProfile(&got, profile)
	if !got.FullProfile || got.ProfileState != "full" {
		t.Fatalf("expected full profile state, got %+v", got)
	}
	if got.DisplayName != "Lan Nguyen" || got.ZaloName != "Lan" || got.PhoneNumber != "0912345678" || got.Status != "Xin chào" || got.SDOB != "01/02/1990" {
		t.Fatalf("profile fields were not mapped: %+v", got)
	}
	if got.Gender == nil || *got.Gender != 0 {
		t.Fatalf("gender zero must be retained: %+v", got.Gender)
	}
	if got.AvatarURL == "" || got.CoverURL == "" || got.IsOfficial {
		t.Fatalf("unexpected media or official-account flag: %+v", got)
	}
}

func TestApplyMiniProfileKeepsExtendedFieldsUnavailable(t *testing.T) {
	profile := profileMap([]byte(`{"data":{"profiles":{"123":{"displayName":"Lan","avatar":"https://profile.zalo.me/avatar.png","phoneNumber":"should-not-be-used"}}}}`), "123", "profiles")
	got := zaloDetailedProfile{UserID: "123", ProfileState: "unavailable"}
	applyMiniProfile(&got, profile)
	if got.ProfileState != "limited" || got.FullProfile {
		t.Fatalf("expected limited profile, got %+v", got)
	}
	if got.DisplayName != "Lan" || got.AvatarURL == "" || got.PhoneNumber != "" {
		t.Fatalf("mini profile should only expose name/avatar: %+v", got)
	}
}

func TestIsOfficialProfile(t *testing.T) {
	if !isOfficialProfile(map[string]any{"type": "2"}) {
		t.Fatal("positive numeric type should identify an official account")
	}
	if !isOfficialProfile(map[string]any{"oaInfo": map[string]any{"id": "oa"}}) {
		t.Fatal("non-empty OA metadata should identify an official account")
	}
	if isOfficialProfile(map[string]any{"type": float64(0), "oaInfo": map[string]any{}}) {
		t.Fatal("empty OA metadata should not identify an official account")
	}
}
