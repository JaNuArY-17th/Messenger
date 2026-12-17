package messenger

import (
	"context"
	"database/sql"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"strconv"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

func persistSyncPolls(ctx context.Context, tx *sql.Tx, batch *table.LSTable, mapThreadKey func(int64) int64, touchedThreads map[string]struct{}) error {
	var err error
	if schema.TxTableExists(ctx, tx, "polls") {
		for _, poll := range batch.LSAddPollForThread {
			if poll.PollID == 0 {
				continue
			}
			threadStr := strconv.FormatInt(mapThreadKey(poll.ThreadKey), 10)
			touchedThreads[threadStr] = struct{}{}
			if _, err = tx.ExecContext(ctx, `INSERT INTO polls (poll_id, thread_id, message_id, updated_at_ms) VALUES (?, ?, ?, ?) ON CONFLICT(poll_id) DO UPDATE SET thread_id=CASE WHEN polls.thread_id='' THEN excluded.thread_id ELSE polls.thread_id END, message_id=CASE WHEN excluded.message_id<>'' THEN excluded.message_id ELSE polls.message_id END, updated_at_ms=MAX(polls.updated_at_ms, excluded.updated_at_ms)`,
				poll.PollID, threadStr, poll.LastUpdateMessageID, poll.LastUpdateMessageTimestampMS); err != nil {
				return err
			}
		}
		for _, option := range batch.LSAddPollOption {
			if option.PollID == 0 || option.OptionID == 0 {
				continue
			}
			sortKey := option.SortKeyCreationTimestamp
			if sortKey == 0 {
				sortKey = option.SortKeyVotingTimestamp
			}
			if _, err = tx.ExecContext(ctx, `INSERT INTO poll_options (poll_id, option_id, option_text, sort_key) VALUES (?, ?, ?, ?) ON CONFLICT(poll_id, option_id) DO UPDATE SET option_text=excluded.option_text, sort_key=excluded.sort_key`,
				option.PollID, option.OptionID, option.OptionText, sortKey); err != nil {
				return err
			}
		}
		for _, option := range batch.LSAddPollOptionV2 {
			if option.PollID == 0 || option.OptionID == 0 {
				continue
			}
			sortKey := option.SortKeyCreationTimestamp
			if sortKey == 0 {
				sortKey = option.SortKeyVotingTimestamp
			}
			if _, err = tx.ExecContext(ctx, `INSERT INTO poll_options (poll_id, option_id, option_text, sort_key) VALUES (?, ?, ?, ?) ON CONFLICT(poll_id, option_id) DO UPDATE SET option_text=excluded.option_text, sort_key=excluded.sort_key`,
				option.PollID, option.OptionID, option.OptionText, sortKey); err != nil {
				return err
			}
			if option.MessageID != "" {
				threadStr := strconv.FormatInt(mapThreadKey(option.ThreadKey), 10)
				touchedThreads[threadStr] = struct{}{}
				if _, err = tx.ExecContext(ctx, `INSERT INTO polls (poll_id, thread_id, message_id, updated_at_ms) VALUES (?, ?, ?, ?) ON CONFLICT(poll_id) DO UPDATE SET thread_id=CASE WHEN polls.thread_id='' THEN excluded.thread_id ELSE polls.thread_id END, message_id=CASE WHEN polls.message_id='' THEN excluded.message_id ELSE polls.message_id END, updated_at_ms=MAX(polls.updated_at_ms, excluded.updated_at_ms)`,
					option.PollID, threadStr, option.MessageID, option.MessageTimestampMS); err != nil {
					return err
				}
			}
		}
		for _, vote := range batch.LSAddPollVote {
			if vote.PollID == 0 || vote.OptionID == 0 {
				continue
			}
			if _, err = tx.ExecContext(ctx, `INSERT INTO poll_votes (poll_id, option_id, voter_id, voted_at_ms, vote_count) VALUES (?, ?, ?, ?, 0) ON CONFLICT(poll_id, option_id, voter_id) DO UPDATE SET voted_at_ms=excluded.voted_at_ms`,
				vote.PollID, vote.OptionID, vote.ContactID, vote.TimestampMS); err != nil {
				return err
			}
			if vote.MessageID != "" {
				if err := schema.TouchMessageThread(ctx, tx, touchedThreads, vote.MessageID); err != nil {
					return err
				}
			}
		}
		for _, vote := range batch.LSAddPollVoteV2 {
			if vote.PollID == 0 || vote.OptionID == 0 {
				continue
			}
			if _, err = tx.ExecContext(ctx, `INSERT INTO poll_votes (poll_id, option_id, voter_id, voted_at_ms, vote_count) VALUES (?, ?, ?, ?, ?) ON CONFLICT(poll_id, option_id, voter_id) DO UPDATE SET voted_at_ms=excluded.voted_at_ms, vote_count=excluded.vote_count`,
				vote.PollID, vote.OptionID, vote.ContactID, vote.TimestampMS, vote.VoteCount); err != nil {
				return err
			}
			if vote.MessageID != "" {
				if err := schema.TouchMessageThread(ctx, tx, touchedThreads, vote.MessageID); err != nil {
					return err
				}
			}
		}
		for _, vote := range batch.LSRemovePollVoteV2 {
			if vote.PollID == 0 || vote.OptionID == 0 {
				continue
			}
			if _, err = tx.ExecContext(ctx, `DELETE FROM poll_votes WHERE poll_id=? AND option_id=? AND voter_id=?`, vote.PollID, vote.OptionID, vote.ContactID); err != nil {
				return err
			}
		}
		for _, summary := range batch.LSUpdatePollAdminMessageSummary {
			if summary.PollID == 0 {
				continue
			}
			questionClause := "question=question"
			args := make([]any, 0, 6)
			if summary.MessageText != "" {
				questionClause = "question=?"
				args = append(args, summary.MessageText)
			}
			threadStr := strconv.FormatInt(summary.ThreadKey, 10)
			args = append(args, summary.MessageID, summary.MessageID, threadStr, threadStr, summary.TimestampMS, summary.PollID)
			if _, err = tx.ExecContext(ctx, `UPDATE polls SET `+questionClause+`, message_id=CASE WHEN ?<>'' THEN ? ELSE message_id END, thread_id=CASE WHEN ?<>'' THEN ? ELSE thread_id END, updated_at_ms=MAX(updated_at_ms, ?) WHERE poll_id=?`,
				args...); err != nil {
				return err
			}
		}
		for _, verify := range batch.LSVerifyPollExists {
			if verify.PollID == 0 {
				continue
			}
			threadStr := strconv.FormatInt(mapThreadKey(verify.ThreadKey), 10)
			touchedThreads[threadStr] = struct{}{}
			if _, err = tx.ExecContext(ctx, `INSERT INTO polls (poll_id, thread_id, message_id, updated_at_ms) VALUES (?, ?, ?, ?) ON CONFLICT(poll_id) DO NOTHING`,
				verify.PollID, threadStr, verify.MessageID, verify.TimestampMS); err != nil {
				return err
			}
		}
	}
	return nil
}
