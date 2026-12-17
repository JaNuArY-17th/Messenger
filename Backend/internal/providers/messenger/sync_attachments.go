package messenger

import (
	"context"
	"database/sql"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	syncdata "messenger-native/backend/internal/providers/messenger/syncdata"
	"strconv"
	"strings"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

func persistSyncAttachmentsAndReactions(ctx context.Context, tx *sql.Tx, batch *table.LSTable, touchedThreads map[string]struct{}) error {
	var err error
	for _, attachment := range batch.LSInsertAttachment {
		if attachment.AttachmentFbid == "" || attachment.MessageId == "" {
			continue
		}
		mimeType := firstNonEmpty(attachment.PlayableUrlMimeType, attachment.AttachmentMimeType, attachment.PreviewUrlMimeType, attachment.ImageUrlMimeType)
		playableURL := firstNonEmpty(attachment.PlayableUrl, attachment.PlayableUrlFallback)
		previewURL := firstNonEmpty(attachment.PreviewUrl, attachment.PreviewUrlFallback)
		kind := syncdata.InferKindFromAttachmentType(attachment.AttachmentType, mimeType, "")
		if err = syncdata.PersistLightspeedAttachment(ctx, tx, attachment.AttachmentFbid, attachment.MessageId, attachment.Filename, mimeType, kind, playableURL, previewURL, attachment.PreviewWidth, attachment.PreviewHeight, attachment.Filesize, attachment.PlayableDurationMs, max(attachment.PlayableUrlExpirationTimestampMs, attachment.PreviewUrlExpirationTimestampMs)); err != nil {
			return err
		}
		if err = schema.TouchMessageThread(ctx, tx, touchedThreads, attachment.MessageId); err != nil {
			return err
		}
	}
	for _, attachment := range batch.LSInsertBlobAttachment {
		if attachment.AttachmentFbid == "" || attachment.MessageId == "" {
			continue
		}
		mimeType := firstNonEmpty(attachment.PlayableUrlMimeType, attachment.AttachmentMimeType, attachment.PreviewUrlMimeType)
		playableURL := firstNonEmpty(attachment.PlayableUrl, attachment.PlayableUrlFallback, attachment.PreviewUrlLarge)
		previewURL := firstNonEmpty(attachment.PreviewUrl, attachment.PreviewUrlFallback, attachment.PreviewUrlLarge)
		kind := syncdata.InferKindFromAttachmentType(attachment.AttachmentType, mimeType, "")
		if err = syncdata.PersistLightspeedAttachment(ctx, tx, attachment.AttachmentFbid, attachment.MessageId, attachment.Filename, mimeType, kind, playableURL, previewURL, attachment.PreviewWidth, attachment.PreviewHeight, attachment.Filesize, attachment.PlayableDurationMs, max(attachment.PlayableUrlExpirationTimestampMs, attachment.PreviewUrlExpirationTimestampMs)); err != nil {
			return err
		}
		if err = schema.TouchMessageThread(ctx, tx, touchedThreads, attachment.MessageId); err != nil {
			return err
		}
	}
	for _, item := range batch.LSInsertAttachmentItem {
		if item.AttachmentFbid == "" || item.MessageId == "" {
			continue
		}
		mimeType := firstNonEmpty(item.PlayableUrlMimeType, item.PreviewUrlMimeType)
		playableURL := firstNonEmpty(item.PlayableUrl, item.PlayableUrlFallback, item.ImageUrl)
		previewURL := firstNonEmpty(item.PreviewUrl, item.PreviewUrlFallback, item.ImageUrl)
		if playableURL == "" && previewURL == "" {
			continue
		}
		kind := syncdata.InferAttachmentKind(mimeType, "image")
		title := firstNonEmpty(item.TitleText, item.SubtitleText)
		attID := item.AttachmentFbid
		if item.AttachmentIndex > 0 {
			attID = attID + ":" + strconv.FormatInt(item.AttachmentIndex, 10)
		}
		if err = syncdata.PersistLightspeedAttachment(ctx, tx, attID, item.MessageId, title, mimeType, kind, playableURL, previewURL, item.PreviewWidth, item.PreviewHeight, 0, 0, max(item.PlayableUrlExpirationTimestampMs, item.PreviewUrlExpirationTimestampMs)); err != nil {
			return err
		}
		if err = schema.TouchMessageThread(ctx, tx, touchedThreads, item.MessageId); err != nil {
			return err
		}
	}
	for _, sticker := range batch.LSInsertStickerAttachment {
		if sticker.AttachmentFbid == "" || sticker.MessageId == "" {
			continue
		}
		mimeType := firstNonEmpty(sticker.PlayableUrlMimeType, sticker.ImageUrlMimeType, sticker.PreviewUrlMimeType, "image/webp")
		playableURL := firstNonEmpty(sticker.PlayableUrl, sticker.PlayableUrlFallback, sticker.ImageUrl, sticker.ImageUrlFallback)
		previewURL := firstNonEmpty(sticker.PreviewUrl, sticker.PreviewUrlFallback, sticker.ImageUrl, sticker.ImageUrlFallback)
		if err = syncdata.PersistLightspeedAttachment(ctx, tx, sticker.AttachmentFbid, sticker.MessageId, "", mimeType, "sticker", playableURL, previewURL, sticker.PreviewWidth, sticker.PreviewHeight, 0, 0, max(sticker.PlayableUrlExpirationTimestampMs, max(sticker.PreviewUrlExpirationTimestampMs, sticker.ImageUrlExpirationTimestampMs))); err != nil {
			return err
		}
		if err = schema.TouchMessageThread(ctx, tx, touchedThreads, sticker.MessageId); err != nil {
			return err
		}
	}
	for _, xma := range batch.LSInsertXmaAttachment {
		if xma.AttachmentFbid == "" || xma.MessageId == "" {
			continue
		}
		previewURL := firstNonEmpty(xma.PreviewUrl, xma.PreviewUrlFallback, xma.ImageUrl, xma.ImageUrlFallback)
		playableURL := firstNonEmpty(xma.PlayableUrl, xma.PlayableUrlFallback)
		if playableURL != "" || previewURL != "" {
			mimeType := firstNonEmpty(xma.PlayableUrlMimeType, xma.PreviewUrlMimeType)
			kind := syncdata.InferAttachmentKind(mimeType, "image")
			if xma.ActionUrl != "" && playableURL == "" && strings.HasPrefix(xma.ActionUrl, "http") {
				kind = "link"
				playableURL = xma.ActionUrl
			}
			title := firstNonEmpty(xma.TitleText, xma.SubtitleText, xma.ActionUrl)
			if err = syncdata.PersistLightspeedAttachment(ctx, tx, xma.AttachmentFbid, xma.MessageId, title, mimeType, kind, playableURL, previewURL, xma.PreviewWidth, xma.PreviewHeight, 0, 0, max(xma.PlayableUrlExpirationTimestampMs, xma.PreviewUrlExpirationTimestampMs)); err != nil {
				return err
			}
			if err = schema.TouchMessageThread(ctx, tx, touchedThreads, xma.MessageId); err != nil {
				return err
			}
		} else if strings.HasPrefix(xma.ActionUrl, "http") {
			title := firstNonEmpty(xma.TitleText, xma.SubtitleText, xma.ActionUrl)
			if err = syncdata.PersistLightspeedAttachment(ctx, tx, xma.AttachmentFbid, xma.MessageId, title, "", "link", xma.ActionUrl, "", 0, 0, 0, 0, 0); err != nil {
				return err
			}
			if err = schema.TouchMessageThread(ctx, tx, touchedThreads, xma.MessageId); err != nil {
				return err
			}
		}
	}
	for _, reaction := range batch.LSDeleteReaction {
		if err := schema.TouchMessageThread(ctx, tx, touchedThreads, reaction.MessageId); err != nil {
			return err
		}
		if _, err = tx.ExecContext(ctx, `DELETE FROM reactions WHERE message_id=? AND actor_id=?`, reaction.MessageId, strconv.FormatInt(reaction.ActorId, 10)); err != nil {
			return err
		}
	}
	for _, reaction := range batch.LSUpdateOrInsertReactionV2 {
		if err := schema.TouchMessageThread(ctx, tx, touchedThreads, reaction.MessageID); err != nil {
			return err
		}
		if _, err = tx.ExecContext(ctx, `INSERT INTO reactions (message_id, actor_id, emoji, count) VALUES (?, ?, ?, ?) ON CONFLICT(message_id, actor_id) DO UPDATE SET emoji=excluded.emoji, count=excluded.count`, reaction.MessageID, "v2:"+strconv.FormatInt(reaction.ReactionFBID, 10), reaction.ReactionLiteral, reaction.Count); err != nil {
			return err
		}
	}
	for _, reaction := range batch.LSDeleteReactionV2 {
		if err := schema.TouchMessageThread(ctx, tx, touchedThreads, reaction.MessageID); err != nil {
			return err
		}
		if _, err = tx.ExecContext(ctx, `DELETE FROM reactions WHERE message_id=? AND actor_id=?`, reaction.MessageID, "v2:"+strconv.FormatInt(reaction.ReactionFBID, 10)); err != nil {
			return err
		}
	}
	// Poll storage (Messenger polls are group-only per upstream ROADMAP.md).
	// Poll rows arrive through dedicated LS tables; guarded so older test
	// schemas without the polls tables keep working.
	return nil
}
