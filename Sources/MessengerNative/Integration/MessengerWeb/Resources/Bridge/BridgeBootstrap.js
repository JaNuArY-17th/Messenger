// Native bridge bootstrap, versioned event transport, and shared state.
(function () {
  if (window.__MessengerBridgeInstalled) return;
  window.__MessengerBridgeInstalled = true;

  const BRIDGE_PROTOCOL_VERSION = 1;

  const HANDLER = () =>
    window.webkit &&
    window.webkit.messageHandlers &&
    window.webkit.messageHandlers.messengerBridge;

  function post(payload) {
    try {
      const h = HANDLER();
      if (h) h.postMessage({ ...payload, protocolVersion: BRIDGE_PROTOCOL_VERSION });
    } catch (_) {}
  }

  // State fingerprints to eliminate redundant IPC
  let lastAuthKey = "";
  let lastAuthStatus = "";
  let lastThreadsKey = "";
  let lastSearchKey = "";
  let lastMessagesKey = "";
  let lastHeaderKey = "";
  let lastTypingState = false;
  let lastMetricsAt = 0;
