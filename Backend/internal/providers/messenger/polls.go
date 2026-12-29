package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode/utf16"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

// pollTaskExecutor is the subset of *messagix.Client the poll routes use.
// Overridden in tests via messengerRuntime.pollTaskExecutor.
type pollTaskExecutor interface {
	ExecuteTasks(ctx context.Context, tasks ...socket.Task) (*table.LSTable, error)
}

// Poll limits mirror the upstream connector validation in
// mautrix-meta pkg/msgconv/to-meta-poll.go (PollStartToMeta): the question
// and every option must be 1-140 UTF-16 code units, non-blank and unique,
// with at least two options. Messenger polls are group-only per the pinned
// upstream ROADMAP.md ("Polls (groups only)"), so creation is gated on the
// thread being a group. The 50-option cap is an app-level guard, not an
// upstream constant.
const (
	pollMaxQuestionUTF16 = 140
	pollMaxOptionUTF16   = 140
	pollMaxOptions       = 50
)

func validatePollRequest(question string, options []string) error {
	question = strings.TrimSpace(question)
	if question == "" || len(utf16.Encode([]rune(question))) > pollMaxQuestionUTF16 {
		return errInvalidPollRequest
	}
	if len(options) < 2 || len(options) > pollMaxOptions {
		return errInvalidPollRequest
	}
	seen := make(map[string]bool, len(options))
	for _, option := range options {
		trimmed := strings.TrimSpace(option)
		if trimmed == "" || len(utf16.Encode([]rune(trimmed))) > pollMaxOptionUTF16 {
			return errInvalidPollRequest
		}
		if seen[trimmed] {
			return errInvalidPollRequest
		}
		seen[trimmed] = true
	}
	return nil
}

var errInvalidPollRequest = &pollValidationError{"poll requests need a 1-140 character question and 2-50 unique non-blank options of at most 140 characters"}

type pollValidationError struct{ msg string }

func (e *pollValidationError) Error() string { return e.msg }

// registerPollRoutes exposes Messenger poll operations:
//   - POST /v1/threads/{threadID}/polls — create a poll (group threads only)
//   - POST /v1/polls/{pollID}/vote — vote on a known poll
//   - POST /v1/polls/{pollID}/refresh — request a fresh poll snapshot
//
// Task payloads mirror pkg/msgconv/to-meta-poll.go and the connector's
// requestPoll (pkg/connector/polls.go). Poll state itself persists through
// the LS poll sync tables handled in sync_store.go.
func registerPollRoutes(mux *http.ServeMux, state *messengerRuntime) {
	mux.HandleFunc("POST /v1/threads/{threadID}/polls", func(w http.ResponseWriter, r *http.Request) {
		var command struct {
			Question string   `json:"question"`
			Options  []string `json:"options"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil {
			http.Error(w, "invalid request", http.StatusBadRequest)
			return
		}
		if err := validatePollRequest(command.Question, command.Options); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		threadKey, err := strconv.ParseInt(r.PathValue("threadID"), 10, 64)
		if err != nil || threadKey <= 0 {
			http.Error(w, "invalid thread ID", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status, executor := state.client, state.status, state.pollTaskExecutor
		state.mu.RUnlock()
		if executor == nil && (client == nil || status != "connected") {
			liveClient, _, ok := waitForLightspeedReady(r.Context(), state, 8*time.Second)
			if !ok {
				http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
				return
			}
			client = liveClient
		} else if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		if executor == nil {
			executor = client
		}
		// Messenger polls are group-only (pinned ROADMAP.md); gate locally so
		// the task is not sent for one-to-one threads.
		var isGroup int
		if err := state.db.QueryRowContext(r.Context(), `SELECT is_group FROM threads WHERE id=?`, r.PathValue("threadID")).Scan(&isGroup); err != nil {
			if err == sql.ErrNoRows {
				http.Error(w, "thread not found", http.StatusNotFound)
			} else {
				http.Error(w, "database read failed", http.StatusInternalServerError)
			}
			return
		}
		if isGroup == 0 {
			http.Error(w, "polls are only supported in group conversations", http.StatusUnprocessableEntity)
			return
		}
		options := make([]string, 0, len(command.Options))
		seen := make(map[string]bool, len(command.Options))
		for _, option := range command.Options {
			trimmed := strings.TrimSpace(option)
			if !seen[trimmed] {
				seen[trimmed] = true
				options = append(options, trimmed)
			}
		}
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		response, err := executor.ExecuteTasks(ctx, &socket.CreatePollTask{
			QuestionText: strings.TrimSpace(command.Question),
			ThreadKey:    threadKey,
			Options:      options,
			SyncGroup:    1,
		})
		if err != nil {
			http.Error(w, "poll creation failed", http.StatusBadGateway)
			return
		}
		if response != nil {
			if err := persistTable(ctx, state.db, response, state.events); err != nil {
				// Non-fatal: the poll itself is confirmed via sync events.
				_ = err
			}
		}
		// The real poll ID arrives asynchronously through LS poll sync tables
		// (the connector waits for the echo in pkg/connector/handlepoll.go;
		// this app relies on sync ingestion instead).
		writeJSON(w, map[string]any{"state": "sent", "threadID": r.PathValue("threadID")})
	})

	mux.HandleFunc("POST /v1/polls/{pollID}/vote", func(w http.ResponseWriter, r *http.Request) {
		pollID, err := strconv.ParseInt(r.PathValue("pollID"), 10, 64)
		if err != nil || pollID <= 0 {
			http.Error(w, "invalid poll ID", http.StatusBadRequest)
			return
		}
		var command struct {
			OptionIDs []int64 `json:"optionIDs"`
		}
		r.Body = http.MaxBytesReader(w, r.Body, 4*1024)
		if err := json.NewDecoder(r.Body).Decode(&command); err != nil {
			http.Error(w, "invalid request", http.StatusBadRequest)
			return
		}
		if len(command.OptionIDs) == 0 {
			http.Error(w, "at least one option must be selected", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status, executor := state.client, state.status, state.pollTaskExecutor
		state.mu.RUnlock()
		if executor == nil && (client == nil || status != "connected") {
			liveClient, _, ok := waitForLightspeedReady(r.Context(), state, 8*time.Second)
			if !ok {
				http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
				return
			}
			client = liveClient
		} else if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		if executor == nil {
			executor = client
		}
		var threadID string
		if err := state.db.QueryRowContext(r.Context(), `SELECT thread_id FROM polls WHERE poll_id=?`, pollID).Scan(&threadID); err != nil {
			if err == sql.ErrNoRows {
				http.Error(w, "poll not found; wait for sync or refresh the poll", http.StatusNotFound)
			} else {
				http.Error(w, "database read failed", http.StatusInternalServerError)
			}
			return
		}
		threadKey, err := strconv.ParseInt(threadID, 10, 64)
		if err != nil || threadKey <= 0 {
			http.Error(w, "poll thread is unknown; wait for sync", http.StatusConflict)
			return
		}
		// Validate selections against locally known options, mirroring
		// msgconv.PollVoteToMeta (unknown option → error, dedupe + sort).
		rows, err := state.db.QueryContext(r.Context(), `SELECT option_id FROM poll_options WHERE poll_id=?`, pollID)
		if err != nil {
			http.Error(w, "database read failed", http.StatusInternalServerError)
			return
		}
		known := make(map[int64]bool)
		for rows.Next() {
			var optionID int64
			if err := rows.Scan(&optionID); err != nil {
				rows.Close()
				http.Error(w, "database read failed", http.StatusInternalServerError)
				return
			}
			known[optionID] = true
		}
		rows.Close()
		selections := make([]int64, 0, len(command.OptionIDs))
		for _, optionID := range command.OptionIDs {
			if len(known) > 0 && !known[optionID] {
				http.Error(w, "unknown poll option", http.StatusBadRequest)
				return
			}
			if !slices.Contains(selections, optionID) {
				selections = append(selections, optionID)
			}
		}
		slices.Sort(selections)
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		response, err := executor.ExecuteTasks(ctx, &socket.UpdatePollTask{
			ThreadKey:       threadKey,
			PollID:          pollID,
			SelectedOptions: selections,
			SyncGroup:       1,
		})
		if err != nil {
			http.Error(w, "poll vote failed", http.StatusBadGateway)
			return
		}
		if response != nil {
			if err := persistTable(ctx, state.db, response, state.events); err != nil {
				_ = err
			}
		}
		writeJSON(w, map[string]any{"state": "recorded", "pollID": pollID})
	})

	mux.HandleFunc("POST /v1/polls/{pollID}/refresh", func(w http.ResponseWriter, r *http.Request) {
		pollID, err := strconv.ParseInt(r.PathValue("pollID"), 10, 64)
		if err != nil || pollID <= 0 {
			http.Error(w, "invalid poll ID", http.StatusBadRequest)
			return
		}
		state.mu.RLock()
		client, status, executor := state.client, state.status, state.pollTaskExecutor
		state.mu.RUnlock()
		if executor == nil && (client == nil || status != "connected") {
			liveClient, _, ok := waitForLightspeedReady(r.Context(), state, 8*time.Second)
			if !ok {
				http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
				return
			}
			client = liveClient
		} else if client == nil || status != "connected" {
			http.Error(w, "Messenger is not connected", http.StatusServiceUnavailable)
			return
		}
		if executor == nil {
			executor = client
		}
		var threadID string
		if err := state.db.QueryRowContext(r.Context(), `SELECT thread_id FROM polls WHERE poll_id=?`, pollID).Scan(&threadID); err != nil {
			if err == sql.ErrNoRows {
				http.Error(w, "poll not found", http.StatusNotFound)
			} else {
				http.Error(w, "database read failed", http.StatusInternalServerError)
			}
			return
		}
		threadKey, err := strconv.ParseInt(threadID, 10, 64)
		if err != nil || threadKey <= 0 {
			http.Error(w, "poll thread is unknown", http.StatusConflict)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		// Mirrors connector requestPoll (pkg/connector/polls.go): the fresh
		// snapshot arrives through sync events, not the task response.
		if _, err := executor.ExecuteTasks(ctx, &socket.PollPointQueryTask{
			ThreadKey: threadKey,
			PollID:    pollID,
			SyncGroup: 1,
		}); err != nil {
			http.Error(w, "poll refresh failed", http.StatusBadGateway)
			return
		}
		writeJSON(w, map[string]any{"state": "requested", "pollID": pollID})
	})
}

// pollPayload is the JSON shape attached to message entries that carry a poll.
type pollPayload struct {
	PollID   int64           `json:"pollID"`
	Question string          `json:"question"`
	Options  []pollOptionOut `json:"options"`
}

type pollOptionOut struct {
	OptionID  int64  `json:"optionID"`
	Text      string `json:"text"`
	VoteCount int64  `json:"voteCount"`
	Voted     bool   `json:"voted"`
}

// loadPollsForMessages returns poll payloads keyed by message ID for the
// given page of messages. voteCount is derived from stored vote rows when
// the server-provided count is absent.
func loadPollsForMessages(ctx context.Context, db *sql.DB, messageIDs []string, selfUserID int64) (map[string]pollPayload, error) {
	if len(messageIDs) == 0 {
		return nil, nil
	}
	placeholders := strings.TrimSuffix(strings.Repeat("?,", len(messageIDs)), ",")
	args := make([]any, len(messageIDs))
	for i, id := range messageIDs {
		args[i] = id
	}
	rows, err := db.QueryContext(ctx, `SELECT poll_id, message_id, question FROM polls WHERE message_id IN (`+placeholders+`) AND message_id<>''`, args...)
	if err != nil {
		return nil, err
	}
	type pollRow struct {
		pollID    int64
		messageID string
		question  string
	}
	byMessage := make(map[string]pollRow)
	pollIDs := make([]int64, 0)
	for rows.Next() {
		var row pollRow
		if err := rows.Scan(&row.pollID, &row.messageID, &row.question); err != nil {
			rows.Close()
			return nil, err
		}
		byMessage[row.messageID] = row
		pollIDs = append(pollIDs, row.pollID)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return nil, err
	}
	rows.Close()
	if len(pollIDs) == 0 {
		return nil, nil
	}
	placeholders = strings.TrimSuffix(strings.Repeat("?,", len(pollIDs)), ",")
	args = make([]any, len(pollIDs))
	for i, id := range pollIDs {
		args[i] = id
	}
	optionRows, err := db.QueryContext(ctx, `SELECT poll_id, option_id, option_text FROM poll_options WHERE poll_id IN (`+placeholders+`) ORDER BY poll_id, sort_key, option_id`, args...)
	if err != nil {
		return nil, err
	}
	optionsByPoll := make(map[int64][]pollOptionOut)
	for optionRows.Next() {
		var pollID, optionID int64
		var text string
		if err := optionRows.Scan(&pollID, &optionID, &text); err != nil {
			optionRows.Close()
			return nil, err
		}
		optionsByPoll[pollID] = append(optionsByPoll[pollID], pollOptionOut{OptionID: optionID, Text: text})
	}
	if err := optionRows.Err(); err != nil {
		optionRows.Close()
		return nil, err
	}
	optionRows.Close()
	voteRows, err := db.QueryContext(ctx, `SELECT poll_id, option_id, voter_id FROM poll_votes WHERE poll_id IN (`+placeholders+`)`, args...)
	if err != nil {
		return nil, err
	}
	optionIndexByKey := make(map[[2]int64]int)
	for pollID, options := range optionsByPoll {
		for idx, opt := range options {
			optionIndexByKey[[2]int64{pollID, opt.OptionID}] = idx
		}
	}
	for voteRows.Next() {
		var pollID, optionID, voterID int64
		if err := voteRows.Scan(&pollID, &optionID, &voterID); err != nil {
			voteRows.Close()
			return nil, err
		}
		idx, ok := optionIndexByKey[[2]int64{pollID, optionID}]
		if !ok {
			continue
		}
		options := optionsByPoll[pollID]
		options[idx].VoteCount++
		if voterID == selfUserID {
			options[idx].Voted = true
		}
	}
	if err := voteRows.Err(); err != nil {
		voteRows.Close()
		return nil, err
	}
	voteRows.Close()
	result := make(map[string]pollPayload, len(byMessage))
	for messageID, row := range byMessage {
		result[messageID] = pollPayload{PollID: row.pollID, Question: row.question, Options: optionsByPoll[row.pollID]}
	}
	return result, nil
}
