// Debounce, auth retry, and periodic scan scheduling only.
  let fastLogTimer = null;
  let sidebarTimer = null;
  function scheduleAuthRescans() {
    setTimeout(() => scanNow(true), 250);
    setTimeout(() => scanNow(true), 800);
    setTimeout(() => scanNow(true), 1800);
    setTimeout(() => scanNow(true), 3500);
  }

  function scheduleFastLogScan() {
    if (fastLogTimer) clearTimeout(fastLogTimer);
    fastLogTimer = setTimeout(() => {
      if (lastAuthStatus === "ready") {
        scanMessagesOnly(false);
      } else {
        scanNow(false);
      }
    }, 30);
  }

  function scheduleSidebarScan() {
    if (sidebarTimer) clearTimeout(sidebarTimer);
    sidebarTimer = setTimeout(() => scanNow(false), 110);
  }

  function startPeriodicScanning() {
    setInterval(() => scanNow(false), 4000);
  }
