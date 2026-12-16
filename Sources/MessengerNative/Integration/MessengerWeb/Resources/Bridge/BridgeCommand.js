// Stable native-callable command surface. DOM traversal stays in ActionDomAdapter;
// compiler RPCs delegate to COMPILER_BROKER.
  window.__MessengerBridge = {
    ...Object.fromEntries(
      Object.keys(ACTION_DOM_ADAPTER).map((name) => [
        name,
        (...args) => ACTION_DOM_ADAPTER[name].apply(ACTION_DOM_ADAPTER, args)
      ])
    ),
    openThread: (threadID, href, requestID, timeoutMs) =>
      COMPILER_BROKER.openThread(threadID, href, requestID, timeoutMs),
    sendMessage: (text, threadID, replyID, clientRequestID, replyRequestID) =>
      COMPILER_BROKER.sendMessage(text, threadID, replyID, clientRequestID, replyRequestID),
    getConnectionStatus: () => COMPILER_BROKER.getConnectionStatus()
  };
