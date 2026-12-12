// Scan orchestration and bridge event emission.
  let lastProfileKey = null;
  function scanMessagesOnly(force) {
    const header = scrapeActiveHeader(force);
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

    const messages = scrapeMessages();
    if (messages) {
      const mKey = JSON.stringify(messages);
      if (force || mKey !== lastMessagesKey) {
        lastMessagesKey = mKey;
        post({
          type: "messages",
          activeHeader: header,
          messages
        });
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

    const threads = scrapeThreads();
    if (threads) {
      const key = JSON.stringify(threads) + "|" + parseTitleUnreadCount();
      if (force || key !== lastThreadsKey) {
        lastThreadsKey = key;
        post({
          type: "threads",
          threads,
          unreadTitleCount: parseTitleUnreadCount()
        });
      }
    }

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
