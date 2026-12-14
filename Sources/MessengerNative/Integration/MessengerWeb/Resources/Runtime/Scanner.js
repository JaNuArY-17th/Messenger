// Scan orchestration and bridge event emission.
  let lastProfileKey = null;

  function scanThreads(force) {
    const threads = scrapeThreads();
    if (!threads || activeThreadLoadRequest) return null;
    const unreadTitleCount = parseTitleUnreadCount();
    const key = JSON.stringify(threads) + "|" + unreadTitleCount;
    if (force || key !== lastThreadsKey) {
      lastThreadsKey = key;
      post({ type: "threads", threads, unreadTitleCount });
    }
    return threads;
  }

  let messageSession = "";
  let lastRoute = "";
  let revision = 0;
  let fingerprints = new Map();
  function scanMessagesOnly(force) {
    const header = scrapeActiveHeader();
    if (header) {
      const hKey = JSON.stringify(header);
      if (force || hKey !== lastHeaderKey) {
        lastHeaderKey = hKey;
        post({ type: "activeHeader", activeHeader: header });
      }
    }

    const isTyping = detectTypingIndicator();
    if (force || isTyping !== lastTypingState) {
      lastTypingState = isTyping;
      post({ type: "typing", isTyping });
    }

    const threadID = extractThreadId(location.pathname);
    if (!threadID) return 0;
    if (threadID !== lastRoute) {
      lastRoute = threadID;
      revision = 0;
      messageSession = crypto.randomUUID();
      fingerprints.clear();
      force = true;
    }
    const messages = scrapeMessages(force);
    if (messages) {
      const next = new Map();
      const changed = [];
      for (const message of messages) {
        const old = fingerprints.get(message.id);
        const key = old?.row === message ? old.key : JSON.stringify(message);
        next.set(message.id, {row: message, key});
        if (key !== old?.key) changed.push(message);
      }
      if (force || changed.length || next.size !== fingerprints.size) {
        const full = force || revision === 0 || changed.length >= messages.length;
        post({
          type: full ? "messages" : "messageDelta",
          threadID, activeHeader: header, messageSession, revision: ++revision,
          messageOrder: full ? null : [...next.keys()],
          messages: full ? messages : changed
        });
        fingerprints = next;
      }
    }
    return messages ? messages.length : 0;
  }

  function scanNow(force) {
    if (location.hostname === "www.facebook.com" && location.pathname === "/") {
      if (!window.__mnRedirectingToMessenger) {
        window.__mnRedirectingToMessenger = true;
        location.href = "https://www.messenger.com/";
      }
      return;
    }

    const auth = detectAuthState();
    lastAuthStatus = auth.status;
    applyHeadlessClasses(auth.status === "ready");

    const restoreBanner = auth.status === "ready"
      ? detectE2EERestoreBanner()
      : { available: false, message: null };

    const authKey = JSON.stringify({
      prompt: auth.prompt,
      e2eeRestoreAvailable: restoreBanner.available,
      e2eeRestoreMessage: restoreBanner.message
    });
    if (force || authKey !== lastAuthKey) {
      lastAuthKey = authKey;
      post({
        type: "authState",
        authStatus: auth.status,
        authReason: auth.reason,
        authPrompt: auth.prompt,
        unreadTitleCount: parseTitleUnreadCount(),
        e2eeRestoreAvailable: restoreBanner.available,
        e2eeRestoreMessage: restoreBanner.message
      });
    }

    if (auth.status !== "ready") return;

    autoCollapseRightDrawer();

    const threads = scanThreads(force);

    const searchResults = scrapeSearchResults();
    const sKey = JSON.stringify(searchResults);
    if (force || sKey !== lastSearchKey) {
      lastSearchKey = sKey;
      post({
        type: "searchResults",
        searchResults
      });
    }

    const profile = scrapeProfile();
    const profileKey = JSON.stringify(profile);
    if (profile && (force || profileKey !== lastProfileKey)) {
      lastProfileKey = profileKey;
      post({ type: "profile", profile });
    }

    const msgCount = scanMessagesOnly(force);
    emitMetrics(threads ? threads.length : 0, msgCount);
  }
