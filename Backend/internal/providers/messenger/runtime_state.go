package messenger

import (
	"context"
	"database/sql"
	eventstore "messenger-native/backend/internal/providers/messenger/storage/events"
	"sync"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/store/sqlstore"
	"maunium.net/go/mautrix/bridgev2"
)

type healthResponse struct {
	Status           string `json:"status"`
	ConnectionStatus string `json:"connectionStatus"`
	Version          int    `json:"protocolVersion"`
}

type messengerRuntime struct {
	diagnosticState
	mediaState
	threadBackfillState
	hydrationState
	historyState
	headGap             headGapState
	stagingRoot         string
	mu                  sync.RWMutex
	loginMu             sync.Mutex
	clientEventMu       sync.Mutex
	nicknameMu          sync.Mutex
	syncCoordinator     syncCoordinator
	client              *messagix.Client
	pendingLogin        *messagix.Client
	pendingLoginStarted bool
	pendingLoginStep    *bridgev2.LoginStep
	pendingLoginCancel  context.CancelCauseFunc
	status              string
	userID              int64
	name                string
	avatarURL           string
	db                  *sql.DB
	backfill            *backfillCoordinator
	waStore             *sqlstore.Container
	waClient            *whatsmeow.Client
	waClientUserID      int64
	waClientOwnerClient *messagix.Client
	events              *eventstore.Notifier
	// typingTaskExecutor/typingPresenceSender override the live clients for
	// the typing-send route in tests; nil means use state.client/state.waClient.
	typingTaskExecutor   statelessTaskExecutor
	typingPresenceSender chatPresenceSender
	// readTaskExecutor overrides the live client for the mark-as-read route in
	// tests; nil means use state.client.
	readTaskExecutor readTaskExecutor
	// editTaskExecutor overrides the live client for the edit-message route in
	// tests; nil means use state.client.
	editTaskExecutor editTaskExecutor
	// unsendTaskExecutor overrides the live client for the unsend routes in
	// tests; nil means use state.client.
	unsendTaskExecutor  unsendTaskExecutor
	forwardTaskExecutor forwardTaskExecutor
	// threadMgmtTaskExecutor overrides the live client for thread management routes in
	// tests; nil means use state.client.
	threadMgmtTaskExecutor threadMgmtTaskExecutor
	// pollTaskExecutor overrides the live client for poll routes in tests;
	// nil means use state.client.
	pollTaskExecutor pollTaskExecutor
	// groupTaskExecutor overrides the live client for group management routes
	// in tests; nil means use state.client.
	groupTaskExecutor groupTaskExecutor
	// e2eeActionSenderOverride overrides the live whatsmeow client for the E2EE
	// edit/unsend/reaction routes in tests; nil means use state.waClient.
	e2eeActionSenderOverride e2eeActionSender
	// reactionTaskExecutor overrides the live client for the Lightspeed
	// reaction routes in tests; nil means use state.client.
	reactionTaskExecutor unsendTaskExecutor
	// historyFetchOverride overrides upstream Lightspeed/E2EE history fetches in tests.
	historyFetchOverride func(ctx context.Context, threadID string, beforeTimestamp int64, beforeMessageID string) (int, bool, error)
}

type historyState struct {
	previewRecoveryMu    sync.Mutex
	previewRecovery      map[string]time.Time
	historyMu            sync.Mutex
	historyPreviewMu     sync.Mutex
	historyRunMu         sync.Mutex
	historyPrefetch      historyPrefetcher
	e2eeReconnectMu             sync.Mutex
	e2eeReconnectRunning        bool
	e2eeReconnectPending        bool
	e2eeReconnectRefreshPending bool
}

type hydrationState struct {
	hydrationMu              sync.Mutex
	hydratingContacts        bool
	hydratedContacts         map[int64]time.Time
	hydratedGroups           map[int64]time.Time
	bulkContactsSyncedUserID int64
	joinedGroupsSyncedUserID int64
}

type threadBackfillState struct {
	threadListBackfillMu       sync.Mutex
	threadBackfillCancel       context.CancelFunc
	threadBackfillGeneration   uint64
	threadBackfillRunning      bool
	threadBackfillRegularPages int
	threadBackfillE2EEPages    int
}

type mediaState struct {
	mediaRefreshLocks [256]mediaRefreshLock
	giphy             giphyCatalog
	stickerPacks      stickerPackCache
}

type diagnosticState struct {
	diagMu                sync.Mutex
	recentErrors          []string
	lastLightspeedTableAt time.Time
	sequenceOnlyBumpCount int64
	syncFailureCount      int64
	disabledSyncGroups    []int64
	headGapRecoveryCount  int64
	headGapLastError      string
}
