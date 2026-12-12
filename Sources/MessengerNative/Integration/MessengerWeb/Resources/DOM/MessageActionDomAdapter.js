// DOM lookups and pointer interactions needed by message commands.
  function findMessageArticle(messageId, threadId) {
    if (extractThreadId(location.pathname) !== threadId) return null;
    const log = document.querySelector(META_SELECTORS.main_log);
    if (!log) return null;
    const articles = Array.from(log.querySelectorAll(META_SELECTORS.article));
    if (messageId.startsWith("fallback_")) {
      const message = scrapeMessages()?.find(message => message.id === messageId);
      return message ? articles[message.domIndex] : null;
    }
    return articles.find(article =>
      article.getAttribute("data-message-id") === messageId ||
      article.querySelector(META_SELECTORS.element_data_scope_messages_table)?.getAttribute("data-message-id") === messageId
    ) ?? null;
  }

  // Hover helper scoped strictly to the target [role="article"] bubble
  function hoverArticle(messageId, threadId) {
    const article = findMessageArticle(messageId, threadId);
    if (!article) return null;

    try {
      article.scrollIntoView({ block: "center", behavior: "instant" });
    } catch (_) {}

    const target =
      article.querySelector(META_SELECTORS.element_data_scope_messages_table_dir_auto) ||
      article.querySelector(META_SELECTORS.element_data_scope_messages_table_2) ||
      article;
    const rect = target.getBoundingClientRect();
    const opts = {
      bubbles: true,
      cancelable: true,
      clientX: rect.left + rect.width / 2,
      clientY: rect.top + rect.height / 2
    };
    const row = article.closest("[role=\"row\"]");
    const hoverTargets = [target, article, row].filter((el, idx, arr) => el && arr.indexOf(el) === idx);
    for (const el of hoverTargets) {
      el.dispatchEvent(new PointerEvent("pointerover", opts));
      el.dispatchEvent(new PointerEvent("pointerenter", opts));
      el.dispatchEvent(new MouseEvent("mouseover", opts));
      el.dispatchEvent(new MouseEvent("mouseenter", opts));
      el.dispatchEvent(new MouseEvent("mousemove", opts));
    }
    return article;
  }

  // Public API invoked from Swift via evaluateJavaScript
