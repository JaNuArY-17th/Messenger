package media

import (
	"bytes"
	"crypto/hkdf"
	"crypto/hmac"
	"crypto/sha256"
	"errors"
	"image"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/util/cbcutil"
)

// DecryptWhatsAppMedia decrypts WhatsApp/Armadillo media bytes using HKDF-SHA256,
// HMAC-SHA256 verification, and AES-256-CBC decryption (matching whatsmeow's downloadAndDecrypt).
func DecryptWhatsAppMedia(ciphertext, mediaKey, fileSHA256, fileEncSHA256 []byte, mediaType whatsmeow.MediaType) ([]byte, error) {
	if len(mediaKey) == 0 {
		return nil, errors.New("missing media key")
	}
	if len(ciphertext) <= 10 {
		return nil, errors.New("encrypted media payload is too short")
	}
	if len(fileEncSHA256) == 32 {
		sum := sha256.Sum256(ciphertext)
		if !bytes.Equal(sum[:], fileEncSHA256) {
			return nil, whatsmeow.ErrInvalidMediaEncSHA256
		}
	}
	body := ciphertext[:len(ciphertext)-10]
	mac := ciphertext[len(ciphertext)-10:]

	expanded, err := hkdf.Key(sha256.New, mediaKey, nil, string(mediaType), 112)
	if err != nil {
		return nil, err
	}
	iv := expanded[:16]
	cipherKey := expanded[16:48]
	macKey := expanded[48:80]

	h := hmac.New(sha256.New, macKey)
	h.Write(iv)
	h.Write(body)
	expectedMAC := h.Sum(nil)
	if !hmac.Equal(expectedMAC[:10], mac) {
		return nil, whatsmeow.ErrInvalidMediaHMAC
	}

	plaintext, err := cbcutil.Decrypt(cipherKey, iv, body)
	if err != nil {
		return nil, err
	}
	if len(fileSHA256) == 32 {
		sum := sha256.Sum256(plaintext)
		if !bytes.Equal(sum[:], fileSHA256) {
			return nil, whatsmeow.ErrInvalidMediaSHA256
		}
	}
	return plaintext, nil
}

func DetectImageDimensions(data []byte) (int64, int64) {
	if len(data) == 0 {
		return 0, 0
	}
	cfg, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || cfg.Width <= 0 || cfg.Height <= 0 {
		return 0, 0
	}
	return int64(cfg.Width), int64(cfg.Height)
}
