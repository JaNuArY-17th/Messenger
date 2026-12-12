// Starts observation and scanning once all adapters have been initialized.
  function boot() {
    applyHeadlessClasses(false);
    installMutationWatchers();
    scanNow(true);
    startPeriodicScanning();
  }
  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", boot, { once: true });
  } else { boot(); }
})();
