// Lightweight WebSocket & fetch observer to expose real transport state to CompilerBroker.
const NETWORK_HOOK = (() => {
  let connectionStatus = navigator.onLine ? "connecting" : "offline";
  let inFlightFetches = 0;
  let lastSocketActivityAt = 0;
  let lastFrameAt = 0;
  const openSockets = new Set();
  const listeners = new Set();

  function emitStatus(next) {
    if (next === connectionStatus) return;
    connectionStatus = next;
    for (const fn of listeners) {
      try { fn(connectionStatus); } catch (_) {}
    }
  }

  function recomputeSocketStatus() {
    if (!navigator.onLine) {
      emitStatus("offline");
      return;
    }
    if (openSockets.size > 0) {
      emitStatus("connected");
    } else if (connectionStatus === "connected") {
      emitStatus("reconnecting");
    }
  }

  if (typeof window !== "undefined") {
    window.addEventListener("online", () => {
      emitStatus(openSockets.size > 0 ? "connected" : "connecting");
    });
    window.addEventListener("offline", () => {
      emitStatus("offline");
    });
  }

  const NativeWebSocket = typeof window !== "undefined" ? window.WebSocket : null;
  if (NativeWebSocket && !NativeWebSocket.__mnHooked) {
    const WrappedWebSocket = function (url, protocols) {
      const ws = protocols !== undefined
        ? new NativeWebSocket(url, protocols)
        : new NativeWebSocket(url);

      const urlStr = String(url || "");
      const isChatSocket = /messenger\.com|facebook\.com|edge-chat|gateway/i.test(urlStr);
      if (isChatSocket) {
        ws.addEventListener("open", () => {
          openSockets.add(ws);
          lastSocketActivityAt = Date.now();
          recomputeSocketStatus();
        });
        ws.addEventListener("message", () => {
          lastSocketActivityAt = Date.now();
          lastFrameAt = lastSocketActivityAt;
        });
        ws.addEventListener("close", () => {
          openSockets.delete(ws);
          recomputeSocketStatus();
        });
        ws.addEventListener("error", () => {
          openSockets.delete(ws);
          recomputeSocketStatus();
        });

        const origSend = ws.send.bind(ws);
        ws.send = function (data) {
          lastSocketActivityAt = Date.now();
          return origSend(data);
        };
      }
      return ws;
    };

    WrappedWebSocket.prototype = NativeWebSocket.prototype;
    WrappedWebSocket.CONNECTING = NativeWebSocket.CONNECTING;
    WrappedWebSocket.OPEN = NativeWebSocket.OPEN;
    WrappedWebSocket.CLOSING = NativeWebSocket.CLOSING;
    WrappedWebSocket.CLOSED = NativeWebSocket.CLOSED;
    WrappedWebSocket.__mnHooked = true;
    window.WebSocket = WrappedWebSocket;
  }

  const nativeFetch = typeof window !== "undefined" && typeof window.fetch === "function"
    ? window.fetch.bind(window)
    : null;
  if (nativeFetch && !window.fetch.__mnHooked) {
    const wrappedFetch = function (...args) {
      inFlightFetches++;
      return nativeFetch(...args).finally(() => {
        inFlightFetches = Math.max(0, inFlightFetches - 1);
      });
    };
    wrappedFetch.__mnHooked = true;
    window.fetch = wrappedFetch;
  }

  return {
    getStatus: () => connectionStatus,
    getInFlightFetches: () => inFlightFetches,
    getLastSocketActivityAt: () => lastSocketActivityAt,
    getLastFrameAt: () => lastFrameAt,
    isNetworkIdle: () => inFlightFetches === 0,
    subscribe(fn) {
      if (typeof fn === "function") listeners.add(fn);
      return () => listeners.delete(fn);
    }
  };
})();
