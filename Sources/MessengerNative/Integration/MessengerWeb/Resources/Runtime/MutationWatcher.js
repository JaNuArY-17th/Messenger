// Observes mutations and delegates classification and scheduling.
  function installMutationWatchers() {
    const observer = new MutationObserver((mutations) => {
      let touchedLog = false;
      let touchedOther = false;
      for (const mutation of mutations) {
        const target = mutation.target.nodeType === Node.ELEMENT_NODE ? mutation.target : mutation.target.parentElement;
        if (isIgnoredMutation(target)) continue;
        if (isMessageLogMutation(target)) { invalidateArticle(target); touchedLog = true; }
        else touchedOther = true;
      }
      if (touchedLog) scheduleFastLogScan();
      if (touchedOther) scheduleSidebarScan();
    });
    if (document.body) observer.observe(document.body, {
      childList: true, subtree: true, characterData: true, attributes: true,
      attributeFilter: ["aria-current", "aria-expanded", "aria-label", "src", "data-message-id", "aria-pressed"]
    });
    const title = findDocumentTitle();
    if (title) new MutationObserver(scheduleSidebarScan).observe(title, { childList: true });
  }
