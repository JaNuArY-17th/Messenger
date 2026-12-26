package messenger

import (
	"context"
	"database/sql"
	"encoding/json"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	"messenger-native/backend/internal/providers/messenger/storage/schema"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/cookies"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/mautrix-meta/pkg/messagix/types"
	_ "modernc.org/sqlite"
)

func newHeadGapTestDB(t *testing.T) *sql.DB {
	t.Helper()
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	db.SetMaxOpenConns(1)
	t.Cleanup(func() { _ = db.Close() })
	if err := schema.EnsureBaseSchema(db); err != nil {
		t.Fatal(err)
	}
	if err := schema.MigrateDatabaseSchema(context.Background(), db); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(conversationThemeSchema); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO backend_meta (key, value) VALUES ('messenger_user_id', '100')`); err != nil {
		t.Fatal(err)
	}
	return db
}

func waitForHeadGapCalls(t *testing.T, count *atomic.Int32, want int32, timeout time.Duration) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if count.Load() >= want {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("head-gap calls = %d, want >= %d", count.Load(), want)
}

func waitForHeadGapIdle(t *testing.T, state *messengerRuntime, threadID string) {
	t.Helper()
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if !isHeadGapInFlight(state, threadID) {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("head-gap fetch for %s stayed in-flight", threadID)
}

func TestIsSequenceOnlyMailboxBumpDetection(t *testing.T) {
	seqOnly := &table.LSTable{
		LSExecuteFirstBlockForSyncTransactionV4: []*table.LSExecuteFirstBlockForSyncTransactionV4{
			{DatabaseID: 1, NextCursor: "c2"},
		},
		LSUpsertSequenceId: []*table.LSUpsertSequenceID{
			{LastAppliedMailboxSequenceId: 42},
		},
	}
	if !isSequenceOnlyMailboxBump(seqOnly) {
		t.Fatal("expected db=1 LSUpsertSequenceId table to be sequence-only bump")
	}

	withMsg := &table.LSTable{
		LSExecuteFirstBlockForSyncTransactionV4: []*table.LSExecuteFirstBlockForSyncTransactionV4{
			{DatabaseID: 1, NextCursor: "c2"},
		},
		LSUpsertSequenceId: []*table.LSUpsertSequenceID{
			{LastAppliedMailboxSequenceId: 42},
		},
		LSInsertMessage: []*table.LSInsertMessage{
			{MessageId: "m1", ThreadKey: 500},
		},
	}
	if isSequenceOnlyMailboxBump(withMsg) {
		t.Fatal("table containing LSInsertMessage must not be sequence-only")
	}

	otherDB := &table.LSTable{
		LSExecuteFirstBlockForSyncTransactionV4: []*table.LSExecuteFirstBlockForSyncTransactionV4{
			{DatabaseID: 95, NextCursor: "c2"},
		},
		LSUpsertSequenceId: []*table.LSUpsertSequenceID{
			{LastAppliedMailboxSequenceId: 42},
		},
	}
	if isSequenceOnlyMailboxBump(otherDB) {
		t.Fatal("db=95 must not match db=1 sequence-only bump")
	}
}

func TestHeadGapRecoveryFetchesMissingGroupMessagesAndSkipsE2EE(t *testing.T) {
	db := newHeadGapTestDB(t)
	if _, err := db.Exec(`
		INSERT INTO threads (id, title, updated_at, is_group, is_e2ee) VALUES
			('500', 'Group Chat', 2000, 1, 0),
			('600', 'Encrypted Chat', 2000, 1, 1);
		INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing) VALUES
			('m_old', '500', '200', 'old', 1000, 0),
			('m_e2ee', '600', '200', 'e2ee old', 1000, 0);
	`); err != nil {
		t.Fatal(err)
	}

	var calls atomic.Int32
	state := &messengerRuntime{
		db:     db,
		status: "connected",
		userID: 100,
		events: eventstore.New(),
		headGap: headGapState{
			cooldownOverride: 20 * time.Millisecond,
			fetchOverride: func(ctx context.Context, threadID string) (*table.LSTable, error) {
				calls.Add(1)
				if threadID != "500" {
					t.Errorf("unexpected fetch for thread %s", threadID)
				}
				return &table.LSTable{
					LSInsertMessage: []*table.LSInsertMessage{
						{MessageId: "m_new", ThreadKey: 500, SenderId: 200, Text: "missed group msg", TimestampMs: 2000},
					},
				}, nil
			},
		},
	}

	scheduleHeadGapRecoveryForThreads(state, []string{"500", "600"})
	waitForHeadGapCalls(t, &calls, 1, 2*time.Second)
	waitForHeadGapIdle(t, state, "500")

	var body string
	if err := db.QueryRow(`SELECT body FROM messages WHERE id='m_new' AND thread_id='500'`).Scan(&body); err != nil {
		t.Fatalf("missing recovered message: %v", err)
	}
	if body != "missed group msg" {
		t.Fatalf("body = %q, want %q", body, "missed group msg")
	}
	var eventCount int
	if err := db.QueryRow(`SELECT COUNT(*) FROM sync_events WHERE thread_id='500'`).Scan(&eventCount); err != nil || eventCount == 0 {
		t.Fatalf("expected sync_event for thread 500, got count=%d err=%v", eventCount, err)
	}
	state.diagMu.Lock()
	recoveryCount := state.headGapRecoveryCount
	state.diagMu.Unlock()
	if recoveryCount != 1 {
		t.Fatalf("headGapRecoveryCount = %d, want 1", recoveryCount)
	}

	// No gap remains now; rescheduling must not trigger another fetch.
	scheduleHeadGapRecovery(state, "500", false)
	time.Sleep(50 * time.Millisecond)
	if calls.Load() != 1 {
		t.Fatalf("expected no duplicate fetch after gap closed, got %d calls", calls.Load())
	}
}

func TestHeadGapRecoveryBacksOffWhenUpdatedAtUnchangedWithoutNewMessage(t *testing.T) {
	db := newHeadGapTestDB(t)
	if _, err := db.Exec(`
		INSERT INTO threads (id, title, updated_at, is_group, is_e2ee) VALUES ('501', 'Group', 3000, 1, 0);
		INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing) VALUES ('m1', '501', '200', 'hi', 1000, 0);
	`); err != nil {
		t.Fatal(err)
	}
	var calls atomic.Int32
	state := &messengerRuntime{
		db:     db,
		status: "connected",
		userID: 100,
		events: eventstore.New(),
		headGap: headGapState{
			cooldownOverride: 10 * time.Millisecond,
			fetchOverride: func(ctx context.Context, threadID string) (*table.LSTable, error) {
				calls.Add(1)
				return &table.LSTable{}, nil
			},
		},
	}

	scheduleHeadGapRecovery(state, "501", false)
	waitForHeadGapCalls(t, &calls, 1, 2*time.Second)
	waitForHeadGapIdle(t, state, "501")

	// Same updated_at and previous attempt didn't grow messages -> must back off.
	time.Sleep(25 * time.Millisecond)
	scheduleHeadGapRecovery(state, "501", false)
	time.Sleep(40 * time.Millisecond)
	if calls.Load() != 1 {
		t.Fatalf("expected backoff for unchanged updated_at, got %d calls", calls.Load())
	}

	// Once updated_at advances, recovery runs again.
	if _, err := db.Exec(`UPDATE threads SET updated_at=4000 WHERE id='501'`); err != nil {
		t.Fatal(err)
	}
	scheduleHeadGapRecovery(state, "501", false)
	waitForHeadGapCalls(t, &calls, 2, 2*time.Second)
}

func TestActiveThreadSequenceBumpSyncCoalescesAndFetchesLatest(t *testing.T) {
	db := newHeadGapTestDB(t)
	if _, err := db.Exec(`
		INSERT INTO threads (id, title, updated_at, is_group, is_e2ee) VALUES ('700', 'Active Group', 1000, 1, 0);
		INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing) VALUES ('m1', '700', '200', 'old', 1000, 0);
	`); err != nil {
		t.Fatal(err)
	}
	var calls atomic.Int32
	state := &messengerRuntime{
		db:     db,
		status: "connected",
		userID: 100,
		events: eventstore.New(),
		headGap: headGapState{
			sequenceBumpDebounceOverride: 25 * time.Millisecond,
			sequenceBumpCooldownOverride: 50 * time.Millisecond,
			fetchOverride: func(ctx context.Context, threadID string) (*table.LSTable, error) {
				calls.Add(1)
				return &table.LSTable{
					LSInsertMessage: []*table.LSInsertMessage{
						{MessageId: "m2", ThreadKey: 700, SenderId: 200, Text: "fresh via bump", TimestampMs: 1500},
					},
				}, nil
			},
		},
	}

	setActiveNonE2EEThread(state, "700")
	// Burst of 4 sequence-only bumps should coalesce into 1 fetch.
	scheduleActiveThreadSequenceBumpSync(state)
	scheduleActiveThreadSequenceBumpSync(state)
	scheduleActiveThreadSequenceBumpSync(state)
	scheduleActiveThreadSequenceBumpSync(state)

	waitForHeadGapCalls(t, &calls, 1, 2*time.Second)
	waitForHeadGapIdle(t, state, "700")
	time.Sleep(60 * time.Millisecond)
	if calls.Load() != 1 {
		t.Fatalf("expected coalesced single fetch, got %d", calls.Load())
	}
	var body string
	if err := db.QueryRow(`SELECT body FROM messages WHERE id='m2' AND thread_id='700'`).Scan(&body); err != nil || body != "fresh via bump" {
		t.Fatalf("expected m2 persisted, got body=%q err=%v", body, err)
	}
}

func TestThreadMessagesRouteTriggersHeadGapRecoveryForNonE2EEThread(t *testing.T) {
	db := newHeadGapTestDB(t)
	if _, err := db.Exec(`
		INSERT INTO threads (id, title, updated_at, is_group, is_e2ee) VALUES ('800', 'Open Group', 5000, 1, 0);
		INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing) VALUES ('m1', '800', '200', 'old', 1000, 0);
	`); err != nil {
		t.Fatal(err)
	}
	var calls atomic.Int32
	state := &messengerRuntime{
		db:     db,
		status: "connected",
		userID: 100,
		events: eventstore.New(),
		headGap: headGapState{
			cooldownOverride: 20 * time.Millisecond,
			fetchOverride: func(ctx context.Context, threadID string) (*table.LSTable, error) {
				calls.Add(1)
				if threadID != "800" {
					t.Errorf("got threadID=%s, want 800", threadID)
				}
				return &table.LSTable{
					LSInsertMessage: []*table.LSInsertMessage{
						{MessageId: "m2", ThreadKey: 800, SenderId: 200, Text: "caught up", TimestampMs: 5000},
					},
				}, nil
			},
		},
	}

	mux := http.NewServeMux()
	registerThreadMessagesRoute(mux, state)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/v1/threads/800/messages", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d: %s", rec.Code, rec.Body.String())
	}

	waitForHeadGapCalls(t, &calls, 1, 2*time.Second)
	waitForHeadGapIdle(t, state, "800")

	var body string
	if err := db.QueryRow(`SELECT body FROM messages WHERE id='m2' AND thread_id='800'`).Scan(&body); err != nil || body != "caught up" {
		t.Fatalf("expected m2 persisted, got body=%q err=%v", body, err)
	}
}

func TestDiagnosticsReportsSyncTelemetryWithoutLeakingSecrets(t *testing.T) {
	db := newHeadGapTestDB(t)
	client := newMessagixClient(&cookies.Cookies{Platform: types.Messenger}, newMessagixLogger())
	state := &messengerRuntime{db: db, client: client, status: "connected"}
	state.recordLightspeedTableStats(&table.LSTable{
		LSHandleSyncFailure:       []*table.LSHandleSyncFailure{{}},
		LSDisableSyncForSyncGroup: []*table.LSDisableSyncForSyncGroup{{SyncGroup: 1}},
	}, true)
	state.recordHeadGapRecovery(nil)

	mux := http.NewServeMux()
	registerDiagnosticsRoute(mux, state)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/v1/diagnostics", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d", rec.Code)
	}
	var payload map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &payload); err != nil {
		t.Fatal(err)
	}
	if payload["platform"] != "messenger" {
		t.Errorf("platform = %v, want messenger", payload["platform"])
	}
	if payload["hasNativeSession"] != false {
		t.Errorf("hasNativeSession = %v, want false", payload["hasNativeSession"])
	}
	if payload["nativeMailboxConfigured"] != true {
		t.Errorf("nativeMailboxConfigured = %v, want true", payload["nativeMailboxConfigured"])
	}
	if int(payload["sequenceOnlyBumpCount"].(float64)) != 1 {
		t.Errorf("sequenceOnlyBumpCount = %v, want 1", payload["sequenceOnlyBumpCount"])
	}
	if int(payload["syncFailureCount"].(float64)) != 1 {
		t.Errorf("syncFailureCount = %v, want 1", payload["syncFailureCount"])
	}
	if int(payload["headGapRecoveryCount"].(float64)) != 1 {
		t.Errorf("headGapRecoveryCount = %v, want 1", payload["headGapRecoveryCount"])
	}
	if payload["lastLightspeedTableAt"] == "" {
		t.Errorf("expected non-empty lastLightspeedTableAt")
	}
}

func TestHeadGapRecoverySkipsNoOpSyncEventsAndPreservesTheme(t *testing.T) {
	db := newHeadGapTestDB(t)
	if _, err := db.Exec(`
		INSERT INTO threads (id, title, snippet, updated_at, is_group, is_e2ee) VALUES ('900', 'Themed Group', 'same', 1000, 1, 0);
		INSERT INTO messages (id, thread_id, sender_id, body, timestamp, outgoing) VALUES ('m1', '900', '200', 'same', 1000, 0);
		INSERT INTO conversation_themes (id, palette) VALUES (77, '{"outgoing":"#ff0000","wallpaper":"https://cdn.example/bg.jpg"}');
		INSERT INTO thread_themes (thread_id, theme_id, outgoing) VALUES ('900', 77, 16711680);
	`); err != nil {
		t.Fatal(err)
	}
	notifier := eventstore.New()
	waiter := notifier.Snapshot()
	var calls atomic.Int32
	state := &messengerRuntime{
		db:     db,
		status: "connected",
		userID: 100,
		events: notifier,
		headGap: headGapState{
			sequenceBumpCooldownOverride: 10 * time.Millisecond,
			fetchOverride: func(ctx context.Context, threadID string) (*table.LSTable, error) {
				calls.Add(1)
				// Returns identical message + LSDeleteThenInsertThread omitting ThemeFbid/OutgoingBubbleColor.
				return &table.LSTable{
					LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{
						{ThreadKey: 900, ThreadName: "Themed Group", Snippet: "same", LastActivityTimestampMs: 1000, FolderName: "inbox"},
					},
					LSInsertMessage: []*table.LSInsertMessage{
						{MessageId: "m1", ThreadKey: 900, SenderId: 200, Text: "same", TimestampMs: 1000},
					},
				}, nil
			},
		},
	}

	scheduleHeadGapRecovery(state, "900", true)
	waitForHeadGapCalls(t, &calls, 1, 2*time.Second)
	waitForHeadGapIdle(t, state, "900")

	var eventCount int
	if err := db.QueryRow(`SELECT COUNT(*) FROM sync_events WHERE thread_id='900'`).Scan(&eventCount); err != nil {
		t.Fatal(err)
	}
	if eventCount != 0 {
		t.Fatalf("no-op head-gap fetch emitted %d sync_events, want 0", eventCount)
	}
	select {
	case <-waiter:
		t.Fatal("no-op head-gap fetch must not wake event subscribers")
	default:
	}
	theme := readThreadTheme(context.Background(), db, "900")
	if theme == nil || theme["wallpaper"] != "https://cdn.example/bg.jpg" {
		t.Fatalf("existing thread theme was wiped or altered: %v", theme)
	}
}
