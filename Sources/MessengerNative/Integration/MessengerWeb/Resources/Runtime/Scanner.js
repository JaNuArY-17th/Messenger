// Scan orchestration and bridge event emission.
  let lastProfileKey = null;
  let lastLightspeedStatusKey = "";
  let lightspeedThreadScanInFlight = false;
  let lightspeedMessageScanInFlight = false;

  function emitLightspeedStatusOnce() {
    if (typeof LIGHTSPEED_ADAPTER === "undefined") return;
    LIGHTSPEED_ADAPTER.probeSchema().then((status) => {
      if (!status) return;
      const key = JSON.stringify({
        isAvailable: status.isAvailable,
        databaseName: status.databaseName,
        hasThreads: status.threadCount > 0,
        hasMessages: status.messageCount > 0
      });
      if (key !== lastLightspeedStatusKey) {
        lastLightspeedStatusKey = key;
        post({ type: "lightspeedStatus", lightspeedStatus: status });
      }
    }).catch(() => {});
  }

  function scanThreadsFromLightspeed(force) {
    if (typeof LIGHTSPEED_ADAPTER === "undefined" || !LIGHTSPEED_ADAPTER.isReady()) return false;
    if (activeThreadLoadRequest || lightspeedThreadScanInFlight) return true;
    lightspeedThreadScanInFlight = true;
    LIGHTSPEED_ADAPTER.queryThreads("chats", 60).then(async (threads) => {
      if (!threads || !threads.length) return;
      const needsDomEnrich = threads.some(
        (t) => !t.avatarURL || LIGHTSPEED_ADAPTER.isVaultedString(t.snippet) || LIGHTSPEED_ADAPTER.isVaultedString(t.title)
      );
      let resolved = threads;
      if (needsDomEnrich) {
        const domThreads = scrapeThreads() || [];
        const domById = new Map(domThreads.map((d) => [d.id, d]));
        resolved = await Promise.all(threads.map(async (t) => {
          const dom = domById.get(t.id);
          const snippet = LIGHTSPEED_ADAPTER.isVaultedString(t.snippet) ? (dom ? dom.snippet : "") : t.snippet;
          const title = LIGHTSPEED_ADAPTER.isVaultedString(t.title) ? (dom ? dom.title : "Conversation") : t.title;
          let avatarURL = t.avatarURL || (dom ? dom.avatarURL : null);
          if (avatarURL && avatarURL.startsWith("blob:")) {
            avatarURL = await LIGHTSPEED_ADAPTER.resolveMediaURL(avatarURL);
          }
          return { ...t, title, snippet, avatarURL };
        }));
      }
      const unreadTitleCount = parseTitleUnreadCount();
      const key = JSON.stringify(resolved) + "|" + unreadTitleCount;
      if (force || key !== lastThreadsKey) {
        lastThreadsKey = key;
        post({ type: "threads", threads: resolved, unreadTitleCount });
      }
    }).catch(() => {}).finally(() => {
      lightspeedThreadScanInFlight = false;
    });
    return true;
  }

  function emitMessagesPayload(threadID, header, messages, force) {
    if (!messages) return;
    if (typeof COMPILER_BROKER !== "undefined" && COMPILER_BROKER.isOpeningThread(threadID)) {
      return;
    }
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

  async function hydrateLightspeedMessages(rawMessages) {
    if (!Array.isArray(rawMessages) || !rawMessages.length) return [];
    const needsDom = rawMessages.some(
      (m) =>
        LIGHTSPEED_ADAPTER.isVaultedString(m.text) ||
        (m.replyTo && LIGHTSPEED_ADAPTER.isVaultedString(m.replyTo.snippet)) ||
        (!m.text && (!m.attachments || !m.attachments.length)) ||
        (m.attachments && m.attachments.some((a) => !a.url || a.url.startsWith("blob:")))
    );

    if (!needsDom) {
      return rawMessages.filter(
        (m) => m.text || (m.attachments && m.attachments.length) || (m.reactions && m.reactions.length)
      );
    }

    const domMsgs = scrapeMessages(false) || [];
    const domById = new Map(domMsgs.map((d) => [d.id, d]));

    const hydrated = await Promise.all(rawMessages.map(async (m) => {
      const dom = domById.get(m.id);
      const text = LIGHTSPEED_ADAPTER.isVaultedString(m.text) ? (dom ? dom.text : "") : m.text;
      const replyTo = m.replyTo
        ? {
            ...m.replyTo,
            snippet: LIGHTSPEED_ADAPTER.isVaultedString(m.replyTo.snippet)
              ? (dom && dom.replyTo ? dom.replyTo.snippet : "")
              : m.replyTo.snippet
          }
        : null;

      let attachments = Array.isArray(m.attachments) ? m.attachments : [];
      if ((!attachments.length || attachments.some((a) => !a.url || a.url.startsWith("blob:"))) && dom && dom.attachments && dom.attachments.length) {
        const domAtts = await Promise.all(dom.attachments.map(async (a) => {
          const url = a.url && a.url.startsWith("blob:") ? (await LIGHTSPEED_ADAPTER.resolveMediaURL(a.url)) || a.url : a.url;
          return { ...a, url };
        }));
        attachments = domAtts.filter((a) => a.url && !a.url.startsWith("blob:"));
      } else if (attachments.length) {
        attachments = (await Promise.all(attachments.map(async (a) => {
          const url = a.url && a.url.startsWith("blob:") ? (await LIGHTSPEED_ADAPTER.resolveMediaURL(a.url)) : a.url;
          return url ? { ...a, url } : null;
        }))).filter(Boolean);
      }

      return { ...m, text, replyTo, attachments };
    }));

    return hydrated.filter(
      (m) => m.text || (m.attachments && m.attachments.length) || (m.reactions && m.reactions.length)
    );
  }

  function scanMessagesFromLightspeed(threadID, header, force) {
    if (typeof LIGHTSPEED_ADAPTER === "undefined" || !LIGHTSPEED_ADAPTER.isReady()) return false;
    if (lightspeedMessageScanInFlight) return true;
    lightspeedMessageScanInFlight = true;
    LIGHTSPEED_ADAPTER.queryMessages(threadID, { limit: 80 }).then(async (result) => {
      if (!result || !result.messages || !result.messages.length) {
        // Older thread not hydrated into ReStore yet; fall back to DOM if already rendered
        const domFallback = scrapeMessages(false);
        if (domFallback && domFallback.length && extractThreadId(location.pathname) === threadID) {
          emitMessagesPayload(threadID, header, domFallback, force);
        }
        return;
      }
      if (extractThreadId(location.pathname) !== threadID) return;

      const finalMessages = await hydrateLightspeedMessages(result.messages);
      if (finalMessages.length) {
        emitMessagesPayload(threadID, header, finalMessages, force);
      }
    }).catch(() => {}).finally(() => {
      lightspeedMessageScanInFlight = false;
    });
    return true;
  }

  function scanThreads(force) {
    if (scanThreadsFromLightspeed(force)) {
      // Still allow DOM fallback if Lightspeed hasn't emitted any threads yet
      if (lastThreadsKey) return null;
    }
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
    if (scanMessagesFromLightspeed(threadID, header, force)) {
      if (fingerprints.size > 0) return fingerprints.size;
    }
    const messages = scrapeMessages(force);
    if (messages) {
      emitMessagesPayload(threadID, header, messages, force);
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

    emitLightspeedStatusOnce();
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
