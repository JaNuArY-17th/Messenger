package messenger

import (
	"context"
	"database/sql"
	"log"
	"messenger-native/backend/internal/providers/messenger/mapping"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"strconv"
	"strings"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

func persistContactsAndParticipants(ctx context.Context, tx *sql.Tx, batch *table.LSTable, selfUserID int64, mapThreadKey func(int64) int64, touchedThreads map[string]struct{}) error {
	hasMetadata := len(batch.LSDeleteThenInsertContact) > 0 || len(batch.LSVerifyContactRowExists) > 0 || len(batch.LSAddParticipantIdToGroupThread) > 0 || len(batch.LSVerifyContactParticipantExist) > 0 || len(batch.LSRemoveParticipantFromThread) > 0 || len(batch.LSRemoveAllParticipantsForThread) > 0 || len(batch.LSUpdateThreadParticipantAdminStatus) > 0
	if !hasMetadata && len(touchedThreads) == 0 {
		return nil
	}
	var hasContactsTable int
	if err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='contacts'`).Scan(&hasContactsTable); err != nil {
		return err
	}
	if hasContactsTable == 0 {
		return nil
	}
	for _, contact := range batch.LSDeleteThenInsertContact {
		if contact.Id == 0 {
			continue
		}
		name := firstNonEmpty(strings.TrimSpace(contact.Name), strings.TrimSpace(contact.FirstName))
		avatar := mapping.AvatarURLForDisplay(strings.TrimSpace(contact.ProfilePictureLargeUrl), strings.TrimSpace(contact.ProfilePictureUrl), strings.TrimSpace(contact.ProfilePictureFallbackUrl))
		if _, err := tx.ExecContext(ctx, `INSERT INTO contacts (id, name, avatar_url) VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET name=CASE WHEN excluded.name='' THEN contacts.name ELSE excluded.name END, avatar_url=CASE WHEN excluded.avatar_url='' THEN contacts.avatar_url ELSE excluded.avatar_url END`, strconv.FormatInt(contact.Id, 10), name, avatar); err != nil {
			return err
		}
	}
	for _, contact := range batch.LSVerifyContactRowExists {
		if contact.ContactId == 0 {
			continue
		}
		name := firstNonEmpty(strings.TrimSpace(contact.Name), strings.TrimSpace(contact.FirstName))
		avatar := mapping.AvatarURLForDisplay(strings.TrimSpace(contact.ProfilePictureUrl), strings.TrimSpace(contact.ProfilePictureFallbackUrl))
		if _, err := tx.ExecContext(ctx, `INSERT INTO contacts (id, name, avatar_url) VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET name=CASE WHEN excluded.name='' THEN contacts.name ELSE excluded.name END, avatar_url=CASE WHEN excluded.avatar_url='' THEN contacts.avatar_url ELSE excluded.avatar_url END`, strconv.FormatInt(contact.ContactId, 10), name, avatar); err != nil {
			return err
		}
	}
	hasDeliveryReceiptsTable := schema.TxTableExists(ctx, tx, "thread_delivery_receipts")
	hasReadReceiptsTable := schema.TxTableExists(ctx, tx, "thread_read_receipts")
	for _, participant := range batch.LSAddParticipantIdToGroupThread {
		if participant.ThreadKey == 0 || participant.ContactId == 0 {
			continue
		}
		threadID := strconv.FormatInt(mapThreadKey(participant.ThreadKey), 10)
		contactID := strconv.FormatInt(participant.ContactId, 10)
		nickname := strings.TrimSpace(participant.Nickname)
		if _, err := tx.ExecContext(ctx, `INSERT INTO thread_participants (thread_id, contact_id, nickname) VALUES (?, ?, ?) ON CONFLICT(thread_id, contact_id) DO UPDATE SET nickname=CASE WHEN excluded.nickname='' THEN thread_participants.nickname ELSE excluded.nickname END`, threadID, contactID, nickname); err != nil {
			return err
		}
		if hasDeliveryReceiptsTable && participant.DeliveredWatermarkTimestampMs > 0 && (selfUserID == 0 || participant.ContactId != selfUserID) {
			if _, err := tx.ExecContext(ctx, `INSERT INTO thread_delivery_receipts (thread_id, contact_id, delivered_at) VALUES (?, ?, ?) ON CONFLICT(thread_id, contact_id) DO UPDATE SET delivered_at=MAX(thread_delivery_receipts.delivered_at, excluded.delivered_at)`, threadID, contactID, participant.DeliveredWatermarkTimestampMs); err != nil {
				return err
			}
		}
		if hasReadReceiptsTable && participant.ReadWatermarkTimestampMs > 0 && (selfUserID == 0 || participant.ContactId != selfUserID) {
			log.Printf("messenger_read_receipt source=participant thread=%s read_at=%d", threadID, participant.ReadWatermarkTimestampMs)
			if _, err := tx.ExecContext(ctx, `INSERT INTO thread_read_receipts (thread_id, contact_id, read_at) VALUES (?, ?, ?) ON CONFLICT(thread_id, contact_id) DO UPDATE SET read_at=MAX(thread_read_receipts.read_at, excluded.read_at)`, threadID, contactID, participant.ReadWatermarkTimestampMs); err != nil {
				return err
			}
		}
	}
	for _, participant := range batch.LSVerifyContactParticipantExist {
		if participant.ThreadKey == 0 || participant.ContactID == 0 {
			continue
		}
		threadID := strconv.FormatInt(mapThreadKey(participant.ThreadKey), 10)
		contactID := strconv.FormatInt(participant.ContactID, 10)
		if _, err := tx.ExecContext(ctx, `INSERT OR IGNORE INTO thread_participants (thread_id, contact_id, nickname) VALUES (?, ?, '')`, threadID, contactID); err != nil {
			return err
		}
		if name := strings.TrimSpace(participant.Name); name != "" {
			if _, err := tx.ExecContext(ctx, `INSERT INTO contacts (id, name, avatar_url) VALUES (?, ?, '') ON CONFLICT(id) DO UPDATE SET name=CASE WHEN contacts.name='' THEN excluded.name ELSE contacts.name END`, contactID, name); err != nil {
				return err
			}
		}
	}

	// Participant removals and admin-status updates. These are the official
	// Messenger sync tables the upstream connector also consumes:
	// LSRemoveParticipantFromThread is a membership departure
	// (pkg/connector/handlemeta.go handleRemoveParticipant). Without this the
	// local member list keeps ghosts after someone leaves or is removed.
	// LSOverwriteAllThreadParticipantsAdminStatus is deliberately ignored: no
	// upstream connector consumer and the direction of {ThreadKey, IsAdmin} is
	// ambiguous, so the app does not guess.
	if schema.TxTableExists(ctx, tx, "thread_participants") {
		for _, removal := range batch.LSRemoveParticipantFromThread {
			if removal.ThreadKey == 0 || removal.ParticipantId == 0 {
				continue
			}
			threadID := strconv.FormatInt(mapThreadKey(removal.ThreadKey), 10)
			if _, err := tx.ExecContext(ctx, `DELETE FROM thread_participants WHERE thread_id=? AND contact_id=?`, threadID, strconv.FormatInt(removal.ParticipantId, 10)); err != nil {
				return err
			}
			touchedThreads[threadID] = struct{}{}
		}
		for _, removal := range batch.LSRemoveAllParticipantsForThread {
			if removal.ThreadKey == 0 {
				continue
			}
			threadID := strconv.FormatInt(mapThreadKey(removal.ThreadKey), 10)
			if _, err := tx.ExecContext(ctx, `DELETE FROM thread_participants WHERE thread_id=?`, threadID); err != nil {
				return err
			}
			touchedThreads[threadID] = struct{}{}
		}
		if schema.TxColumnExists(ctx, tx, "thread_participants", "is_admin") {
			for _, admin := range batch.LSUpdateThreadParticipantAdminStatus {
				if admin.ThreadKey == 0 || admin.ContactId == 0 {
					continue
				}
				threadID := strconv.FormatInt(mapThreadKey(admin.ThreadKey), 10)
				adminValue := 0
				if admin.IsAdmin {
					adminValue = 1
				}
				// Only update members already known locally; a status event must
				// not conjure phantom members into the list.
				if _, err := tx.ExecContext(ctx, `UPDATE thread_participants SET is_admin=? WHERE thread_id=? AND contact_id=?`, adminValue, threadID, strconv.FormatInt(admin.ContactId, 10)); err != nil {
					return err
				}
			}
		}
	}

	hasHybridTable := schema.TxTableExists(ctx, tx, "hybrid_thread_mappings")
	selfID := ""
	if selfUserID > 0 {
		selfID = strconv.FormatInt(selfUserID, 10)
	}
	titleQuery := `SELECT t.id, COALESCE(
		NULLIF((SELECT c.name FROM contacts c WHERE c.id = t.id), ''),
		NULLIF((SELECT GROUP_CONCAT(COALESCE(NULLIF(p.nickname, ''), NULLIF(pc.name, '')), ', ')
			FROM thread_participants p
			LEFT JOIN contacts pc ON pc.id = p.contact_id
			WHERE p.thread_id = t.id
			AND (? = '' OR p.contact_id != ?)
			AND COALESCE(NULLIF(p.nickname, ''), NULLIF(pc.name, '')) != ''), ''),
		''
	) AS resolved_title FROM threads t WHERE t.title = ''`
	if hasHybridTable {
		titleQuery = `SELECT t.id, COALESCE(
			NULLIF((SELECT c.name FROM contacts c WHERE c.id = t.id), ''),
			NULLIF((SELECT hc.name FROM hybrid_thread_mappings hm JOIN contacts hc ON hc.id = hm.fb_thread_key WHERE hm.wa_thread_jid = t.id AND t.is_group = 0 AND hc.name != '' LIMIT 1), ''),
			NULLIF((SELECT GROUP_CONCAT(COALESCE(NULLIF(p.nickname, ''), NULLIF(pc.name, '')), ', ')
				FROM thread_participants p
				LEFT JOIN contacts pc ON pc.id = p.contact_id
				WHERE p.thread_id = t.id
				AND (? = '' OR p.contact_id != ?)
				AND COALESCE(NULLIF(p.nickname, ''), NULLIF(pc.name, '')) != ''), ''),
			''
		) AS resolved_title FROM threads t WHERE t.title = ''`
	}
	rows, err := tx.QueryContext(ctx, titleQuery, selfID, selfID)
	if err != nil {
		return err
	}
	type resolvedTitleRow struct {
		id    string
		title string
	}
	var resolved []resolvedTitleRow
	for rows.Next() {
		var item resolvedTitleRow
		if err := rows.Scan(&item.id, &item.title); err != nil {
			rows.Close()
			return err
		}
		if strings.TrimSpace(item.title) != "" {
			resolved = append(resolved, item)
		}
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return err
	}
	if err := rows.Close(); err != nil {
		return err
	}
	for _, item := range resolved {
		if _, err := tx.ExecContext(ctx, `UPDATE threads SET title=? WHERE id=? AND title=''`, item.title, item.id); err != nil {
			return err
		}
		touchedThreads[item.id] = struct{}{}
	}
	avatarQuery := `SELECT t.id, ` + mapping.ResolvedAvatarSQL(hasHybridTable) + ` FROM threads t LEFT JOIN contacts c ON c.id=t.id WHERE t.avatar_url='' AND t.is_group=0`
	avatarRows, avatarErr := tx.QueryContext(ctx, avatarQuery, selfID, selfID)
	if avatarErr == nil {
		type resolvedAvatarRow struct {
			id        string
			avatarURL string
		}
		var avatarUpdates []resolvedAvatarRow
		for avatarRows.Next() {
			var row resolvedAvatarRow
			if scanErr := avatarRows.Scan(&row.id, &row.avatarURL); scanErr == nil && strings.TrimSpace(row.avatarURL) != "" {
				avatarUpdates = append(avatarUpdates, row)
			}
		}
		_ = avatarRows.Close()
		for _, item := range avatarUpdates {
			if _, uErr := tx.ExecContext(ctx, `UPDATE threads SET avatar_url=? WHERE id=? AND avatar_url=''`, item.avatarURL, item.id); uErr != nil {
				return uErr
			}
			touchedThreads[item.id] = struct{}{}
		}
	}
	return nil
}
