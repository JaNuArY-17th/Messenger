// DOM backed typing and resource metrics.
  function detectTypingIndicator() {
    const log = document.querySelector(META_SELECTORS.main_log);
    if (!log) return false;
    return !!log.querySelector(META_SELECTORS.typing_indicator);
  }

  function emitMetrics(threadCount, messageCount) {
    const now = Date.now();
    if (now - lastMetricsAt < 15000) return;
    lastMetricsAt = now;
    post({
      type: "metrics",
      metrics: {
        domNodeCount: document.querySelectorAll(META_SELECTORS.selector).length,
        imageCount: document.querySelectorAll(META_SELECTORS.img_3).length,
        svgCount: document.querySelectorAll(META_SELECTORS.svg_2).length,
        threadCount,
        messageCount,
        updatedAt: now / 1000
      }
    });
  }
