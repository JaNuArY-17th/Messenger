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

  // Scrape logged-in profile from Messenger navigation/banner controls
  function scrapeProfile() {
    const containers = Array.from(document.querySelectorAll('[role="navigation"], [role="banner"], header'));
    const searchRoot = containers.length ? containers : [document];
    const controls = searchRoot.flatMap((root) =>
      Array.from(root.querySelectorAll(META_SELECTORS.button_or_role_button_or_link))
    );

    const findAvatarIn = (el) =>
      el?.querySelector(META_SELECTORS.avatar_images) || null;
    const readAvatarSrc = (node) =>
      node?.currentSrc ||
      node?.getAttribute("src") ||
      node?.getAttribute("href") ||
      node?.getAttribute("xlink:href") ||
      null;
    const readControlLabel = (el) =>
      cleanText(
        (el?.getAttribute("aria-label") || "") + " " +
        (el?.getAttribute("title") || "") + " " +
        (el?.querySelector("svg[aria-label]")?.getAttribute("aria-label") || "")
      );

    let accountControl = controls.find((el) => {
      const label = readControlLabel(el);
      return /account|profile|tài khoản|hồ sơ|trang cá nhân/i.test(label) && Boolean(findAvatarIn(el));
    }) || controls.find((el) => {
      const avatar = findAvatarIn(el);
      return avatar && (avatar.getAttribute("alt") || el.getAttribute("aria-label") || "").trim().length > 0;
    });

    if (!accountControl) {
      accountControl = document.querySelector(
        '[aria-label*="Account" i], [aria-label*="Tài khoản" i], [aria-label*="Trang cá nhân" i], [aria-label*="Hồ sơ" i]'
      );
    }

    const avatar = findAvatarIn(accountControl);
    const avatarURL = readAvatarSrc(avatar);
    const label = readControlLabel(accountControl);
    const imageName = cleanText(avatar?.getAttribute("alt") || "");
    let rawName = (imageName || label)
      .replace(/\s*[-–·]\s*(cài đặt|settings).*$/i, "")
      .replace(/\b(your|account|profile|tài khoản|hồ sơ|trang cá nhân)\b/gi, "")
      .replace(/[,:·]+/g, " ")
      .trim();

    let extractedHandle = null;
    const handleMatch = rawName.match(/@[A-Za-z0-9._-]+/);
    if (handleMatch) {
      extractedHandle = handleMatch[0];
      rawName = rawName.replace(handleMatch[0], "").replace(/\s{2,}/g, " ").trim();
    }
    const name = rawName;

    const usernameFromHref = (href) => {
      if (!href) return null;
      try {
        const url = new URL(href, location.href);
        if (!/(^|\.)facebook\.com$/i.test(url.hostname)) return null;
        const id = url.searchParams.get("id");
        if (id && /^\d+$/.test(id)) return id;
        const parts = url.pathname.split("/").filter(Boolean);
        const reserved = /^(profile\.php|settings|help|messages|groups|watch|marketplace|events|friends|photo\.php|people)$/i;
        const candidate = parts[0];
        return candidate && !reserved.test(candidate) && !/^\d+$/.test(candidate) ? candidate : null;
      } catch (_) {
        return null;
      }
    };

    let username = null;
    const usernameNode = accountControl?.querySelector('[data-username], [data-user-id], a[href*="facebook.com/"]');
    if (usernameNode) {
      const explicit = usernameNode.getAttribute("data-username") || usernameNode.getAttribute("data-user-id");
      username = explicit || usernameFromHref(usernameNode.getAttribute("href"));
    }
    if (!username) {
      const profileLink = searchRoot
        .flatMap((root) => Array.from(root.querySelectorAll('a[href*="facebook.com/"]')))
        .map((link) => usernameFromHref(link.getAttribute("href")))
        .find(Boolean);
      username = profileLink || null;
    }
    if (!username) {
      const explicit = accountControl?.getAttribute("data-username") || accountControl?.getAttribute("data-user-id");
      username = explicit || extractedHandle || null;
    }

    let nickname = accountControl?.getAttribute("data-other-name") || accountControl?.getAttribute("data-nickname") || null;
    const nicknameLabel = searchRoot
      .flatMap((root) => Array.from(root.querySelectorAll("[data-other-name], [data-nickname], [aria-label], [title]")))
      .find((el) => /other name|nickname|tên khác|biệt danh/i.test(
        cleanText((el.getAttribute("aria-label") || "") + " " + (el.getAttribute("title") || ""))
      ) || el.hasAttribute("data-other-name") || el.hasAttribute("data-nickname"));
    if (!nickname && nicknameLabel) {
      nickname = cleanText(nicknameLabel.getAttribute("data-other-name") || nicknameLabel.getAttribute("data-nickname") || nicknameLabel.getAttribute("data-value") || nicknameLabel.textContent || "");
      nickname = nickname.replace(/^(?:other name|nickname|tên khác|biệt danh)\s*[:：-]?\s*/i, "").trim();
      if (!nickname || /^(?:other name|nickname|tên khác|biệt danh)$/i.test(nickname)) nickname = null;
    }

    if (!name && !avatarURL && !username && !nickname) return null;
    return { name, avatarURL, username, nickname };
  }

  function threadScrollOwner() {
    const grid = document.querySelector(META_SELECTORS.navigation_grid);
    const nav = grid?.closest(META_SELECTORS.navigation);
    for (let node = grid?.querySelector(META_SELECTORS.row) || grid; node && nav?.contains(node); node = node.parentElement) {
      if (node.clientHeight && node.scrollHeight > node.clientHeight + 1 &&
          /^(auto|scroll|overlay)$/.test(getComputedStyle(node).overflowY)) return node;
    }
    return null;
  }
