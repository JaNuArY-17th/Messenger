package domain

// AvatarMember supplies a participant's image or initials for a group without a picture.
type AvatarMember struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	AvatarURL string `json:"avatarURL"`
}
