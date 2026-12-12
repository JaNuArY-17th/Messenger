// DOM bridge for MutationObserver target classification and document title lookup.
  function isMessageLogMutation(target) { return !!(target && target.closest && target.closest(META_SELECTORS.log)); }
  function findDocumentTitle() { return document.querySelector(META_SELECTORS.title); }
