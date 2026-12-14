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
  function hoverArticle(messageId, threadId, options = {}) {
    const article = findMessageArticle(messageId, threadId);
    if (!article) return null;

    if (options.scroll !== false) {
      try {
        article.scrollIntoView({ block: "center", behavior: "instant" });
      } catch (_) {}
    }

    const target =
      article.querySelector(META_SELECTORS.element_data_scope_messages_table_dir_auto) ||
      article.querySelector(META_SELECTORS.element_data_scope_messages_table_2) ||
      article;
    const rect = target.getBoundingClientRect();
    const opts = {
      pointerType: "mouse",
      pointerId: 1,
      isPrimary: true,
      view: window,
      composed: true,
      bubbles: true,
      cancelable: true,
      clientX: rect.left + rect.width / 2,
      clientY: rect.top + rect.height / 2
    };
    const gridcell = article.closest("[role=\"gridcell\"]");
    const row = article.closest("[role=\"row\"]");
    const hoverTargets = [target, article, gridcell, row].filter((el, idx, arr) => el && arr.indexOf(el) === idx);
    for (const el of hoverTargets) {
      el.dispatchEvent(new PointerEvent("pointerover", opts));
      el.dispatchEvent(new PointerEvent("pointerenter", {...opts, bubbles: false}));
      el.dispatchEvent(new PointerEvent("pointermove", opts));
      el.dispatchEvent(new MouseEvent("mouseover", opts));
      el.dispatchEvent(new MouseEvent("mouseenter", {...opts, bubbles: false}));
      el.dispatchEvent(new MouseEvent("mousemove", opts));
    }
    return article;
  }

  // Only expand through wrappers that belong to this one message.
  function resolveReplyControl(article, diagnostics) {
    const viewport = resolveMessageLogContainer();
    const scopes = new Set([article]);
    for (let parent = article.parentElement; parent && parent !== viewport; parent = parent.parentElement) {
      if (parent.matches(META_SELECTORS.main) || parent.querySelectorAll(META_SELECTORS.article).length !== 1) break;
      scopes.add(parent);
    }
    const references = (node, attr) => (node.getAttribute(attr) || "").split(/\s+/)
      .filter(Boolean).map(id => document.getElementById(id)).filter(Boolean);
    for (const node of [...scopes]) {
      for (const attr of ["aria-owns", "aria-controls"]) {
        for (const bar of references(node, attr)) {
          if (bar.matches(META_SELECTORS.toolbar) && !bar.closest(META_SELECTORS.article) &&
              !bar.closest('[role="row"]') && !bar.querySelector(META_SELECTORS.article)) scopes.add(bar);
        }
      }
    }
    const seen = new Set();
    for (const scope of scopes) {
      if (scope.matches(META_SELECTORS.toolbar) || scope.querySelector(META_SELECTORS.toolbar)) diagnostics.toolbar = true;
      for (const button of scope.querySelectorAll('button, [role="button"], [tabindex][aria-label]')) {
        if (seen.has(button) || button.closest('a[href]')) continue;
        const row = button.closest('[role="row"]');
        if (row && !row.contains(article)) continue;
        seen.add(button);
        const owner = button.closest(META_SELECTORS.article);
        if (owner && owner !== article) continue;
        const labels = [];
        for (const node of [button, ...button.querySelectorAll('[aria-label], [aria-labelledby], [title], svg title')]) {
          labels.push(node.getAttribute("aria-label"), node.getAttribute("title"),
            ...references(node, "aria-labelledby").map(ref => ref.textContent));
          if (node.localName === "title") labels.push(node.textContent);
        }
        if (!labels.some(Boolean)) labels.push(button.textContent);
        if (!labels.some(label => label && /^(?:reply|trả lời|phản hồi)(?:\s+(?:to message|to this message|tin nhắn|tin nhắn này|this message))?$/iu.test(cleanText(label)))) continue;
        if (button.matches(':disabled') || button.closest('[aria-disabled="true"], [inert], [data-inert-contents="true"]')) {
          diagnostics.blocked = true;
          continue;
        }
        return button;
      }
    }
    return null;
  }

  let replyGeneration = 0;
  let activeReplyRequestID = null;
  let preparedReply = null;

  function replyBannerButton() {
    const main = document.querySelector(META_SELECTORS.main);
    if (!main) return undefined;
    const exact = Array.from(main.querySelectorAll(META_SELECTORS.reply_cancel))
      .find(el => !el.closest(META_SELECTORS.log) && el.getBoundingClientRect().width > 0);
    if (exact) return exact;

    const closeCandidates = Array.from(main.querySelectorAll('button[aria-label], [role="button"][aria-label]'));
    return closeCandidates.find(el => {
      if (el.closest(META_SELECTORS.log) || el.closest(META_SELECTORS.dialog)) return false;
      if (el.getBoundingClientRect().width <= 0) return false;
      const label = cleanText(el.getAttribute("aria-label") || "");
      if (!/^(close|đóng)\b/i.test(label)) return false;
      let container = el.parentElement;
      for (let depth = 0; depth < 3 && container && container !== main; depth++, container = container.parentElement) {
        if (container.querySelector(META_SELECTORS.log)) break;
        if (/đang trả lời|replying to/i.test(cleanText(container.textContent))) {
          return true;
        }
      }
      return false;
    });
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
