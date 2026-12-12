// Stable native-callable command surface. DOM traversal stays in ActionDomAdapter.
  window.__MessengerBridge = Object.fromEntries(
    Object.keys(ACTION_DOM_ADAPTER).map((name) => [
      name,
      (...args) => ACTION_DOM_ADAPTER[name].apply(ACTION_DOM_ADAPTER, args)
    ])
  );
