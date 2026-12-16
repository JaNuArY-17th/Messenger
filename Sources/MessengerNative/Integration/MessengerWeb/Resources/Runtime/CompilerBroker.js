// Request/response compiler & topic-event broker inside WKWebView.
const COMPILER_BROKER = (() => {
  let activeOpenRequestID = null;
  let lastConnectionStatus = "";

  if (typeof NETWORK_HOOK !== "undefined") {
    NETWORK_HOOK.subscribe((status) => {
      if (status !== lastConnectionStatus) {
        lastConnectionStatus = status;
        post({ type: "connectionStatus", connectionStatus: status });
      }
    });
  }

  function isOpeningThread(threadID) {
    return Boolean(activeOpenRequestID && (!threadID || extractThreadId(location.pathname) !== threadID));
  }

  async function readHydratedThreadSnapshot(threadID) {
    const urlThreadID = extractThreadId(location.pathname);
    let header = typeof scrapeActiveHeader === "function" ? scrapeActiveHeader() : null;
    if (header && header.threadId && header.threadId !== threadID) {
      header = null;
    }

    if (typeof LIGHTSPEED_ADAPTER !== "undefined" && LIGHTSPEED_ADAPTER.isReady()) {
      try {
        const res = await LIGHTSPEED_ADAPTER.queryMessages(threadID, { limit: 80 });
        const raw = Array.isArray(res) ? res : (res && Array.isArray(res.messages) ? res.messages : []);
        if (raw.length > 0) {
          const messages = typeof hydrateLightspeedMessages === "function"
            ? await hydrateLightspeedMessages(raw)
            : raw;
          if (messages && messages.length > 0) {
            return {
              header: header || { threadId: threadID, title: "", subtitle: "", href: `/t/${threadID}/`, isE2EE: location.pathname.includes("/e2ee/") },
              messages,
              source: "reStore"
            };
          }
        }
      } catch (_) {}
    }

    if (urlThreadID === threadID && typeof scrapeMessages === "function") {
      const domMessages = scrapeMessages(false);
      if (Array.isArray(domMessages) && domMessages.length > 0) {
        return {
          header: header || { threadId: threadID, title: "", subtitle: "", href: location.pathname, isE2EE: location.pathname.includes("/e2ee/") },
          messages: domMessages,
          source: "dom"
        };
      }
    }

    return null;
  }

  async function openThread(threadID, href, requestID, timeoutMs = 10000) {
    if (!threadID || !requestID) {
      return { requestID: requestID || "", status: "error", threadID: threadID || "", messages: [], source: "none" };
    }

    activeOpenRequestID = requestID;
    const deadline = Date.now() + Math.max(1000, timeoutMs);
    const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

    const targetHref = href && href.startsWith("/") ? href : `/t/${threadID}/`;
    if (extractThreadId(location.pathname) !== threadID) {
      ACTION_DOM_ADAPTER.selectThread(targetHref);
    }

    let emptySettledSince = 0;
    while (Date.now() < deadline) {
      if (activeOpenRequestID !== requestID) {
        return { requestID, status: "cancelled", threadID, messages: [], source: "none" };
      }

      const snapshot = await readHydratedThreadSnapshot(threadID);
      if (activeOpenRequestID !== requestID) {
        return { requestID, status: "cancelled", threadID, messages: [], source: "none" };
      }

      if (snapshot && snapshot.messages.length > 0) {
        const urlMatches = extractThreadId(location.pathname) === threadID;
        const hasComposer = Boolean(
          document.querySelector(META_SELECTORS.main_textbox) ||
          document.querySelector(META_SELECTORS.main_textbox_2)
        );
        // Ensure SPA route and composer DOM are mounted before dismissing skeleton so the first send never fails
        if (urlMatches && hasComposer) {
          activeOpenRequestID = null;
          return {
            requestID,
            status: "ok",
            threadID,
            header: snapshot.header,
            messages: snapshot.messages,
            historyExhausted: false,
            source: snapshot.source
          };
        }
      }

      const urlMatches = extractThreadId(location.pathname) === threadID;
      const netIdle = typeof NETWORK_HOOK === "undefined" || NETWORK_HOOK.isNetworkIdle();
      if (urlMatches && netIdle) {
        if (!emptySettledSince) emptySettledSince = Date.now();
        // Wait at least 1.5s after route+network settle to distinguish truly empty thread from lazy E2EE hydration
        if (Date.now() - emptySettledSince >= 1500) {
          const header = typeof scrapeActiveHeader === "function" ? scrapeActiveHeader() : null;
          if (header && header.threadId === threadID) {
            activeOpenRequestID = null;
            return {
              requestID,
              status: "ok",
              threadID,
              header,
              messages: [],
              historyExhausted: true,
              source: "empty"
            };
          }
        }
      } else {
        emptySettledSince = 0;
      }

      await delay(120);
    }

    if (activeOpenRequestID === requestID) activeOpenRequestID = null;
    return { requestID, status: "timeout", threadID, messages: [], source: "none" };
  }

  async function ensureComposerReady(threadID, replyID, timeoutMs = 2500) {
    const deadline = Date.now() + timeoutMs;
    const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
    let triggeredNav = false;

    while (Date.now() < deadline) {
      const box = typeof queryComposerBox === "function"
        ? queryComposerBox()
        : (document.querySelector(META_SELECTORS.main_textbox) || document.querySelector(META_SELECTORS.main_textbox_2));
      const threadReady = typeof isThreadActiveForSend === "function"
        ? isThreadActiveForSend(threadID)
        : extractThreadId(location.pathname) === threadID;

      if (box && threadReady) return true;

      if (!threadReady && !replyID && !triggeredNav && threadID) {
        triggeredNav = true;
        ACTION_DOM_ADAPTER.selectThread(`/t/${threadID}/`);
      }
      await delay(60);
    }
    return false;
  }

  async function sendMessage(text, threadID, replyID, clientRequestID, replyRequestID) {
    await ensureComposerReady(threadID, replyID, 2500);
    const ok = await ACTION_DOM_ADAPTER.sendText(text, threadID, replyID, clientRequestID, replyRequestID);
    const status = ok ? "sent" : "failed";
    const diag = typeof lastSendDiagnostics !== "undefined" ? lastSendDiagnostics : { reason: ok ? "ok" : "unknown" };
    post({
      type: "messageAck",
      clientRequestID,
      threadID,
      status
    });
    return {
      clientRequestID,
      threadID,
      status,
      reason: diag.reason || (ok ? "ok" : "unknown"),
      details: diag
    };
  }

  return {
    openThread,
    sendMessage,
    isOpeningThread,
    getConnectionStatus: () => (typeof NETWORK_HOOK !== "undefined" ? NETWORK_HOOK.getStatus() : "connecting")
  };
})();
