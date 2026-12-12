// DOM reads and inbox state controls for thread rows.
  // Fixed Thread Scraper based on live DOM audit:
  // - Preserves inline emoji <img alt> in titles & snippets
  // - Skips empty "·" spans and trailing follow-up nudge badges
  // - Strictly picks >=40px avatar image (never 16x16 emoji or seen-by icon)
  // - Detects muted & unread indicators cleanly
  function scrapeThreads() {
    const grid = document.querySelector(META_SELECTORS.navigation_grid);
    if (!grid) return null;

    const links = grid.querySelectorAll(META_SELECTORS.row);
    const items = [];
    const seen = new Set();

    for (const a of links) {
      const href = a.getAttribute("href") || "";
      const id = extractThreadId(href);
      if (!id || seen.has(id)) continue;
      seen.add(id);

      const isE2EE = href.includes("/e2ee/");
      const isActive = a.getAttribute("aria-current") === "page";

      // Avatar: strictly >= 40px or alt="" outside span[dir="auto"]
      let avatarURL = null;
      const imgs = a.querySelectorAll(META_SELECTORS.img);
      for (const img of imgs) {
        if (img.closest(META_SELECTORS.span_dir_auto)) continue;
        const src = img.getAttribute("src") || "";
        if (!src || src.startsWith("data:image/svg")) continue;
        const alt = img.getAttribute("alt") || "";
        if (/đã xem|seen/i.test(alt)) continue;
        const w = img.naturalWidth || img.width || parseInt(img.getAttribute("width") || "0", 10);
        const h = img.naturalHeight || img.height || parseInt(img.getAttribute("height") || "0", 10);
        if (w >= 40 || h >= 40 || (alt === "" && !avatarURL)) {
          avatarURL = src;
          if (w >= 40 || h >= 40) break;
        }
      }

      // Timestamp strictly via <abbr>
      const abbr = a.querySelector(META_SELECTORS.abbr);
      const timestampText = cleanText(abbr ? abbr.textContent : "");

      // Title & snippet: take top-level span[dir="auto"] excluding abbr & empty separators
      const rawSpans = Array.from(a.querySelectorAll(META_SELECTORS.span_dir_auto)).filter((el) => {
        if (el.closest(META_SELECTORS.abbr)) return false;
        if (el.querySelector(META_SELECTORS.abbr)) return false;
        if (el.getAttribute("aria-hidden") === "true") return false;
        // Skip nested child span[dir="auto"] if parent span[dir="auto"] is already in list
        if (el.parentElement && el.parentElement.closest(META_SELECTORS.span_dir_auto)) return false;
        const txt = extractTextWithEmoji(el);
        return txt.length > 0 && txt !== "·";
      });

      const title = rawSpans[0] ? extractTextWithEmoji(rawSpans[0]) : "Conversation";
      // Only take rawSpans[1] as snippet so trailing nudge badges ("Trả lời?", "Follow up?") never pollute snippet
      const snippet = rawSpans[1] ? extractTextWithEmoji(rawSpans[1]) : "";

      // Unread detection (locale- & hash-independent)
      let isUnread = false;
      if (rawSpans[0]) {
        const weight = parseInt(getComputedStyle(rawSpans[0]).fontWeight || "400", 10);
        if (weight >= 600) isUnread = true;
      }
      if (!isUnread) {
        const unreadDot = a.querySelector(
          META_SELECTORS.unread_indicator
        );
        if (unreadDot) isUnread = true;
      }

      // Muted detection
      const mutedSvg = a.querySelector(
        META_SELECTORS.svg
      );
      const isMuted = !!mutedSvg;

      items.push({
        id,
        href,
        title,
        snippet,
        timestampText,
        avatarURL,
        isUnread,
        isActive,
        isE2EE,
        isMuted
      });
    }

    return items;
  }

  // Scrape remote search portal ([role="listbox"] [role="option"]) when user searches
  function scrapeProfile() {
    const nav = document.querySelector(META_SELECTORS.navigation);
    if (!nav) return null;
    const controls = Array.from(nav.querySelectorAll(META_SELECTORS.button_or_role_button_or_link));
    const accountControl = controls.find((el) => {
      const label = cleanText((el.getAttribute("aria-label") || "") + " " + (el.getAttribute("title") || ""));
      return /account|profile|tài khoản|hồ sơ/i.test(label);
    });
    const avatar = accountControl?.querySelector(META_SELECTORS.img) || null;
    const label = cleanText(
      (accountControl?.getAttribute("aria-label") || "") + " " +
      (accountControl?.getAttribute("title") || "")
    );
    const imageName = cleanText(avatar?.getAttribute("alt") || "");
    const name = (imageName || label)
      .replace(/\b(your|account|profile|tài khoản|hồ sơ)\b/gi, "")
      .replace(/[,:·]+/g, " ")
      .trim();
    if (!name && !avatar) return null;
    return { name, avatarURL: avatar?.getAttribute("src") || null };
  }
