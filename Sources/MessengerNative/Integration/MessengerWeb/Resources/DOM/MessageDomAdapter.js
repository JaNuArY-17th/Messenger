// DOM reads for active conversation, messages, and history scroll ownership.
  function scrapeActiveHeader() {
    const main = document.querySelector(META_SELECTORS.main);
    if (!main) return null;

    const href = location.pathname || "";
    const threadId = extractThreadId(href);
    if (!threadId) return null;

    const heading =
      main.querySelector(META_SELECTORS.h2) ||
      main.querySelector(META_SELECTORS.heading_2);
    let title =
      cleanText(extractTextWithEmoji(heading)) ||
      cleanText((document.title || "").replace(/\s*\|\s*Messenger.*$/i, "").replace(/^\(\d+\)\s*/, "")) ||
      "";
    title = title.replace(/^(?:Cuộc trò chuyện với|Conversation with)\s+/i, "").trim();

    if (!title || /^(Messenger|Conversation|Chats?|Đoạn chat)$/i.test(title)) {
      const activeSpan = document.querySelector(META_SELECTORS.navigation_grid_2);
      const activeTitle = cleanText(extractTextWithEmoji(activeSpan));
      if (activeTitle) {
        title = activeTitle;
      }
    }
    if (!title) {
      title = "Conversation";
    }

    let avatarURL = null;
    const headerImg = main.querySelector(META_SELECTORS.img);
    if (headerImg) {
      avatarURL = headerImg.getAttribute("src") || null;
    }

    return {
      threadId,
      href,
      title,
      subtitle: href.includes("/e2ee/") ? "End-to-end encrypted" : "",
      avatarURL,
      isGroup: /cuộc trò chuyện có tiêu đề|conversation titled|group chat/i.test(title),
      isE2EE: href.includes("/e2ee/")
    };
  }

  // Fixed Message Scraper based on live DOM audit:
  // - Uses [role="article"] (Messenger uses <div role="article">, NOT <article>)
  // - Uses stable data-message-id from [data-scope="messages_table"][data-message-id]
  // - Reads date breaks from article.previousElementSibling?.querySelector(META_SELECTORS.element_data_scope_date_break)
  // - Filters out sr-only div[dir="auto"], h4 reply headers, quoted reply blocks, and toolbars
  // - Extracts reactions cleanly via img[alt] and aria-label count
  let articleCache = new WeakMap();
  let cacheThread = "";
  let cacheWidth = 0;
  function invalidateArticle(target) {
    const article = target?.closest?.(META_SELECTORS.article);
    if (article) articleCache.delete(article);
    else articleCache = new WeakMap();
  }

  function resolveMessageLogContainer() {
    const log = document.querySelector(META_SELECTORS.main_log);
    if (log && log.querySelector(META_SELECTORS.article)) {
      return log;
    }
    const grid = document.querySelector(META_SELECTORS.main_grid);
    if (grid && grid.querySelector(META_SELECTORS.article)) {
      return grid;
    }
    return log;
  }

  function scrapeMessages(refresh = false) {
    const log = resolveMessageLogContainer();
    if (!log) return null;

    const logRect = log.getBoundingClientRect();
    if (refresh || cacheThread !== location.pathname || cacheWidth !== logRect.width) {
      articleCache = new WeakMap();
      cacheThread = location.pathname;
      cacheWidth = logRect.width;
    }
    const articles = Array.from(log.querySelectorAll(META_SELECTORS.article));
    const messages = [];

    const fallbackMessageIdCounts = new Map();
    const fallbackMessagePositions = new Map();
    for (let i = 0; i < articles.length; i++) {
      const article = articles[i];
      const cached = articleCache.get(article);
      if (cached && cached.domIndex === i && cached.previous === article.previousElementSibling &&
          performance.now() - cached.time < 1500) {
        messages.push(cached.message);
        continue;
      }
      if (isVisuallyHidden(article)) continue;
      if (article.parentElement?.closest(META_SELECTORS.article)) continue;
      const articleRect = article.getBoundingClientRect();
      const msgTable =
        article.querySelector(META_SELECTORS.element_data_scope_messages_table) ||
        article.querySelector(META_SELECTORS.element_data_scope_messages_table_2) ||
        article;

      const stableMessageId = msgTable.getAttribute("data-message-id") || article.getAttribute("data-message-id") || "";

      // Date divider sibling inside the same MWMessageRow
      let sectionTimestamp = null;
      const prevSib = article.previousElementSibling;
      if (prevSib) {
        const dateBreak = prevSib.querySelector(META_SELECTORS.element_data_scope_date_break);
        if (dateBreak) {
          const dt = cleanText(dateBreak.textContent);
          if (dt) sectionTimestamp = dt;
        }
      }

      // Accessible summary label
      const labelled = article.querySelector(META_SELECTORS.element) || article;
      const ariaLabel = labelled.getAttribute("aria-label") || "";

      // Reply header & quoted message extraction
      const h4 = msgTable.querySelector(META_SELECTORS.h4);
      const h4Text = cleanText(extractTextWithEmoji(h4));
      const replyQuoteBtn = msgTable.querySelector(
        META_SELECTORS.button_button_button
      );
      let replyTo = null;
      if (replyQuoteBtn) {
        const qText = extractTextWithEmoji(replyQuoteBtn);
        if (qText) {
          const replySnippet = qText
            .replace(/^(?:tin nhắn gốc|original message)\s*[:：]\s*/i, "")
            .trim();
          replyTo = {
            senderName: h4Text || "Replied message",
            snippet: replySnippet || qText
          };
        }
      }

      // Sender name (only when h4 is visible and not a reply header, so 1-on-1 sr-only h4 is omitted)
      let senderName = "";
      if (h4 && h4Text && !isVisuallyHidden(h4) && !/(đã trả lời|replied to)/i.test(h4Text)) {
        senderName = h4Text;
      }

      // Visible message text blocks (strictly excluding sr-only, h4, replyQuoteBtn, toolbar, reaction pills)
      const textBlocks = Array.from(msgTable.querySelectorAll(META_SELECTORS.div_dir_auto)).filter((el) => {
        if (el.closest(META_SELECTORS.h4)) return false;
        if (replyQuoteBtn && replyQuoteBtn.contains(el)) return false;
        if (el.closest(META_SELECTORS.toolbar)) return false;
        if (el.closest(META_SELECTORS.reaction_buttons)) return false;
        if (el.querySelector(META_SELECTORS.div_dir_auto)) return false; // leaf-most div[dir="auto"] only
        if (isVisuallyHidden(el)) return false;
        const txt = extractTextWithEmoji(el);
        return txt.length > 0;
      });

      let deliveryStatus = null;
      const contentLines = [];
      for (const el of textBlocks) {
        const t = extractTextWithEmoji(el);
        if (/^(Đã gửi|Đã nhận|Đã xem|Đang gửi|Sent|Delivered|Seen|Sending)(\s+.+)?$/i.test(t) && t.length < 32) {
          deliveryStatus = t;
          continue;
        }
        if (!contentLines.includes(t)) {
          contentLines.push(t);
        }
      }
      // Also check trailing span[dir="auto"] delivery status outside div[dir="auto"]
      if (!deliveryStatus) {
        const statusSpans = Array.from(article.querySelectorAll(META_SELECTORS.span_dir_auto));
        for (let s = statusSpans.length - 1; s >= 0; s--) {
          const st = cleanText(statusSpans[s].textContent);
          if (/^(Đã gửi|Đã nhận|Đã xem|Đang gửi|Sent|Delivered|Seen|Sending)(\s+.+)?$/i.test(st) && st.length < 32) {
            deliveryStatus = st;
            break;
          }
        }
      }

      const mainText = contentLines.join("\n");

      // Attachments (images, stickers, links) + sender & seen-by avatars
      const attachments = [];
      const seenUrls = new Set();
      const row = article.closest(META_SELECTORS.message_row);
      const scope = row?.querySelectorAll(META_SELECTORS.article).length === 1 ? row : article;
      const avatar = Array.from(scope.querySelectorAll(META_SELECTORS.avatar_images)).find(img => {
        const rect = img.getBoundingClientRect();
        return rect.width >= 23 && rect.width <= 48 && rect.height <= 48 &&
          rect.left >= logRect.left - 2 && rect.left < logRect.left + 42 &&
          !replyQuoteBtn?.contains(img) && !img.closest(META_SELECTORS.toolbar) &&
          !img.closest(META_SELECTORS.seen_by_label) && !img.closest(META_SELECTORS.reaction_buttons) &&
          !isEmojiLike(img.getAttribute("alt") || "");
      });
      const profile = avatar?.closest(META_SELECTORS.participant_link);
      const senderID = profile?.getAttribute("data-user-id") ||
        profile?.getAttribute("href")?.match(/(?:facebook\.com\/|^\/|[?&]id=)(\d+)(?:[/?&#]|$)/)?.[1] || null;
      const senderAvatarURL = avatar?.currentSrc || avatar?.getAttribute("src") ||
        avatar?.getAttribute("href") || avatar?.getAttribute("xlink:href") || null;
      const seenByAvatars = [];
      const seenBySet = new Set();

      const imgs = msgTable.querySelectorAll(META_SELECTORS.img);
      for (const img of imgs) {
        if (img === avatar || img.closest(META_SELECTORS.toolbar)) continue;
        if (img.closest(META_SELECTORS.reaction_buttons)) continue;
        if (replyQuoteBtn && replyQuoteBtn.contains(img)) continue;
        const src = img.getAttribute("src") || "";
        const alt = img.getAttribute("alt") || "";
        if (!src) continue;

        const rect = img.getBoundingClientRect();
        const w = parseInt(img.getAttribute("width") || "0", 10) || rect.width || img.naturalWidth || img.width || 0;
        const h = parseInt(img.getAttribute("height") || "0", 10) || rect.height || img.naturalHeight || img.height || 0;

        // Skip tiny inline emoji inside text bubble (already extracted via extractTextWithEmoji)
        if (img.closest(META_SELECTORS.div_dir_auto) && w <= 24) continue;

        // Identify seen-by receipt avatars
        const imgAria = img.getAttribute("aria-label") || "";
        const isSeenReceipt =
          (w > 0 && w <= 22) ||
          /đã xem|seen/i.test(alt) ||
          /đã xem|seen/i.test(imgAria) ||
          !!img.closest(META_SELECTORS.seen_by_label);
        if (isSeenReceipt) {
          if (!isEmojiLike(alt) && !seenBySet.has(src)) {
            seenBySet.add(src);
            seenByAvatars.push(src);
          }
          continue;
        }

        if (seenUrls.has(src)) continue;

        // Real photo attachments
        const isExplicitPhoto = !!img.closest(
          META_SELECTORS.button_button_button_button
        );
        const isLargePhotoBtn = w >= 48 && h >= 48 && !!img.closest(META_SELECTORS.button);
        if (isExplicitPhoto || isLargePhotoBtn) {
          seenUrls.add(src);
          attachments.push({
            id: "img_" + i + "_" + attachments.length,
            kind: "image",
            aspectRatio: w > 0 && h > 0 ? w / h : null,
            url: src,
            title: alt || null
          });
          continue;
        }

        // Stickers / big standalone emojis
        if ((isEmojiLike(alt) && !img.closest(META_SELECTORS.div_dir_auto)) || (w >= 48 && h >= 48)) {
          seenUrls.add(src);
          attachments.push({
            id: "img_" + i + "_" + attachments.length,
            kind: "sticker",
            aspectRatio: w > 0 && h > 0 ? w / h : null,
            url: src,
            title: alt || null
          });
        }
      }

      const links = msgTable.querySelectorAll(META_SELECTORS.a_href_http);
      for (const link of links) {
        const href = link.getAttribute("href") || "";
        if (!href || href.includes("/help/messenger-app/") || seenUrls.has(href)) continue;
        seenUrls.add(href);
        attachments.push({
          id: "lnk_" + i + "_" + attachments.length,
          kind: "link",
          url: href,
          title: cleanText(extractTextWithEmoji(link)) || href
        });
      }

      // Outgoing vs Incoming detection: measure specifically on the bubble/media element
      let isOutgoing = false;
      const measureEl =
        textBlocks[textBlocks.length - 1] ||
        msgTable.querySelector(META_SELECTORS.button_image) ||
        msgTable.querySelector(META_SELECTORS.a_href_http) ||
        msgTable.querySelector(META_SELECTORS.img_3);
      if (logRect.width > 120 && measureEl) {
        const r = measureEl.getBoundingClientRect();
        if (r.width > 0) {
          const distLeft = r.left - logRect.left;
          const distRight = logRect.right - r.right;
          if (distRight < distLeft && (r.right - logRect.left) / logRect.width > 0.65) {
            isOutgoing = true;
          }
        }
      }
      if (!isOutgoing && /^(Lúc .+?,\s*)?(Bạn|You)\s*[:]/i.test(ariaLabel)) {
        isOutgoing = true;
      }
      if (!isOutgoing && /^(You sent|Bạn đã gửi|Bạn đã trả lời)/i.test(h4Text)) {
        isOutgoing = true;
      }
      if (!isOutgoing && !senderName && replyTo) {
        senderName = h4Text.match(/^(.+?)\s+(?:đã trả lời|replied to)\s/i)?.[1] || "";
      }
      if (!senderName) {
        senderName = isOutgoing ? "You" : "";
      }

      // Reactions extraction (scoped to article, parsing img[alt] and aria-label count)
      const reactionsMap = new Map();
      const reactionBtns = article.querySelectorAll(
        META_SELECTORS.reaction_count_buttons
      );
      for (const btn of reactionBtns) {
        if (btn.closest(META_SELECTORS.toolbar)) continue;
        const label = btn.getAttribute("aria-label") || "";
        const countMatch = label.match(/^(\d+)\s+/);
        const count = countMatch ? parseInt(countMatch[1], 10) : 1;
        const emojiImgs = btn.querySelectorAll(META_SELECTORS.img_2);
        if (emojiImgs.length > 0) {
          for (const eImg of emojiImgs) {
            const alt = cleanText(eImg.getAttribute("alt"));
            if (isEmojiLike(alt)) {
              reactionsMap.set(alt, Math.max(reactionsMap.get(alt) || 0, count));
            }
          }
        } else {
          const emojis = (label + " " + cleanText(btn.textContent)).match(/\p{Extended_Pictographic}/gu) || [];
          for (const em of emojis) {
            reactionsMap.set(em, Math.max(reactionsMap.get(em) || 0, count));
          }
        }
      }
      const reactions = Array.from(reactionsMap.entries()).map(([emoji, count]) => ({
        emoji,
        count
      }));

      // Short timestamp from aria-label
      let timestampText = "";
      const timeMatch = ariaLabel.match(/(\d{1,2}:\d{2}(?:\s*[AP]M)?)/i);
      if (timeMatch) timestampText = timeMatch[1];

      if (!mainText && attachments.length === 0 && reactions.length === 0) {
        continue;
      }

      const fallbackMessageKey = JSON.stringify([
        isOutgoing,
        senderName,
        mainText,
        timestampText,
        sectionTimestamp,
        attachments.map((attachment) => [attachment.kind, attachment.url])
      ]);
      let fallbackOccurrence;
      const identity = window.__MessengerMessageIdentity;
      if (identity && typeof identity.fallbackOccurrenceForRect === "function") {
        fallbackOccurrence = identity.fallbackOccurrenceForRect(
          fallbackMessagePositions,
          fallbackMessageKey,
          articleRect
        );
      } else {
        fallbackOccurrence = fallbackMessageIdCounts.get(fallbackMessageKey) || 0;
        fallbackMessageIdCounts.set(fallbackMessageKey, fallbackOccurrence + 1);
      }
      const id = stableMessageId || `fallback_${fallbackMessageKey}_${fallbackOccurrence}`;
      messages.push({
        id,
        domIndex: i,
        senderName,
        senderID: isOutgoing ? null : senderID,
        senderAvatarURL: isOutgoing ? null : senderAvatarURL,
        isOutgoing,
        text: mainText,
        timestampText,
        sectionTimestamp,
        attachments,
        reactions,
        replyTo,
        deliveryStatus,
        seenByAvatars,
        isOptimistic: false
      });
      if (stableMessageId) articleCache.set(article, {
        domIndex: i, previous: article.previousElementSibling, time: performance.now(), message: messages.at(-1)
      });
    }

    return messages;
  }

  function messageScrollOwner(log) {
    const main = log.closest(META_SELECTORS.main);
    let fallback = null;
    for (let el = log.querySelector(META_SELECTORS.article)?.parentElement || log;
         el && main?.contains(el); el = el.parentElement) {
      if (el.clientHeight < 1 || !/^(auto|scroll|overlay)$/.test(getComputedStyle(el).overflowY)) continue;
      if (el.scrollHeight - el.clientHeight > 1) return el;
      fallback ??= el;
    }
    return fallback;
  }
