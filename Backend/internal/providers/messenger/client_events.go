package messenger

import (
	"context"
	"log"
	"strconv"
	"time"

	"messenger-native/backend/internal/providers/messenger/storage/schema"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

func refreshThreadThemes(ctx context.Context, state *messengerRuntime, client *messagix.Client, updates []*table.LSUpdateThreadTheme) {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	remap := state.backfill.snapshotRemap()
	hasHybrid, _ := schema.TableExists(ctx, state.db, "hybrid_thread_mappings")
	hasCutovers, _ := schema.TableExists(ctx, state.db, "thread_cutovers")
	seen := make(map[int64]bool)
	var tasks []socket.Task
	addTask := func(key int64) {
		if key <= 0 || seen[key] {
			return
		}
		seen[key] = true
		tasks = append(tasks, &socket.FetchAdditionalThreadData{ThreadKey: key})
	}
	for _, update := range updates {
		if update == nil || update.ThreadKey == 0 {
			continue
		}
		key := update.ThreadKey
		for fb, wa := range remap {
			if wa == key {
				key = fb
				break
			}
		}
		if key == update.ThreadKey && hasHybrid {
			var fbID string
			if err := state.db.QueryRowContext(ctx, `SELECT fb_thread_key FROM hybrid_thread_mappings WHERE wa_thread_jid=? LIMIT 1`, strconv.FormatInt(update.ThreadKey, 10)).Scan(&fbID); err == nil {
				if fbKey, err := strconv.ParseInt(fbID, 10, 64); err == nil && fbKey > 0 {
					key = fbKey
				}
			}
		}
		addTask(key)
		if hasCutovers {
			var openID string
			if err := state.db.QueryRowContext(ctx, `SELECT open_thread_id FROM thread_cutovers WHERE e2ee_thread_id=? LIMIT 1`, strconv.FormatInt(update.ThreadKey, 10)).Scan(&openID); err == nil {
				if openKey, err := strconv.ParseInt(openID, 10, 64); err == nil && openKey > 0 {
					addTask(openKey)
				}
			}
		}
	}
	if len(tasks) == 0 {
		return
	}
	batch, err := client.ExecuteTasks(ctx, tasks...)
	if err != nil {
		log.Printf("refresh thread theme metadata: %v", err)
		return
	}
	state.clientEventMu.Lock()
	defer state.clientEventMu.Unlock()
	state.mu.RLock()
	current := state.client == client
	state.mu.RUnlock()
	if !current {
		return
	}
	if err := persistTableWithRemap(ctx, state.db, batch, state.backfill.snapshotRemap(), state.events); err != nil {
		log.Printf("persist thread theme metadata: %v", err)
	}
}

func handleClientEvent(ctx context.Context, state *messengerRuntime, sourceClient *messagix.Client, sourceUserID int64, event any) {
	state.clientEventMu.Lock()
	defer state.clientEventMu.Unlock()
	state.mu.RLock()
	current := state.client == sourceClient && state.userID == sourceUserID
	state.mu.RUnlock()
	if !current {
		return
	}
	ctx = context.WithValue(ctx, accountIDContextKey{}, strconv.FormatInt(sourceUserID, 10))
	switch event.(type) {
	case *messagix.ConnectedEvent, *messagix.ReconnectedEvent:
		if setMessengerConnectionStatusForClient(state, sourceClient, sourceUserID, "connected") {
			go startEncryptedHistoryAndRealtime(state, sourceClient, sourceUserID)
			go hydrateMissingContactsAsync(state)
		}
	case *messagix.TransientDisconnectEvent:
		setMessengerConnectionStatusForClient(state, sourceClient, sourceUserID, "reconnecting")
	case *messagix.PermanentErrorEvent:
		evt := event.(*messagix.PermanentErrorEvent)
		log.Printf("messenger permanent socket error user_id=%d error_type=%T", sourceUserID, evt.Err)
		setMessengerConnectionStatusForClient(state, sourceClient, sourceUserID, "error")
	case *table.LSTable:
		tbl := event.(*table.LSTable)
		remap := state.backfill.snapshotRemap()
		seqOnly := isSequenceOnlyMailboxBump(tbl)
		state.recordLightspeedTableStats(tbl, seqOnly)
		if len(tbl.LSHandleSyncFailure) > 0 {
			log.Printf("messenger sync failure entries count=%d", len(tbl.LSHandleSyncFailure))
		}
		for _, dis := range tbl.LSDisableSyncForSyncGroup {
			if dis != nil {
				log.Printf("messenger disabled sync group=%d", dis.SyncGroup)
			}
		}
		if err := persistTableWithRemap(ctx, state.db, tbl, remap, state.events); err != nil {
			log.Printf("failed to persist Messenger sync table: %v", err)
		} else {
			sourceClient.PostHandlePublishResponse(tbl)
			if len(tbl.LSUpdateThreadTheme) > 0 {
				// The update payload has two unnamed fields upstream. Request thread
				// metadata rather than guessing which field contains the theme ID.
				go refreshThreadThemes(context.WithoutCancel(ctx), state, sourceClient, tbl.LSUpdateThreadTheme)
			}
			if state.backfill != nil {
				state.backfill.notifyTable(tbl, func(id int64) int64 {
					if mapped, ok := remap[id]; ok {
						return mapped
					}
					return id
				})
			}
			if seqOnly {
				go scheduleActiveThreadSequenceBumpSync(state)
			} else if threadIDs := collectThreadIDsFromTable(tbl, remap); len(threadIDs) > 0 {
				go scheduleHeadGapRecoveryForThreads(state, threadIDs)
			}
			go hydrateMissingContactsAsync(state)
		}
	}
}

func setMessengerConnectionStatusForClient(state *messengerRuntime, sourceClient *messagix.Client, sourceUserID int64, status string) bool {
	state.mu.Lock()
	if state.client != sourceClient || state.userID != sourceUserID {
		state.mu.Unlock()
		return false
	}
	changed := state.status != status
	state.status = status
	state.mu.Unlock()
	if changed && state.events != nil {
		state.events.Notify()
	}
	return true
}

func setMessengerConnectionStatus(state *messengerRuntime, status string) (*messagix.Client, int64) {
	state.mu.Lock()
	changed := state.status != status
	state.status = status
	client, userID := state.client, state.userID
	state.mu.Unlock()
	if changed && state.events != nil {
		state.events.Notify()
	}
	return client, userID
}
