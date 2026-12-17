package messenger

import (
	"context"
	"database/sql"
	"mime"
	"net/url"
	"path"
	"strings"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waArmadilloApplication"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/proto/waMediaTransport"
	"go.mau.fi/whatsmeow/proto/waMsgApplication"
	waTypes "go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
)

func extractFBMessageBody(decoded *events.FBMessage) string {
	if decoded == nil {
		return ""
	}
	body, attachments := extractFBMessageContent(decoded.GetConsumerApplication(), decoded.Message)
	if body != "" {
		return body
	}
	if len(attachments) > 0 {
		return "[Attachment]"
	}
	return ""
}

// encryptedReplyMetadata is shared by live delivery and encrypted archive restore.
func encryptedReplyMetadata(message *events.FBMessage) (id, sender, snippet string) {
	if message == nil || message.FBApplication == nil {
		return
	}
	quote := message.FBApplication.GetMetadata().GetQuotedMessage()
	if quote == nil {
		return
	}
	id = quote.GetStanzaID()
	if participant, err := waTypes.ParseJID(quote.GetParticipant()); err == nil {
		sender = participant.User
	}
	if quote.GetPayload() == nil {
		return
	}
	decoded, err := whatsmeow.DecodeFBApplication(&waMsgApplication.MessageApplication{Payload: quote.GetPayload()})
	if err != nil {
		return
	}
	body, attachments := extractFBMessageContent(decoded.GetConsumerApplication(), decoded.Message)
	snippet = body
	if snippet == "" && len(attachments) > 0 {
		snippet = replyMediaLabel(attachments[0].Kind)
	}
	return
}

func replyMediaLabel(kind string) string {
	switch strings.ToLower(kind) {
	case "image":
		return "[Photo]"
	case "sticker":
		return "[Sticker]"
	case "video":
		return "[Video]"
	case "gif":
		return "[GIF]"
	case "audio":
		return "[Audio]"
	default:
		return "[File]"
	}
}

func extractFBMessageContent(consumer *waConsumerApplication.ConsumerApplication, rawMessage any) (string, []e2eeAttachmentRecord) {
	var body string
	var attachments []e2eeAttachmentRecord
	if content := consumer.GetPayload().GetContent(); content != nil {
		if text := strings.TrimSpace(content.GetMessageText().GetText()); text != "" {
			body = text
		}
		if img := content.GetImageMessage(); img != nil {
			if body == "" {
				body = strings.TrimSpace(img.GetCaption().GetText())
			}
			rec := e2eeAttachmentRecord{Kind: "image", MediaType: "image", ServerMediaType: "image", MimeType: "image/jpeg"}
			if dec, err := img.Decode(); err == nil && dec != nil {
				fillMediaTransport(&rec, dec.GetIntegral().GetTransport())
				if anc := dec.GetAncillary(); anc != nil {
					rec.Width = int64(anc.GetWidth())
					rec.Height = int64(anc.GetHeight())
				}
			}
			attachments = append(attachments, rec)
		}
		if vid := content.GetVideoMessage(); vid != nil {
			if body == "" {
				body = strings.TrimSpace(vid.GetCaption().GetText())
			}
			rec := e2eeAttachmentRecord{Kind: "video", MediaType: "video", ServerMediaType: "video", MimeType: "video/mp4"}
			if dec, err := vid.Decode(); err == nil && dec != nil {
				fillMediaTransport(&rec, dec.GetIntegral().GetTransport())
				if anc := dec.GetAncillary(); anc != nil {
					rec.Width = int64(anc.GetWidth())
					rec.Height = int64(anc.GetHeight())
					if anc.GetGifPlayback() {
						rec.ServerMediaType = "gif"
					}
				}
			}
			attachments = append(attachments, rec)
		}
		if aud := content.GetAudioMessage(); aud != nil {
			rec := e2eeAttachmentRecord{Kind: "audio", MediaType: "audio", ServerMediaType: "audio", MimeType: "audio/ogg"}
			if dec, err := aud.Decode(); err == nil && dec != nil {
				fillMediaTransport(&rec, dec.GetIntegral().GetTransport())
			}
			attachments = append(attachments, rec)
		}
		if doc := content.GetDocumentMessage(); doc != nil {
			rec := e2eeAttachmentRecord{Kind: "file", MediaType: "document", ServerMediaType: "file", Filename: doc.GetFileName()}
			if dec, err := doc.Decode(); err == nil && dec != nil {
				fillMediaTransport(&rec, dec.GetIntegral().GetTransport())
			}
			attachments = append(attachments, rec)
		}
		if stk := content.GetStickerMessage(); stk != nil {
			rec := e2eeAttachmentRecord{Kind: "sticker", MediaType: "image", ServerMediaType: "sticker", MimeType: "image/webp"}
			if dec, err := stk.Decode(); err == nil && dec != nil {
				fillMediaTransport(&rec, dec.GetIntegral().GetTransport())
				if anc := dec.GetAncillary(); anc != nil {
					rec.Width = int64(anc.GetWidth())
					rec.Height = int64(anc.GetHeight())
					rec.ReceiverFetchID = strings.TrimSpace(anc.GetReceiverFetchID())
				}
			}
			attachments = append(attachments, rec)
		}
	}
	if body == "" {
		if armadillo, ok := rawMessage.(*waArmadilloApplication.Armadillo); ok {
			if content := armadillo.GetPayload().GetContent(); content != nil {
				if text := strings.TrimSpace(content.GetExtendedContentMessage().GetMessageText()); text != "" {
					body = text
				}
			}
		}
	}
	return body, attachments
}

func fillMediaTransport(rec *e2eeAttachmentRecord, transport *waMediaTransport.WAMediaTransport) {
	if transport == nil {
		return
	}
	if integral := transport.GetIntegral(); integral != nil {
		rec.DirectPath = integral.GetDirectPath()
		rec.MediaKey = integral.GetMediaKey()
		rec.FileSHA256 = integral.GetFileSHA256()
		rec.FileEncSHA256 = integral.GetFileEncSHA256()
	}
	if anc := transport.GetAncillary(); anc != nil {
		if mt := strings.TrimSpace(anc.GetMimetype()); mt != "" {
			rec.MimeType = mt
		}
		if oid := strings.TrimSpace(anc.GetObjectID()); oid != "" {
			rec.ObjectID = oid
		}
		if fl := anc.GetFileLength(); fl > 0 {
			rec.FileSize = int64(fl)
		}
	}
}

func persistE2EEAttachment(ctx context.Context, tx *sql.Tx, attachmentID, messageID, playableURL string, rec e2eeAttachmentRecord) error {
	isEncrypted := 0
	if len(rec.MediaKey) > 0 && rec.ReceiverFetchID == "" {
		isEncrypted = 1
	}
	_, err := tx.ExecContext(ctx, `INSERT INTO message_attachments (attachment_id, message_id, filename, mime_type, attachment_kind, playable_url, preview_width, preview_height, file_size, media_key, file_sha256, file_enc_sha256, direct_path, media_type, object_id, server_media_type, is_encrypted) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(attachment_id) DO UPDATE SET message_id=excluded.message_id, filename=CASE WHEN excluded.filename!='' THEN excluded.filename ELSE message_attachments.filename END, mime_type=CASE WHEN excluded.mime_type!='' THEN excluded.mime_type ELSE message_attachments.mime_type END, attachment_kind=CASE WHEN excluded.attachment_kind!='' THEN excluded.attachment_kind ELSE message_attachments.attachment_kind END, playable_url=CASE WHEN excluded.playable_url!='' THEN excluded.playable_url ELSE message_attachments.playable_url END, preview_width=CASE WHEN excluded.preview_width>0 THEN excluded.preview_width ELSE message_attachments.preview_width END, preview_height=CASE WHEN excluded.preview_height>0 THEN excluded.preview_height ELSE message_attachments.preview_height END, file_size=CASE WHEN excluded.file_size>0 THEN excluded.file_size ELSE message_attachments.file_size END, media_key=CASE WHEN excluded.media_key IS NOT NULL AND length(excluded.media_key)>0 THEN excluded.media_key ELSE message_attachments.media_key END, file_sha256=CASE WHEN excluded.file_sha256 IS NOT NULL AND length(excluded.file_sha256)>0 THEN excluded.file_sha256 ELSE message_attachments.file_sha256 END, file_enc_sha256=CASE WHEN excluded.file_enc_sha256 IS NOT NULL AND length(excluded.file_enc_sha256)>0 THEN excluded.file_enc_sha256 ELSE message_attachments.file_enc_sha256 END, direct_path=CASE WHEN excluded.direct_path!='' THEN excluded.direct_path ELSE message_attachments.direct_path END, media_type=CASE WHEN excluded.media_type!='' THEN excluded.media_type ELSE message_attachments.media_type END, object_id=CASE WHEN excluded.object_id!='' THEN excluded.object_id ELSE message_attachments.object_id END, server_media_type=CASE WHEN excluded.server_media_type!='' THEN excluded.server_media_type ELSE message_attachments.server_media_type END, is_encrypted=MAX(message_attachments.is_encrypted, excluded.is_encrypted)`,
		attachmentID, messageID, rec.Filename, rec.MimeType, rec.Kind, playableURL, rec.Width, rec.Height, rec.FileSize, rec.MediaKey, rec.FileSHA256, rec.FileEncSHA256, rec.DirectPath, rec.MediaType, rec.ObjectID, rec.ServerMediaType, isEncrypted)
	return err
}

func mimeFromURL(rawURL string) string {
	if parsed, err := url.Parse(rawURL); err == nil && parsed.Path != "" {
		if mt := mime.TypeByExtension(path.Ext(parsed.Path)); mt != "" {
			return mt
		}
	}
	return mime.TypeByExtension(path.Ext(rawURL))
}
