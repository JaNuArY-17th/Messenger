// Starts observation and scanning once all adapters have been initialized.
  function boot() {
    applyHeadlessClasses(false);
    installMutationWatchers();
    if (typeof LIGHTSPEED_ADAPTER !== "undefined") {
      LIGHTSPEED_ADAPTER.subscribe((changedStores) => {
        if (lastAuthStatus !== "ready") return;
        const touchedMessages = changedStores.some((s) => /message|reaction|attachment|participant/i.test(s));
        const touchedThreads = changedStores.some((s) => /thread|contact|attach/i.test(s));
        if (touchedMessages) scanMessagesOnly(false);
        if (touchedThreads) scanThreads(false);
        if (changedStores.includes("attach")) emitLightspeedStatusOnce();
      });
    }
    scanNow(true);
    startPeriodicScanning();
  }
  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", boot, { once: true });
  } else { boot(); }
})();
