// DOM lookups and pointer interactions needed by message commands.
  function findMessageArticle(messageId, threadId) {
    if (extractThreadId(location.pathname) !== threadId) return null;
    const log = resolveMessageLogContainer();
    if (!log) return null;
    const articles = Array.from(log.querySelectorAll(META_SELECTORS.article));
    if (messageId.startsWith("fallback_")) {
      const message = scrapeMessages()?.find(message => message.id === messageId);
      const article = message ? articles[message.domIndex] : null;
      return article?.isConnected ? article : null;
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

  let replyGeneration = 0;
  let activeReplyRequestID = null;
  let preparedReply = null;

  function replyBannerButton() {
    const main = document.querySelector(META_SELECTORS.main);
    return Array.from(main?.querySelectorAll(META_SELECTORS.reply_cancel) || [])
      .find(el => !el.closest(META_SELECTORS.log) && el.getBoundingClientRect().width > 0);
  }

  function replyMatches(threadId, messageId, requestID) {
    const button = replyBannerButton();
    return messageId ? !!button && preparedReply?.requestID === requestID &&
      preparedReply.threadID === threadId && preparedReply.messageID === messageId : !button && !preparedReply;
  }

  function clearPreparedReply(requestID, clickBanner = true) {
    if (requestID && activeReplyRequestID !== requestID) return false;
    replyGeneration++;
    activeReplyRequestID = null;
    preparedReply = null;
    if (clickBanner) replyBannerButton()?.click();
    return true;
  }

  async function locateReplyTarget(messageId, threadId, generation, requestID) {
    const deadline = Date.now() + 8000;
    const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
    let direction = "history";
    let edgeSamples = 0;
    let viewportSeen = false;
    while (Date.now() < deadline) {
      if (generation !== replyGeneration || activeReplyRequestID !== requestID || extractThreadId(location.pathname) !== threadId) {
        return {status: "cancelled"};
      }
      const article = findMessageArticle(messageId, threadId);
      if (article) {
        try { article.scrollIntoView({block: "center", behavior: "instant"}); } catch (_) {}
        return {status: "found", article};
      }

      const log = resolveMessageLogContainer();
      const owner = log && messageScrollOwner(log);
      if (!owner) return {status: viewportSeen ? "targetNotFound" : "noViewport"};
      viewportSeen = true;
      const extent = Math.max(0, owner.scrollHeight - owner.clientHeight);
      if (extent <= 1) return {status: "targetNotFound"};
      const reverse = owner.scrollTop < -1 || getComputedStyle(owner).flexDirection === "column-reverse";
      const historyEdge = reverse ? -extent : 0;
      const latestEdge = reverse ? 0 : extent;
      const targetEdge = direction === "history" ? historyEdge : latestEdge;
      const distance = Math.abs(owner.scrollTop - targetEdge);
      if (distance <= 2) {
        edgeSamples++;
        if (edgeSamples >= 2) {
          if (direction === "history") {
            direction = "latest";
            edgeSamples = 0;
            owner.scrollTop = latestEdge;
            await delay(180);
            continue;
          }
          return {status: "targetNotFound"};
        }
        owner.scrollTop = targetEdge;
      } else {
        edgeSamples = 0;
        owner.scrollTop += Math.sign(targetEdge - owner.scrollTop) * Math.min(distance, owner.clientHeight * 0.42);
      }
      await delay(180);
    }
    return generation === replyGeneration && activeReplyRequestID === requestID
      ? {status: "targetNotFound"}
      : {status: "cancelled"};
  }
