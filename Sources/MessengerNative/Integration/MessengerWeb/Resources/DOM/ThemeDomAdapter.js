// DOM extraction of chat theme colors and assets.
  function parseCssColorToHex(str) {
    if (!str || str === "none" || str === "transparent") return null;
    const m = str.match(/rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)(?:\s*,\s*([\d.]+))?\s*\)/i);
    if (!m) return null;
    const r = Math.min(255, Math.max(0, Number(m[1])));
    const g = Math.min(255, Math.max(0, Number(m[2])));
    const b = Math.min(255, Math.max(0, Number(m[3])));
    const a = m[4] !== undefined ? Number(m[4]) : 1;
    if (a <= 0.01) return null;
    const toHex = (n) => n.toString(16).padStart(2, "0");
    if (a < 0.99) {
      return "#" + toHex(r) + toHex(g) + toHex(b) + toHex(Math.round(a * 255));
    }
    return "#" + toHex(r) + toHex(g) + toHex(b);
  }

  function extractGradientHexes(bgImage) {
    if (!bgImage || !bgImage.includes("gradient")) return [];
    const matches = bgImage.match(/rgba?\([^)]+\)/gi) || [];
    const hexes = [];
    for (const c of matches) {
      const hex = parseCssColorToHex(c);
      if (hex) hexes.push(hex);
    }
    return hexes;
  }

  function extractBgUrl(bgImage) {
    if (!bgImage || !bgImage.includes("url(")) return null;
    const m = bgImage.match(/url\(["']?([^"')]+)["']?\)/i);
    return m ? m[1] : null;
  }

  function scrapeChatTheme(main) {
    try {
      let backgroundColorHex = null;
      let backgroundGradientHexes = [];
      let backgroundImageURL = null;
      let outgoingBubbleHexes = [];
      let outgoingTextHex = null;
      let incomingBubbleHex = null;
      let incomingTextHex = null;
      let accentHex = null;
      let quickReactionEmoji = null;

      const mainRect = main.getBoundingClientRect();

      // 1. Background wallpaper image or CSS gradient/color
      const bgImgs = main.querySelectorAll(META_SELECTORS.img);
      for (const img of bgImgs) {
        if (img.closest(META_SELECTORS.log)) continue;
        const r = img.getBoundingClientRect();
        if (r.width >= mainRect.width * 0.55 && r.height >= mainRect.height * 0.45) {
          backgroundImageURL = img.getAttribute("src") || null;
          if (backgroundImageURL) break;
        }
      }

      const log = main.querySelector(META_SELECTORS.log);
      let cur = log;
      // Only inspect the active thread's own surface. Ancestors above `main`
      // carry Messenger's app-wide blue/purple ambient background, not a chat theme.
      while (cur && cur !== main) {
        const cs = getComputedStyle(cur);
        if (!backgroundImageURL) {
          const url = extractBgUrl(cs.backgroundImage);
          if (url) backgroundImageURL = url;
        }
        if (backgroundGradientHexes.length === 0) {
          const grads = extractGradientHexes(cs.backgroundImage);
          if (grads.length >= 2) backgroundGradientHexes = grads;
        }
        if (!backgroundColorHex) {
          const hex = parseCssColorToHex(cs.backgroundColor);
          if (hex) backgroundColorHex = hex;
        }
        cur = cur.parentElement;
      }

      // 2. Outgoing & incoming bubble colors
      if (log) {
        const logRect = log.getBoundingClientRect();
        const articles = Array.from(log.querySelectorAll(META_SELECTORS.article)).slice(-16).reverse();
        for (const art of articles) {
          const dirNode = art.querySelector(META_SELECTORS.div_dir_auto);
          if (!dirNode) continue;
          let bubbleEl = dirNode;
          let foundBg = null;
          let foundGrads = [];
          for (let depth = 0; depth < 5 && bubbleEl && bubbleEl !== art; depth++) {
            const cs = getComputedStyle(bubbleEl);
            const grads = extractGradientHexes(cs.backgroundImage);
            const bgHex = parseCssColorToHex(cs.backgroundColor);
            if (grads.length >= 2 || bgHex) {
              foundGrads = grads;
              foundBg = bgHex;
              break;
            }
            bubbleEl = bubbleEl.parentElement;
          }
          if (!foundBg && foundGrads.length === 0) continue;

          const bRect = bubbleEl.getBoundingClientRect();
          const isOutgoing = (bRect.left + bRect.width / 2) > (logRect.left + logRect.width * 0.52);
          const txtHex = parseCssColorToHex(getComputedStyle(dirNode).color);

          if (isOutgoing && outgoingBubbleHexes.length === 0) {
            outgoingBubbleHexes = foundGrads.length >= 2 ? foundGrads : (foundBg ? [foundBg] : []);
            outgoingTextHex = txtHex;
          } else if (!isOutgoing && !incomingBubbleHex) {
            incomingBubbleHex = foundBg || (foundGrads.length > 0 ? foundGrads[0] : null);
            incomingTextHex = txtHex;
          }
          if (outgoingBubbleHexes.length > 0 && incomingBubbleHex) break;
        }
      }

      // 3. Accent color from header action icons
      const headerSvgs = main.querySelectorAll(META_SELECTORS.header_icon_buttons);
      for (const svg of headerSvgs) {
        const r = svg.getBoundingClientRect();
        if (r.top < mainRect.top + 80 && r.width >= 14 && r.width <= 30) {
          const cs = getComputedStyle(svg);
          const hex = parseCssColorToHex(cs.color) || parseCssColorToHex(cs.fill);
          if (hex && hex.toLowerCase() !== "#ffffff" && hex.toLowerCase() !== "#e4e6eb") {
            accentHex = hex;
            break;
          }
        }
      }

      // 4. Quick reaction emoji in composer
      const composerButtons = Array.from(main.querySelectorAll(META_SELECTORS.composer_buttons)).filter((b) => {
        const r = b.getBoundingClientRect();
        return r.top > mainRect.bottom - 90 && r.left > mainRect.right - 90 && r.width > 0;
      });
      if (composerButtons.length > 0) {
        const lastBtn = composerButtons[composerButtons.length - 1];
        const emojiImg = lastBtn.querySelector(META_SELECTORS.img_2);
        if (emojiImg && emojiImg.getAttribute("alt")) {
          quickReactionEmoji = emojiImg.getAttribute("alt").trim();
        } else {
          const txt = cleanText(lastBtn.textContent);
          if (txt && txt.length <= 4) quickReactionEmoji = txt;
        }
      }

      if (!backgroundColorHex && backgroundGradientHexes.length === 0 && !backgroundImageURL && outgoingBubbleHexes.length === 0 && !accentHex && !quickReactionEmoji) {
        return null;
      }

      return {
        backgroundColorHex,
        backgroundGradientHexes,
        backgroundImageURL,
        outgoingBubbleHexes,
        outgoingTextHex,
        incomingBubbleHex,
        incomingTextHex,
        accentHex,
        quickReactionEmoji
      };
    } catch (_) {
      return null;
    }
  }
