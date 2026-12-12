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
      article.querySelector(META_SELECTORS.element_data_scope_messages_table)?.getAttribute("data-message-id") === messageId
    ) ?? null;
  }

  // Hover helper scoped strictly to the target [role="article"] bubble
  function hoverArticle(messageId, threadId) {
    const article = findMessageArticle(messageId, threadId);
    if (!article) return null;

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
    target.dispatchEvent(new PointerEvent("pointerover", opts));
    target.dispatchEvent(new PointerEvent("pointerenter", opts));
    target.dispatchEvent(new MouseEvent("mouseover", opts));
    target.dispatchEvent(new MouseEvent("mouseenter", opts));
    target.dispatchEvent(new MouseEvent("mousemove", opts));
    return article;
  }

  // Public API invoked from Swift via evaluateJavaScript
