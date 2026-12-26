package messenger

import (
	"context"
	"errors"
	"sync"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

const (
	lightspeedBackfillTimeout = 15 * time.Second
	lightspeedBackfillRetry   = 5 * time.Second
	maxBackfillReRequests     = 1
)

type backfillWaiter struct {
	threadID       int64
	refTimestampMS int64
	messageCount   int
	exhausted      bool
	sawUpdate      bool
	done           chan struct{}
	once           sync.Once
}

func (w *backfillWaiter) signal() {
	w.once.Do(func() {
		close(w.done)
	})
}

type backfillCoordinator struct {
	mu          sync.Mutex
	waiters     map[int64][]*backfillWaiter
	threadRemap map[int64]int64
}

func newBackfillCoordinator() *backfillCoordinator {
	return &backfillCoordinator{
		waiters:     make(map[int64][]*backfillWaiter),
		threadRemap: make(map[int64]int64),
	}
}

func (bc *backfillCoordinator) setThreadRemap(sourceThreadKey, targetThreadKey int64) func() {
	if bc == nil || sourceThreadKey == 0 || targetThreadKey == 0 || sourceThreadKey == targetThreadKey {
		return func() {}
	}
	bc.mu.Lock()
	bc.threadRemap[sourceThreadKey] = targetThreadKey
	bc.mu.Unlock()
	return func() {
		bc.mu.Lock()
		if bc.threadRemap[sourceThreadKey] == targetThreadKey {
			delete(bc.threadRemap, sourceThreadKey)
		}
		bc.mu.Unlock()
	}
}

func (bc *backfillCoordinator) snapshotRemap() map[int64]int64 {
	if bc == nil {
		return nil
	}
	bc.mu.Lock()
	defer bc.mu.Unlock()
	if len(bc.threadRemap) == 0 {
		return nil
	}
	out := make(map[int64]int64, len(bc.threadRemap))
	for k, v := range bc.threadRemap {
		out[k] = v
	}
	return out
}

func (bc *backfillCoordinator) register(threadID, refTimestampMS int64) (*backfillWaiter, func()) {
	w := &backfillWaiter{
		threadID:       threadID,
		refTimestampMS: refTimestampMS,
		done:           make(chan struct{}),
	}
	bc.mu.Lock()
	bc.waiters[threadID] = append(bc.waiters[threadID], w)
	bc.mu.Unlock()
	return w, func() {
		bc.mu.Lock()
		defer bc.mu.Unlock()
		list := bc.waiters[threadID]
		for i, item := range list {
			if item == w {
				bc.waiters[threadID] = append(list[:i], list[i+1:]...)
				break
			}
		}
		if len(bc.waiters[threadID]) == 0 {
			delete(bc.waiters, threadID)
		}
	}
}

func (bc *backfillCoordinator) notifyTable(batch *table.LSTable, mapKey func(int64) int64) {
	if bc == nil || batch == nil {
		return
	}
	resolve := func(raw int64) int64 {
		if mapKey != nil {
			return mapKey(raw)
		}
		return raw
	}

	counts := make(map[int64]int)
	for _, msg := range batch.LSInsertMessage {
		counts[resolve(msg.ThreadKey)]++
	}
	for _, msg := range batch.LSUpsertMessage {
		counts[resolve(msg.ThreadKey)]++
	}
	for _, msg := range batch.LSDeleteThenInsertMessage {
		counts[resolve(msg.ThreadKey)]++
	}

	bc.mu.Lock()
	defer bc.mu.Unlock()

	if len(bc.waiters) == 0 {
		return
	}

	for threadID, cnt := range counts {
		if cnt == 0 {
			continue
		}
		for _, w := range bc.waiters[threadID] {
			w.messageCount += cnt
			w.sawUpdate = true
		}
	}
	for _, rng := range batch.LSInsertNewMessageRange {
		threadID := resolve(rng.ThreadKey)
		for _, w := range bc.waiters[threadID] {
			w.sawUpdate = true
			if !rng.HasMoreBefore {
				w.exhausted = true
			}
		}
	}
	for _, upd := range batch.LSUpdateExistingMessageRange {
		threadID := resolve(upd.ThreadKey)
		for _, w := range bc.waiters[threadID] {
			if w.refTimestampMS != 0 && upd.TimestampMS != 0 && upd.TimestampMS != w.refTimestampMS {
				continue
			}
			w.sawUpdate = true
			if w.messageCount == 0 || (upd.UnknownBool2 && !upd.UnknownBool3) {
				w.exhausted = true
			}
		}
	}
	for _, list := range bc.waiters {
		for _, w := range list {
			if w.messageCount > 0 || w.sawUpdate {
				w.signal()
			}
		}
	}
}

func buildLightspeedHistoryTask(client *messagix.Client, threadKey int64, refTimestampMS int64, refMessageID string) socket.Task {
	if refMessageID == "" {
		return &socket.CreateThreadTask{
			ThreadFBID: threadKey,
			SyncGroup:  1,
		}
	}
	cursor := ""
	if client != nil {
		cursor = client.GetCursor(1)
	}
	return &socket.FetchMessagesTask{
		ThreadKey:            threadKey,
		Direction:            0,
		ReferenceTimestampMs: refTimestampMS,
		ReferenceMessageId:   refMessageID,
		SyncGroup:            1,
		Cursor:               cursor,
	}
}

// executeLightspeedHistoryFetch requests older messages for threadKey (or initial thread contents when
// refMessageID is empty) and waits for either a direct LSTable response or an asynchronous push
// delivered via handleClientEvent -> backfillCoordinator.
func executeLightspeedHistoryFetch(
	ctx context.Context,
	state *messengerRuntime,
	client *messagix.Client,
	threadKey int64,
	refTimestampMS int64,
	refMessageID string,
	targetThreadKey int64,
) (int, bool, error) {
	if state == nil || state.db == nil || client == nil {
		return 0, false, errors.New("Messenger client is not connected")
	}
	if state.backfill == nil {
		state.backfill = newBackfillCoordinator()
	}
	waitThreadKey := threadKey
	var clearRemap func()
	if targetThreadKey != 0 && targetThreadKey != threadKey {
		waitThreadKey = targetThreadKey
		clearRemap = state.backfill.setThreadRemap(threadKey, targetThreadKey)
		defer clearRemap()
	}

	waiter, unregister := state.backfill.register(waitThreadKey, refTimestampMS)
	defer unregister()

	issueFetch := func() error {
		task := buildLightspeedHistoryTask(client, threadKey, refTimestampMS, refMessageID)
		resp, err := client.ExecuteTasks(ctx, task)
		if err != nil {
			return err
		}
		if resp != nil {
			if err := persistTableWithOptions(ctx, state.db, resp, state.backfill.snapshotRemap(), persistTableOptions{preserveExistingTheme: true}, state.events); err != nil {
				return err
			}
			client.PostHandlePublishResponse(resp)
			state.backfill.notifyTable(resp, func(id int64) int64 {
				if mapped, ok := state.backfill.snapshotRemap()[id]; ok {
					return mapped
				}
				return id
			})
		}
		return nil
	}

	if err := issueFetch(); err != nil {
		return 0, false, err
	}

	// Return immediately if ExecuteTasks already delivered messages or range exhaustion synchronously.
	select {
	case <-waiter.done:
		return waiter.messageCount, waiter.exhausted, nil
	default:
	}

	deadline := time.NewTimer(lightspeedBackfillTimeout)
	defer deadline.Stop()
	retryTicker := time.NewTicker(lightspeedBackfillRetry)
	defer retryTicker.Stop()
	retries := 0

	for {
		select {
		case <-waiter.done:
			return waiter.messageCount, waiter.exhausted, nil
		case <-retryTicker.C:
			if retries < maxBackfillReRequests {
				retries++
				if err := issueFetch(); err != nil {
					return 0, false, err
				}
			}
		case <-deadline.C:
			return waiter.messageCount, false, errors.New("timed out waiting for Messenger history")
		case <-ctx.Done():
			return waiter.messageCount, false, ctx.Err()
		}
	}
}
