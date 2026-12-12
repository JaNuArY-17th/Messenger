// Text, visibility, identity, and WebView presentation helpers.
  function cleanText(str) {
    return (str || "").replace(/\s+/g, " ").trim();
  }

  function normalizeEmoji(str) {
    return (str || "").replace(/\uFE0F/g, "").trim();
  }

  // Extract visible text preserving inline <img alt="❤️"> emojis
  function extractTextWithEmoji(el) {
    if (!el) return "";
    let out = "";
    const walk = (node) => {
      if (node.nodeType === Node.TEXT_NODE) {
        out += node.nodeValue || "";
      } else if (node.nodeType === Node.ELEMENT_NODE) {
        if (node.tagName === "IMG") {
          const alt = node.getAttribute("alt") || "";
          if (alt && /\p{Extended_Pictographic}/u.test(alt)) {
            out += alt;
          }
        } else if (node.tagName === "BR") {
          out += "\n";
        } else {
          for (const child of node.childNodes) walk(child);
        }
      }
    };
    walk(el);
    return out.replace(/[ \t]+\n/g, "\n").replace(/\n[ \t]+/g, "\n").trim();
  }

  function isVisuallyHidden(el) {
    if (!el) return true;
    const style = getComputedStyle(el);
    if (style.display === "none" || style.visibility === "hidden" || style.opacity === "0") {
      return true;
    }
    if (style.clip === "rect(0px, 0px, 0px, 0px)" || style.clipPath === "inset(50%)") {
      return true;
    }
    const r = el.getBoundingClientRect();
    if (r.width <= 1 && r.height <= 1) return true;
    return false;
  }

  function extractThreadId(href) {
    if (!href) return "";
    const m = href.match(/\/(?:e2ee\/)?t\/(\d+)(?=[/?#]|$)/);
    return m ? m[1] : "";
  }

  function parseTitleUnreadCount() {
    const m = (document.title || "").match(/^\((\d+)\)\s*/);
    return m ? parseInt(m[1], 10) : 0;
  }

  function isEmojiLike(str) {
    if (!str) return false;
    return /\p{Extended_Pictographic}/u.test(str);
  }

  const headlessMode = true;
  let ultraLiteMode = true;

  function applyHeadlessClasses(isReady) {
    const root = document.documentElement;
    if (!root) return;
    const ready = typeof isReady === "boolean" ? isReady : lastAuthStatus === "ready";
    if (ready) {
      root.classList.add("mn-headless");
      root.classList.toggle("mn-ultra-lite", ultraLiteMode);
    } else {
      root.classList.remove("mn-headless");
      root.classList.remove("mn-ultra-lite");
    }
  }
