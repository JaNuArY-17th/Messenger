(function () {
  if (window.__MessengerBridgeInstalled) return;
  window.__MessengerBridgeInstalled = true;

  const HANDLER = () =>
    window.webkit &&
    window.webkit.messageHandlers &&
    window.webkit.messageHandlers.messengerBridge;

  function post(payload) {
    try {
      const h = HANDLER();
      if (h) h.postMessage(payload);
    } catch (_) {}
  }

  // State fingerprints to eliminate redundant IPC
  let lastAuthKey = "";
  let lastAuthStatus = "";
  let lastThreadsKey = "";
  let lastSearchKey = "";
  let lastMessagesKey = "";
  let lastHeaderKey = "";
  let lastTypingState = false;
  let lastMetricsAt = 0;

  const SEND_BUTTON_LABEL_RE = /^(gửi|send|nhấn để gửi|press enter to send)$/i;
  let sendQueue = [];
  let isSendingText = false;

  function findComposerRegion(box) {
    if (box) {
      const closest = box.closest('[role="region"]');
      if (closest) return closest;
    }
    const regions = document.querySelectorAll('[role="main"] [role="region"]');
    return regions[regions.length - 1] || null;
  }

  function findEnabledSendButton(composer) {
    if (!composer) return null;
    const sendCandidates = composer.querySelectorAll('[role="button"], button');
    for (const btn of sendCandidates) {
      const label = cleanText(btn.getAttribute("aria-label") || btn.textContent || "");
      const isDisabled =
        btn.disabled ||
        btn.getAttribute("aria-disabled") === "true";
      if (!isDisabled && SEND_BUTTON_LABEL_RE.test(label)) {
        return btn;
      }
    }
    return null;
  }

  function dispatchEnterToElement(el) {
    if (!el) return;
    const enterInit = {
      key: "Enter",
      code: "Enter",
      keyCode: 13,
      which: 13,
      bubbles: true,
      cancelable: true
    };
    el.dispatchEvent(new KeyboardEvent("keydown", enterInit));
    el.dispatchEvent(new KeyboardEvent("keypress", enterInit));
    el.dispatchEvent(new KeyboardEvent("keyup", enterInit));
  }

  function processSendQueue() {
    if (isSendingText || sendQueue.length === 0) return;
    isSendingText = true;
    const rawText = sendQueue.shift();

    const finishItem = () => {
      isSendingText = false;
      if (sendQueue.length > 0) {
        setTimeout(processSendQueue, 20);
      }
    };

    const box =
      document.querySelector('[role="main"] [role="textbox"][contenteditable="true"][data-lexical-editor="true"]') ||
      document.querySelector('[role="main"] [role="textbox"][contenteditable="true"]');
    if (!box) {
      finishItem();
      return;
    }

    // Focus directly via DOM focus() to bypass Messenger's placeholder overlay hit-testing trap
    try {
      box.focus({ preventScroll: true });
    } catch (_) {
      box.focus();
    }

    // Explicitly clear any stale un-sent text and place DOM Selection caret inside box so Lexical receives execCommand cleanly
    const sel = window.getSelection();
    if (sel) {
      if (cleanText(box.textContent).length > 0) {
        const selectAllRange = document.createRange();
        selectAllRange.selectNodeContents(box);
        sel.removeAllRanges();
        sel.addRange(selectAllRange);
        document.execCommand("delete", false, null);
      }
      const range = document.createRange();
      range.selectNodeContents(box);
      range.collapse(false);
      sel.removeAllRanges();
      sel.addRange(range);
    }

    const lines = rawText.split("\n");
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].length > 0) {
        document.execCommand("insertText", false, lines[i]);
      }
      if (i < lines.length - 1) {
        box.dispatchEvent(
          new KeyboardEvent("keydown", {
            key: "Enter",
            code: "Enter",
            keyCode: 13,
            which: 13,
            shiftKey: true,
            bubbles: true,
            cancelable: true
          })
        );
      }
    }

    setTimeout(() => {
      const composer = findComposerRegion(box);
      const sendBtn = findEnabledSendButton(composer);
      if (sendBtn) {
        sendBtn.click();
      } else {
        dispatchEnterToElement(box);
      }

      const startedAt = Date.now();
      let retriedEnter = false;
      const waitUntilCleared = () => {
        const elapsed = Date.now() - startedAt;
        if (cleanText(box.textContent).length === 0) {
          setTimeout(() => scanMessagesOnly(true), 150);
          setTimeout(() => scanMessagesOnly(true), 450);
          setTimeout(() => scanMessagesOnly(true), 900);
          finishItem();
          return;
        }
        // A send button click is already the send action. Retrying with Enter
        // while React is updating the composer can submit the same text twice.
        if (elapsed >= 220) {
          setTimeout(() => scanMessagesOnly(true), 150);
          setTimeout(() => scanMessagesOnly(true), 450);
          setTimeout(() => scanMessagesOnly(true), 900);
          finishItem();
          return;
        }
        setTimeout(waitUntilCleared, 25);
      };
      setTimeout(waitUntilCleared, 25);
    }, 35);
  }

  let fastLogTimer = null;
  let sidebarTimer = null;
  let lastProfileKey = null;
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

  function isVisibleInput(el) {
    if (!el || el.disabled) return false;
    const type = (el.getAttribute("type") || "text").toLowerCase();
    if (type === "hidden" || type === "checkbox" || type === "radio" || type === "submit" || type === "button") {
      return false;
    }
    return !isVisuallyHidden(el);
  }

  function isEligiblePinInput(el) {
    if (!el || el.disabled) return false;
    const type = (el.getAttribute("type") || "text").toLowerCase();
    if (
      type === "hidden" ||
      type === "checkbox" ||
      type === "radio" ||
      type === "submit" ||
      type === "button" ||
      type === "file"
    ) {
      return false;
    }
    return true;
  }

  function findVisibleErrorMessage(root) {
    const scope = root || document;
    const selectors = [
      '[role="alert"]',
      "#error_box",
      ".login_error_box",
      "._9ay7",
      '[data-testid*="error" i]'
    ];
    for (const sel of selectors) {
      const nodes = scope.querySelectorAll(sel);
      for (const node of nodes) {
        if (isVisuallyHidden(node)) continue;
        const txt = cleanText(node.textContent);
        if (txt && txt.length >= 3) {
          return txt.slice(0, 280);
        }
      }
    }
    return null;
  }

  function findE2EERestoreInputs() {
    const directSingle = Array.from(
      document.querySelectorAll(
        'input[autocomplete="one-time-code"], input[inputmode="numeric"][maxlength="6"], input[type="tel"][maxlength="6"]'
      )
    ).find(isVisibleInput);

    const restoreTitlePattern =
      /\bPIN\b|khôi phục|restore|bộ nhớ an toàn|secure storage|bộ nhớ tin nhắn|message storage|40 ký tự|40-character|one-time|mã dùng một lần|mã hóa đầu cuối|end-to-end/i;

    const dialogs = Array.from(document.querySelectorAll('[role="dialog"], [aria-modal="true"]')).filter(
      (d) => !isVisuallyHidden(d)
    );
    const pinDialog = dialogs.find((d) => {
      const txt = cleanText(d.textContent);
      const group = d.querySelector('[role="group"]');
      const hasPinGroup = !!(group && group.querySelectorAll("div").length >= 6);
      if (!restoreTitlePattern.test(txt) && !hasPinGroup) return false;
      const hasDigitInputs = Array.from(d.querySelectorAll('input[maxlength="1"]')).some(isVisibleInput);
      const hasEligibleInput = Array.from(d.querySelectorAll("input, textarea")).some(
        (el) => isEligiblePinInput(el) && el.getAttribute("role") !== "combobox"
      );
      return hasDigitInputs || hasEligibleInput || hasPinGroup;
    });

    if (pinDialog) {
      const groupEl = pinDialog.querySelector('[role="group"]') || null;
      const digitInputs = Array.from(pinDialog.querySelectorAll('input[maxlength="1"]')).filter(isVisibleInput);
      const preferredSelectors = [
        'input[autocomplete="one-time-code"]',
        'input[inputmode="numeric"]',
        'input[type="password"]',
        'input[type="tel"]',
        'input[type="text"]',
        "input",
        "textarea"
      ];
      let singleInput = null;
      for (const sel of preferredSelectors) {
        singleInput =
          Array.from(pinDialog.querySelectorAll(sel)).find(
            (el) =>
              isEligiblePinInput(el) &&
              el.getAttribute("maxlength") !== "1" &&
              el.getAttribute("role") !== "combobox"
          ) || null;
        if (singleInput) break;
      }

      if (digitInputs.length >= 6 || singleInput || groupEl) {
        return { singleInput, digitInputs, groupEl, dialog: pinDialog };
      }
    }

    const path = location.pathname || "";
    const isCheckpoint = path.includes("two_step_verification") || path.includes("checkpoint");
    if (directSingle && !isCheckpoint) {
      const parentDialog = directSingle.closest('[role="dialog"], [aria-modal="true"]') || null;
      return {
        singleInput: directSingle,
        digitInputs: [],
        groupEl: parentDialog ? parentDialog.querySelector('[role="group"]') || null : null,
        dialog: parentDialog
      };
    }

    if (!isCheckpoint) {
      const pageDigitInputs = Array.from(document.querySelectorAll('input[maxlength="1"]')).filter(isVisibleInput);
      if (pageDigitInputs.length === 6) {
        const bodyText = cleanText(document.body ? document.body.textContent : "");
        if (restoreTitlePattern.test(bodyText)) {
          const parentDialog = pageDigitInputs[0].closest('[role="dialog"], [aria-modal="true"]') || null;
          return {
            singleInput: null,
            digitInputs: pageDigitInputs,
            groupEl: parentDialog ? parentDialog.querySelector('[role="group"]') || null : null,
            dialog: parentDialog
          };
        }
      }

      const inlineForms = Array.from(document.querySelectorAll('form, [role="main"] section, [role="main"] > div')).filter(
        (el) => !isVisuallyHidden(el) && !el.closest('[role="log"]')
      );
      for (const container of inlineForms) {
        const txt = cleanText(container.textContent);
        if (!restoreTitlePattern.test(txt)) continue;
        const single = Array.from(
          container.querySelectorAll(
            'input[autocomplete="one-time-code"], input[inputmode="numeric"], input[type="tel"], input[type="password"], input[type="text"], textarea'
          )
        ).find((el) => {
          if (!isVisibleInput(el)) return false;
          if (el.getAttribute("maxlength") === "1") return false;
          if (el.getAttribute("role") === "combobox") return false;
          const name = (el.getAttribute("name") || "").toLowerCase();
          return name !== "email" && name !== "pass" && name !== "q";
        });
        if (single) {
          return {
            singleInput: single,
            digitInputs: [],
            groupEl: container.querySelector('[role="group"]') || null,
            dialog: container
          };
        }
      }
    }

    return null;
  }

  function findPinInputs() {
    return findE2EERestoreInputs();
  }

  function detectE2EERestoreBanner() {
    const main = document.querySelector('[role="main"]');
    if (!main) return { available: false, message: null };
    const bannerPattern =
      /khôi phục tin nhắn|restore messages|nhập mã pin|enter pin|khôi phục lịch sử|restore chat history/i;
    const candidates = Array.from(main.querySelectorAll('button, [role="button"], a'));
    for (const el of candidates) {
      if (isVisuallyHidden(el)) continue;
      if (el.closest('[role="textbox"]')) continue;
      const label = cleanText(el.getAttribute("aria-label") || el.textContent || "");
      if (!label || !bannerPattern.test(label)) continue;
      const container = el.closest('[role="alert"], [role="region"], div') || el;
      const msgText = cleanText(container.textContent) || label;
      return {
        available: true,
        message: msgText.slice(0, 180)
      };
    }
    return { available: false, message: null };
  }

  function findTwoFactorInputs() {
    const digitInputs = Array.from(document.querySelectorAll('input[maxlength="1"]')).filter(isVisibleInput);
    const candidates = Array.from(
      document.querySelectorAll(
        'input[name="approvals_code"], input[autocomplete="one-time-code"], input[inputmode="numeric"], input[type="tel"], input[name*="code" i], input[id*="code" i], form input[type="text"], [role="main"] input[type="text"]'
      )
    ).filter((el) => {
      if (!isVisibleInput(el)) return false;
      const name = (el.getAttribute("name") || "").toLowerCase();
      if (name === "email" || name === "pass" || name === "q") return false;
      if (el.getAttribute("role") === "combobox") return false;
      if (el.getAttribute("maxlength") === "1") return false;
      return true;
    });
    return {
      singleInput: candidates[0] || null,
      digitInputs: digitInputs.length >= 4 ? digitInputs : []
    };
  }

  function findContinueAsButton() {
    const nodes = document.querySelectorAll('button, [role="button"], a[role="button"], input[type="submit"]');
    for (const el of nodes) {
      if (isVisuallyHidden(el)) continue;
      const label = cleanText(
        el.getAttribute("aria-label") || el.textContent || el.getAttribute("value") || ""
      );
      if (!label) continue;
      const m = label.match(/^(?:Continue as|Tiếp tục dưới tên)\s+(.+)$/i);
      if (m && m[1]) {
        return { button: el, name: cleanText(m[1]) };
      }
    }
    return null;
  }

  function findSwitchAccountButton() {
    const nodes = document.querySelectorAll('button, [role="button"], a');
    for (const el of nodes) {
      if (isVisuallyHidden(el)) continue;
      const label = cleanText((el.getAttribute("aria-label") || "") + " " + (el.textContent || ""));
      if (!label) continue;
      if (
        /switch account|chuyển tài khoản|not you\?|không phải bạn|use another account|dùng tài khoản khác|log in to another account|đăng nhập bằng tài khoản khác/i.test(
          label
        )
      ) {
        return el;
      }
    }
    return null;
  }

  function extractPromptText(root, fallbackTitle, fallbackMessage, errorMessage) {
    const scope = root || document.querySelector('[role="main"]') || document.body || document;
    let title = "";
    const headings = scope.querySelectorAll('h1, h2, h3, [role="heading"]');
    for (const h of headings) {
      if (isVisuallyHidden(h)) continue;
      const t = cleanText(h.textContent);
      if (t && t.length >= 3 && t.length <= 120) {
        title = t;
        break;
      }
    }

    let message = "";
    const blocks = scope.querySelectorAll('p, div[dir="auto"], span[dir="auto"]');
    for (const b of blocks) {
      if (isVisuallyHidden(b)) continue;
      if (b.closest('button, [role="button"], a, h1, h2, h3, [role="heading"], [role="alert"]')) continue;
      if (b.querySelector('p, div[dir="auto"]')) continue;
      const t = cleanText(b.textContent);
      if (!t || t.length < 12 || t.length > 260) continue;
      if (t === title || (errorMessage && t === errorMessage)) continue;
      message = t;
      break;
    }

    return {
      title: title || fallbackTitle,
      message: message || fallbackMessage
    };
  }

  function scheduleAuthRescans() {
    setTimeout(() => scanNow(true), 250);
    setTimeout(() => scanNow(true), 800);
    setTimeout(() => scanNow(true), 1800);
    setTimeout(() => scanNow(true), 3500);
  }

  function detectAuthState() {
    const path = location.pathname || "";
    const hasInbox = !!(
      document.querySelector('[role="navigation"] [role="grid"]') ||
      document.querySelector('[role="main"] [role="log"]') ||
      document.querySelector('[role="textbox"][data-lexical-editor="true"]')
    );

    const pinInfo = findE2EERestoreInputs();
    if (pinInfo) {
      const errorMessage = findVisibleErrorMessage(pinInfo.dialog || document);
      const copy = extractPromptText(
        pinInfo.dialog || document,
        "Enter Messenger PIN",
        "Enter your 6-digit PIN to restore end-to-end encrypted chat history.",
        errorMessage
      );
      return {
        status: "needsLogin",
        reason: copy.message,
        prompt: {
          stage: "e2eePin",
          title: copy.title,
          message: copy.message,
          errorMessage,
          continueAsName: null,
          requiresCodeInput: true,
          canSwitchAccount: false
        }
      };
    }

    if (hasInbox) {
      return {
        status: "ready",
        reason: "",
        prompt: {
          stage: "ready",
          title: "",
          message: "",
          errorMessage: null,
          continueAsName: null,
          requiresCodeInput: false,
          canSwitchAccount: false
        }
      };
    }

    const emailInput = document.querySelector('input[name="email"]');
    const passInput = document.querySelector('input[name="pass"]');
    const hasVisibleLoginForm = isVisibleInput(emailInput) || isVisibleInput(passInput);
    const tfInputs = findTwoFactorInputs();
    const hasVisible2FAInput = !!(tfInputs.singleInput || tfInputs.digitInputs.length > 0);

    const unavailablePattern =
      /bạn hiện không xem được nội dung này|this content isn't available|this page isn't available|trang này hiện không hiển thị|liên kết bạn đã theo dõi có thể đã hết hạn|the link you followed may have expired/i;
    const headingText = Array.from(document.querySelectorAll('h1, h2, h3, [role="heading"]'))
      .map((el) => cleanText(el.textContent))
      .filter(Boolean)
      .join(" ");
    const bodyText = cleanText((document.body && (document.body.innerText || document.body.textContent)) || "");
    const isUnavailableErrorPage =
      !hasVisibleLoginForm &&
      !hasVisible2FAInput &&
      (unavailablePattern.test(headingText) || unavailablePattern.test(bodyText));

    if (isUnavailableErrorPage) {
      const copy = extractPromptText(
        document.querySelector('[role="main"]') || document.body,
        "Content Unavailable",
        "This content isn't available right now.",
        null
      );
      return {
        status: "needsLogin",
        reason: copy.title,
        prompt: {
          stage: "error",
          title: copy.title,
          message: copy.message,
          errorMessage: "The login or verification redirect expired. Return to Messenger to sign in again.",
          continueAsName: null,
          requiresCodeInput: false,
          canSwitchAccount: false
        }
      };
    }

    const is2FA =
      !isUnavailableErrorPage &&
      (path.includes("two_step_verification") ||
        path.includes("checkpoint") ||
        !!document.querySelector('input[name="approvals_code"]'));
    if (is2FA) {
      const requiresCodeInput = hasVisible2FAInput;
      const errorMessage = findVisibleErrorMessage(document);
      const copy = extractPromptText(
        document.querySelector('[role="main"]') || document.querySelector("form") || document.body,
        "Two-Factor Authentication",
        requiresCodeInput
          ? "Enter the verification code from your authenticator app or SMS."
          : "Check your notifications on another device to approve this login.",
        errorMessage
      );
      return {
        status: "needsLogin",
        reason: copy.message,
        prompt: {
          stage: "twoFactor",
          title: copy.title,
          message: copy.message,
          errorMessage,
          continueAsName: null,
          requiresCodeInput,
          canSwitchAccount: !!findSwitchAccountButton()
        }
      };
    }

    if (hasVisibleLoginForm) {
      const formRoot = (emailInput && emailInput.closest("form")) || (passInput && passInput.closest("form")) || document;
      const errorMessage = findVisibleErrorMessage(formRoot) || findVisibleErrorMessage(document);
      return {
        status: "needsLogin",
        reason: errorMessage || "Sign in to Messenger to connect your account.",
        prompt: {
          stage: "loginForm",
          title: "Sign in to Messenger",
          message: "Enter your Facebook or Messenger email and password.",
          errorMessage,
          continueAsName: null,
          requiresCodeInput: false,
          canSwitchAccount: false
        }
      };
    }

    const continueAs = findContinueAsButton();
    if (continueAs) {
      const errorMessage = findVisibleErrorMessage(document);
      return {
        status: "needsLogin",
        reason: `Continue as ${continueAs.name}`,
        prompt: {
          stage: "continueAs",
          title: `Continue as ${continueAs.name}`,
          message: "A saved Messenger session is ready to continue.",
          errorMessage,
          continueAsName: continueAs.name,
          requiresCodeInput: false,
          canSwitchAccount: !!findSwitchAccountButton()
        }
      };
    }

    return {
      status: "loading",
      reason: "Loading Messenger...",
      prompt: {
        stage: "loading",
        title: "Connecting to Messenger",
        message: "Loading Messenger...",
        errorMessage: null,
        continueAsName: null,
        requiresCodeInput: false,
        canSwitchAccount: false
      }
    };
  }

  function autoCollapseRightDrawer() {
    if (!headlessMode) return;
    try {
      const main = document.querySelector('[role="main"]');
      if (!main) return;
      const expandedInfoBtn = main.querySelector(
        'button[aria-expanded="true"][aria-label*="Thông tin" i], button[aria-expanded="true"][aria-label*="Conversation information" i], button[aria-expanded="true"][aria-label*="details" i]'
      );
      if (expandedInfoBtn) {
        expandedInfoBtn.click();
      }
    } catch (_) {}
  }

  // Fixed Thread Scraper based on live DOM audit:
  // - Preserves inline emoji <img alt> in titles & snippets
  // - Skips empty "·" spans and trailing follow-up nudge badges
  // - Strictly picks >=40px avatar image (never 16x16 emoji or seen-by icon)
  // - Detects muted & unread indicators cleanly
  function scrapeThreads() {
    const grid = document.querySelector('[role="navigation"] [role="grid"]');
    if (!grid) return null;

    const links = grid.querySelectorAll('[role="row"] a[href*="/t/"]');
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
      const imgs = a.querySelectorAll("img[src]");
      for (const img of imgs) {
        if (img.closest('span[dir="auto"]')) continue;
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
      const abbr = a.querySelector("abbr");
      const timestampText = cleanText(abbr ? abbr.textContent : "");

      // Title & snippet: take top-level span[dir="auto"] excluding abbr & empty separators
      const rawSpans = Array.from(a.querySelectorAll('span[dir="auto"]')).filter((el) => {
        if (el.closest("abbr")) return false;
        if (el.querySelector("abbr")) return false;
        if (el.getAttribute("aria-hidden") === "true") return false;
        // Skip nested child span[dir="auto"] if parent span[dir="auto"] is already in list
        if (el.parentElement && el.parentElement.closest('span[dir="auto"]')) return false;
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
          '[aria-hidden="true"][role="button"] span[data-visualcompletion="ignore"]'
        );
        if (unreadDot) isUnread = true;
      }

      // Muted detection
      const mutedSvg = a.querySelector(
        'svg[title*="tắt" i], svg[title*="mute" i], [aria-label*="tắt thông báo" i], [aria-label*="muted" i]'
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
  function scrapeSearchResults() {
    const listbox = document.querySelector('[role="listbox"]');
    if (!listbox) return [];
    const options = Array.from(listbox.querySelectorAll('[role="option"]'));
    const results = [];
    for (let i = 0; i < options.length && results.length < 15; i++) {
      const opt = options[i];
      const text = cleanText(extractTextWithEmoji(opt));
      if (!text) continue;
      let avatarURL = null;
      const img = opt.querySelector("img[src]");
      if (img) avatarURL = img.getAttribute("src") || null;
      results.push({
        index: i,
        title: text,
        avatarURL
      });
    }
    return results;
  }

  function scrapeProfile() {
    const nav = document.querySelector('[role="navigation"]');
    if (!nav) return null;
    const controls = Array.from(nav.querySelectorAll('button, [role="button"], a'));
    const accountControl = controls.find((el) => {
      const label = cleanText((el.getAttribute("aria-label") || "") + " " + (el.getAttribute("title") || ""));
      return /account|profile|tài khoản|hồ sơ/i.test(label);
    });
    const avatar = accountControl?.querySelector("img[src]") || null;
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
      const bgImgs = main.querySelectorAll("img[src]");
      for (const img of bgImgs) {
        if (img.closest('[role="log"]')) continue;
        const r = img.getBoundingClientRect();
        if (r.width >= mainRect.width * 0.55 && r.height >= mainRect.height * 0.45) {
          backgroundImageURL = img.getAttribute("src") || null;
          if (backgroundImageURL) break;
        }
      }

      const log = main.querySelector('[role="log"]');
      let cur = log;
      while (cur && cur !== main.parentElement) {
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
        const articles = Array.from(log.querySelectorAll('[role="article"]')).slice(-16).reverse();
        for (const art of articles) {
          const dirNode = art.querySelector('div[dir="auto"]');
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
      const headerSvgs = main.querySelectorAll('button svg, [role="button"] svg');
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
      const composerButtons = Array.from(main.querySelectorAll('div[role="button"], button')).filter((b) => {
        const r = b.getBoundingClientRect();
        return r.top > mainRect.bottom - 90 && r.left > mainRect.right - 90 && r.width > 0;
      });
      if (composerButtons.length > 0) {
        const lastBtn = composerButtons[composerButtons.length - 1];
        const emojiImg = lastBtn.querySelector("img[alt]");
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

  function scrapeActiveHeader() {
    const main = document.querySelector('[role="main"]');
    if (!main) return null;

    const href = location.pathname || "";
    const threadId = extractThreadId(href);
    if (!threadId) return null;

    const heading =
      main.querySelector("h2, h3, h1") ||
      main.querySelector('[role="heading"]');
    let title =
      cleanText(extractTextWithEmoji(heading)) ||
      cleanText((document.title || "").replace(/\s*\|\s*Messenger.*$/i, "").replace(/^\(\d+\)\s*/, "")) ||
      "";
    title = title.replace(/^(?:Cuộc trò chuyện với|Conversation with)\s+/i, "").trim();

    if (!title || /^(Messenger|Conversation|Chats?|Đoạn chat)$/i.test(title)) {
      const activeSpan = document.querySelector('[role="navigation"] [role="grid"] a[aria-current="page"] span[dir="auto"]');
      const activeTitle = cleanText(extractTextWithEmoji(activeSpan));
      if (activeTitle) {
        title = activeTitle;
      }
    }
    if (!title) {
      title = "Conversation";
    }

    let avatarURL = null;
    const headerImg = main.querySelector("img[src]");
    if (headerImg) {
      avatarURL = headerImg.getAttribute("src") || null;
    }

    return {
      threadId,
      href,
      title,
      subtitle: href.includes("/e2ee/") ? "End-to-end encrypted" : "",
      avatarURL,
      isE2EE: href.includes("/e2ee/"),
      theme: scrapeChatTheme(main)
    };
  }

  // Fixed Message Scraper based on live DOM audit:
  // - Uses [role="article"] (Messenger uses <div role="article">, NOT <article>)
  // - Uses stable data-message-id from [data-scope="messages_table"][data-message-id]
  // - Reads date breaks from article.previousElementSibling?.querySelector('[data-scope="date_break"]')
  // - Filters out sr-only div[dir="auto"], h4 reply headers, quoted reply blocks, and toolbars
  // - Extracts reactions cleanly via img[alt] and aria-label count
  function scrapeMessages() {
    const log = document.querySelector('[role="main"] [role="log"]');
    if (!log) return null;

    const logRect = log.getBoundingClientRect();
    const articles = Array.from(log.querySelectorAll('[role="article"]'));
    const messages = [];

    const fallbackMessageIdCounts = new Map();
    for (let i = 0; i < articles.length; i++) {
      const article = articles[i];
      const msgTable =
        article.querySelector('[data-scope="messages_table"][data-message-id]') ||
        article.querySelector('[data-scope="messages_table"]') ||
        article;

      const stableMessageId = msgTable.getAttribute("data-message-id") || "";

      // Date divider sibling inside the same MWMessageRow
      let sectionTimestamp = null;
      const prevSib = article.previousElementSibling;
      if (prevSib) {
        const dateBreak = prevSib.querySelector('[data-scope="date_break"]');
        if (dateBreak) {
          const dt = cleanText(dateBreak.textContent);
          if (dt) sectionTimestamp = dt;
        }
      }

      // Accessible summary label
      const labelled = article.querySelector("[aria-label]") || article;
      const ariaLabel = labelled.getAttribute("aria-label") || "";

      // Reply header & quoted message extraction
      const h4 = msgTable.querySelector("h4");
      const h4Text = cleanText(extractTextWithEmoji(h4));
      const replyQuoteBtn = msgTable.querySelector(
        '[role="button"][aria-label*="trả lời" i], [role="button"][aria-label*="replied" i], [role="button"][aria-label*="Jump to" i]'
      );
      let replyTo = null;
      if (replyQuoteBtn) {
        const qText = extractTextWithEmoji(replyQuoteBtn);
        if (qText) {
          replyTo = {
            senderName: h4Text || "Replied message",
            snippet: qText
          };
        }
      }

      // Sender name (if h4 is not a reply header)
      let senderName = "";
      if (h4Text && !/(đã trả lời|replied to)/i.test(h4Text)) {
        senderName = h4Text;
      }

      // Visible message text blocks (strictly excluding sr-only, h4, replyQuoteBtn, toolbar, reaction pills)
      const textBlocks = Array.from(msgTable.querySelectorAll('div[dir="auto"]')).filter((el) => {
        if (el.closest("h4")) return false;
        if (replyQuoteBtn && replyQuoteBtn.contains(el)) return false;
        if (el.closest('[role="toolbar"]')) return false;
        if (el.closest('[role="button"][aria-label*="cảm xúc" i], [role="button"][aria-label*="reaction" i]')) return false;
        if (el.querySelector('div[dir="auto"]')) return false; // leaf-most div[dir="auto"] only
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
        const statusSpans = Array.from(article.querySelectorAll('span[dir="auto"]'));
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
      let senderAvatarURL = null;
      const seenByAvatars = [];
      const seenBySet = new Set();

      const imgs = msgTable.querySelectorAll("img[src]");
      for (const img of imgs) {
        if (img.closest('[role="toolbar"]')) continue;
        if (img.closest('[role="button"][aria-label*="cảm xúc" i], [role="button"][aria-label*="reaction" i]')) continue;
        if (replyQuoteBtn && replyQuoteBtn.contains(img)) continue;
        const src = img.getAttribute("src") || "";
        const alt = img.getAttribute("alt") || "";
        if (!src) continue;

        const rect = img.getBoundingClientRect();
        const w = parseInt(img.getAttribute("width") || "0", 10) || rect.width || img.naturalWidth || img.width || 0;
        const h = parseInt(img.getAttribute("height") || "0", 10) || rect.height || img.naturalHeight || img.height || 0;

        // Skip tiny inline emoji inside text bubble (already extracted via extractTextWithEmoji)
        if (img.closest('div[dir="auto"]') && w <= 24) continue;

        // Identify seen-by receipt avatars
        const imgAria = img.getAttribute("aria-label") || "";
        const isSeenReceipt =
          (w > 0 && w <= 22) ||
          /đã xem|seen/i.test(alt) ||
          /đã xem|seen/i.test(imgAria) ||
          !!img.closest('[aria-label*="đã xem" i], [aria-label*="seen" i]');
        if (isSeenReceipt) {
          if (!isEmojiLike(alt) && !seenBySet.has(src)) {
            seenBySet.add(src);
            seenByAvatars.push(src);
          }
          continue;
        }

        // Identify leading-gutter sender avatar
        const isProfileLink = !!img.closest('a[href*="facebook.com"]');
        const isInButton = !!img.closest('[role="button"]');
        if ((!isInButton || isProfileLink) && w <= 40 && h <= 40 && !isEmojiLike(alt)) {
          if (!senderAvatarURL) {
            senderAvatarURL = src;
          }
          continue;
        }

        if (seenUrls.has(src)) continue;

        // Real photo attachments
        const isExplicitPhoto = !!img.closest(
          '[role="button"][aria-label*="Mở ảnh" i], [role="button"][aria-label*="Open photo" i], [role="button"][aria-label*="photo" i], [role="button"][aria-label*="ảnh" i], a[href*="photo"]'
        );
        const isLargePhotoBtn = isInButton && w >= 48 && h >= 48;
        if (isExplicitPhoto || isLargePhotoBtn) {
          seenUrls.add(src);
          attachments.push({
            id: "img_" + i + "_" + attachments.length,
            kind: "image",
            url: src,
            title: alt || null
          });
          continue;
        }

        // Stickers / big standalone emojis
        if ((isEmojiLike(alt) && !img.closest('div[dir="auto"]')) || (w >= 48 && h >= 48)) {
          seenUrls.add(src);
          attachments.push({
            id: "img_" + i + "_" + attachments.length,
            kind: "sticker",
            url: src,
            title: alt || null
          });
        }
      }

      const links = msgTable.querySelectorAll('a[href^="http"]');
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
        msgTable.querySelector('[role="button"] img') ||
        msgTable.querySelector('a[href^="http"]') ||
        msgTable.querySelector("img");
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
      if (!senderName) {
        senderName = isOutgoing ? "You" : "";
      }

      // Reactions extraction (scoped to article, parsing img[alt] and aria-label count)
      const reactionsMap = new Map();
      const reactionBtns = article.querySelectorAll(
        '[role="button"][aria-label*="cảm xúc với" i], [role="button"][aria-label*="reaction" i], [role="button"][aria-label*="reacted" i]'
      );
      for (const btn of reactionBtns) {
        if (btn.closest('[role="toolbar"]')) continue;
        const label = btn.getAttribute("aria-label") || "";
        const countMatch = label.match(/^(\d+)\s+/);
        const count = countMatch ? parseInt(countMatch[1], 10) : 1;
        const emojiImgs = btn.querySelectorAll("img[alt]");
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
      const fallbackOccurrence = fallbackMessageIdCounts.get(fallbackMessageKey) || 0;
      fallbackMessageIdCounts.set(fallbackMessageKey, fallbackOccurrence + 1);
      const id = stableMessageId || `fallback_${fallbackMessageKey}_${fallbackOccurrence}`;
      messages.push({
        id,
        domIndex: i,
        senderName,
        senderAvatarURL,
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
    }

    return messages;
  }

  function detectTypingIndicator() {
    const log = document.querySelector('[role="main"] [role="log"]');
    if (!log) return false;
    return !!log.querySelector('[aria-label*="đang nhập" i], [aria-label*="typing" i]');
  }

  function emitMetrics(threadCount, messageCount) {
    const now = Date.now();
    if (now - lastMetricsAt < 3000) return;
    lastMetricsAt = now;
    post({
      type: "metrics",
      metrics: {
        domNodeCount: document.querySelectorAll("*").length,
        imageCount: document.querySelectorAll("img").length,
        svgCount: document.querySelectorAll("svg").length,
        threadCount,
        messageCount,
        updatedAt: now / 1000
      }
    });
  }

  function scanMessagesOnly(force) {
    const header = scrapeActiveHeader();
    if (header) {
      const hKey = JSON.stringify(header);
      if (force || hKey !== lastHeaderKey) {
        lastHeaderKey = hKey;
        post({ type: "activeHeader", activeHeader: header });
      }
    }

    const isTyping = detectTypingIndicator();
    if (force || isTyping !== lastTypingState) {
      lastTypingState = isTyping;
      post({ type: "typing", isTyping });
    }

    const messages = scrapeMessages();
    if (messages) {
      const mKey = JSON.stringify(messages);
      if (force || mKey !== lastMessagesKey) {
        lastMessagesKey = mKey;
        post({
          type: "messages",
          activeHeader: header,
          messages
        });
      }
    }
    return messages ? messages.length : 0;
  }

  function scanNow(force) {
    if (location.hostname === "www.facebook.com" && location.pathname === "/") {
      if (!window.__mnRedirectingToMessenger) {
        window.__mnRedirectingToMessenger = true;
        location.href = "https://www.messenger.com/";
      }
      return;
    }

    const auth = detectAuthState();
    lastAuthStatus = auth.status;
    applyHeadlessClasses(auth.status === "ready");

    const restoreBanner = auth.status === "ready"
      ? detectE2EERestoreBanner()
      : { available: false, message: null };

    const authKey = JSON.stringify({
      prompt: auth.prompt,
      e2eeRestoreAvailable: restoreBanner.available,
      e2eeRestoreMessage: restoreBanner.message
    });
    if (force || authKey !== lastAuthKey) {
      lastAuthKey = authKey;
      post({
        type: "authState",
        authStatus: auth.status,
        authReason: auth.reason,
        authPrompt: auth.prompt,
        unreadTitleCount: parseTitleUnreadCount(),
        e2eeRestoreAvailable: restoreBanner.available,
        e2eeRestoreMessage: restoreBanner.message
      });
    }

    if (auth.status !== "ready") return;

    autoCollapseRightDrawer();

    const threads = scrapeThreads();
    if (threads) {
      const key = JSON.stringify(threads) + "|" + parseTitleUnreadCount();
      if (force || key !== lastThreadsKey) {
        lastThreadsKey = key;
        post({
          type: "threads",
          threads,
          unreadTitleCount: parseTitleUnreadCount()
        });
      }
    }

    const searchResults = scrapeSearchResults();
    const sKey = JSON.stringify(searchResults);
    if (force || sKey !== lastSearchKey) {
      lastSearchKey = sKey;
      post({
        type: "searchResults",
        searchResults
      });
    }

    const profile = scrapeProfile();
    const profileKey = JSON.stringify(profile);
    if (force || profileKey !== lastProfileKey) {
      lastProfileKey = profileKey;
      post({ type: "profile", profile });
    }

    const msgCount = scanMessagesOnly(force);
    emitMetrics(threads ? threads.length : 0, msgCount);
  }

  function scheduleFastLogScan() {
    if (fastLogTimer) clearTimeout(fastLogTimer);
    fastLogTimer = setTimeout(() => {
      if (lastAuthStatus === "ready") {
        scanMessagesOnly(false);
      } else {
        scanNow(false);
      }
    }, 30);
  }

  function scheduleSidebarScan() {
    if (sidebarTimer) clearTimeout(sidebarTimer);
    sidebarTimer = setTimeout(() => scanNow(false), 110);
  }

  // Hover helper scoped strictly to the target [role="article"] bubble
  function hoverArticle(domIndex) {
    const log = document.querySelector('[role="main"] [role="log"]');
    if (!log) return null;
    const articles = log.querySelectorAll('[role="article"]');
    const article = articles[domIndex];
    if (!article) return null;

    const target =
      article.querySelector('[data-scope="messages_table"] div[dir="auto"]:not(:empty)') ||
      article.querySelector('[data-scope="messages_table"]') ||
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
  window.__MessengerBridge = {
    setUltraLite(ultraLite) {
      ultraLiteMode = !!ultraLite;
      applyHeadlessClasses();
    },

    setMode(_headless, ultraLite) {
      ultraLiteMode = !!ultraLite;
      applyHeadlessClasses();
    },

    setNativeInputValue(el, value) {
      if (!el) return false;
      const strVal = String(value == null ? "" : value);
      el.focus();
      const proto =
        el instanceof HTMLTextAreaElement
          ? window.HTMLTextAreaElement.prototype
          : window.HTMLInputElement.prototype;
      const descriptor = Object.getOwnPropertyDescriptor(proto, "value");
      if (descriptor && descriptor.set) {
        descriptor.set.call(el, strVal);
      } else {
        el.value = strVal;
      }
      el.dispatchEvent(new Event("input", { bubbles: true }));
      el.dispatchEvent(new Event("change", { bubbles: true }));
      return true;
    },

    submitLogin(email, password) {
      const emailInput = document.querySelector('input[name="email"], #email');
      const passInput = document.querySelector('input[name="pass"], #pass');
      if (!emailInput && !passInput) return false;

      if (emailInput) this.setNativeInputValue(emailInput, email);
      if (passInput) this.setNativeInputValue(passInput, password);

      const submitBtn =
        document.querySelector('button[name="login"]') ||
        document.querySelector("#loginbutton") ||
        document.querySelector('button[type="submit"]') ||
        document.querySelector('input[type="submit"]') ||
        Array.from(document.querySelectorAll('button, [role="button"]')).find((el) => {
          if (isVisuallyHidden(el)) return false;
          const t = cleanText(el.textContent || el.getAttribute("aria-label") || "");
          return /^(log in|sign in|đăng nhập|continue|tiếp tục)$/i.test(t);
        });

      setTimeout(() => {
        if (submitBtn) {
          submitBtn.click();
        } else {
          const form = (passInput && passInput.closest("form")) || (emailInput && emailInput.closest("form"));
          if (form && typeof form.requestSubmit === "function") {
            form.requestSubmit();
          } else if (passInput) {
            passInput.dispatchEvent(
              new KeyboardEvent("keydown", {
                key: "Enter",
                code: "Enter",
                keyCode: 13,
                which: 13,
                bubbles: true,
                cancelable: true
              })
            );
          }
        }
        scheduleAuthRescans();
      }, 60);

      return true;
    },

    clickContinueAs() {
      const match = findContinueAsButton();
      if (!match || !match.button) return false;
      match.button.click();
      scheduleAuthRescans();
      return true;
    },

    clickSwitchAccount() {
      const btn = findSwitchAccountButton();
      if (!btn) return false;
      btn.click();
      scheduleAuthRescans();
      return true;
    },

    submitTwoFactorCode(code) {
      const cleanCode = String(code == null ? "" : code).trim();
      if (!cleanCode) return false;
      const tfInputs = findTwoFactorInputs();
      let lastInput = null;

      if (tfInputs.digitInputs.length >= 4) {
        const chars = cleanCode.split("");
        for (let i = 0; i < tfInputs.digitInputs.length && i < chars.length; i++) {
          this.setNativeInputValue(tfInputs.digitInputs[i], chars[i]);
          lastInput = tfInputs.digitInputs[i];
        }
      } else if (tfInputs.singleInput) {
        this.setNativeInputValue(tfInputs.singleInput, cleanCode);
        lastInput = tfInputs.singleInput;
      } else {
        return false;
      }

      setTimeout(() => {
        const submitBtn =
          document.querySelector('button[type="submit"]') ||
          document.querySelector('input[type="submit"]') ||
          document.querySelector("#checkpointSubmitButton") ||
          Array.from(document.querySelectorAll('[role="button"], button')).find((el) => {
            if (isVisuallyHidden(el) || el.disabled) return false;
            const t = cleanText(el.textContent || el.getAttribute("aria-label") || "");
            return /^(continue|tiếp tục|submit|gửi|confirm|xác nhận|verify|xác minh)$/i.test(t);
          });

        if (submitBtn) {
          submitBtn.click();
        } else if (lastInput) {
          lastInput.dispatchEvent(
            new KeyboardEvent("keydown", {
              key: "Enter",
              code: "Enter",
              keyCode: 13,
              which: 13,
              bubbles: true,
              cancelable: true
            })
          );
        }
        scheduleAuthRescans();
      }, 60);

      return true;
    },

    openE2EERestorePrompt() {
      const restoreBtnPattern =
        /khôi phục tin nhắn|restore messages|nhập mã pin|enter pin|khôi phục lịch sử|restore chat history|bộ nhớ an toàn|secure storage/i;
      const roots = [
        document.querySelector('[role="main"]'),
        document.querySelector('[role="navigation"]')
      ].filter(Boolean);

      for (const root of roots) {
        const candidates = Array.from(root.querySelectorAll('button, [role="button"], a'));
        for (const el of candidates) {
          if (isVisuallyHidden(el)) continue;
          if (el.closest('[role="textbox"]')) continue;
          const label = cleanText(el.getAttribute("aria-label") || el.textContent || "");
          if (!label || !restoreBtnPattern.test(label)) continue;
          el.click();
          scheduleAuthRescans();
          return true;
        }
      }

      const settingsBtn = Array.from(
        document.querySelectorAll(
          'button[aria-label*="Cài đặt, trợ giúp" i], button[aria-label*="Settings, help" i], [role="button"][aria-label*="Cài đặt, trợ giúp" i], [role="button"][aria-label*="Settings, help" i]'
        )
      ).find((el) => !isVisuallyHidden(el));

      if (settingsBtn) {
        settingsBtn.click();
        setTimeout(() => {
          const privacyItem = Array.from(document.querySelectorAll('[role="menuitem"]')).find((el) => {
            if (isVisuallyHidden(el)) return false;
            const txt = cleanText(el.getAttribute("aria-label") || el.textContent || "");
            return /quyền riêng tư|privacy/i.test(txt);
          });
          if (!privacyItem) {
            scheduleAuthRescans();
            return;
          }
          privacyItem.click();
          setTimeout(() => {
            const e2eeItem = Array.from(document.querySelectorAll('[role="menuitem"]')).find((el) => {
              if (isVisuallyHidden(el)) return false;
              const txt = cleanText(el.getAttribute("aria-label") || el.textContent || "");
              return /mã hóa đầu cuối|end-to-end encrypted/i.test(txt);
            });
            if (!e2eeItem) {
              scheduleAuthRescans();
              return;
            }
            e2eeItem.click();
            setTimeout(() => {
              const storageItem = Array.from(
                document.querySelectorAll('[role="button"], [role="menuitem"]')
              ).find((el) => {
                if (isVisuallyHidden(el)) return false;
                const txt = cleanText(el.getAttribute("aria-label") || el.textContent || "");
                return /lưu trữ tin nhắn|message storage/i.test(txt);
              });
              if (storageItem) {
                storageItem.click();
              }
              setTimeout(() => scanNow(true), 300);
            }, 220);
          }, 220);
        }, 220);
        return true;
      }

      scheduleAuthRescans();
      return false;
    },

    switchRestoreMethod(method) {
      const patterns = {
        pin: /\bPIN\b|mã pin/i,
        recoveryCode: /40 ký tự|40-character|mã khôi phục|recovery code|secret key/i,
        oneTimeCode: /mã dùng một lần|one-time code/i
      };
      const pattern = patterns[method];
      if (!pattern) return false;

      const restoreInfo = findE2EERestoreInputs();
      const openDialog =
        (restoreInfo && restoreInfo.dialog) ||
        Array.from(document.querySelectorAll('[role="dialog"], [aria-modal="true"]')).find(
          (d) => !isVisuallyHidden(d)
        ) ||
        document;

      const controls = Array.from(
        openDialog.querySelectorAll('button, [role="button"], a, [role="tab"], [role="radio"]')
      ).filter((el) => !isVisuallyHidden(el));

      const match = controls.find((el) => {
        const label = cleanText((el.getAttribute("aria-label") || "") + " " + (el.textContent || ""));
        return label && pattern.test(label);
      });

      if (match) {
        match.click();
        scheduleAuthRescans();
        return true;
      }

      const moreBtn = controls.find((el) => {
        const label = cleanText((el.getAttribute("aria-label") || "") + " " + (el.textContent || ""));
        return /try another way|thử cách khác|cách khác|other options/i.test(label);
      });
      if (moreBtn) {
        moreBtn.click();
        setTimeout(() => {
          const updatedControls = Array.from(
            document.querySelectorAll('[role="dialog"] button, [role="dialog"] [role="button"], [role="dialog"] a, [aria-modal="true"] button, [aria-modal="true"] [role="button"]')
          ).filter((el) => !isVisuallyHidden(el));
          const delayedMatch = updatedControls.find((el) => {
            const label = cleanText((el.getAttribute("aria-label") || "") + " " + (el.textContent || ""));
            return label && pattern.test(label);
          });
          if (delayedMatch) delayedMatch.click();
          scheduleAuthRescans();
        }, 200);
        return true;
      }

      return false;
    },

    submitRestoreCode(code) {
      return this.submitE2EEPin(code);
    },

    submitE2EEPin(pin) {
      const cleanPin = String(pin == null ? "" : pin).trim();
      if (!cleanPin) return false;
      const pinInfo = findE2EERestoreInputs();
      if (!pinInfo) return false;

      if (pinInfo.groupEl) {
        pinInfo.groupEl.click();
      }

      let lastInput = null;
      if (pinInfo.digitInputs.length >= 6) {
        const chars = cleanPin.split("");
        for (let i = 0; i < pinInfo.digitInputs.length && i < chars.length; i++) {
          this.setNativeInputValue(pinInfo.digitInputs[i], chars[i]);
          lastInput = pinInfo.digitInputs[i];
        }
      } else if (pinInfo.singleInput) {
        const inputEl = pinInfo.singleInput;
        inputEl.focus();
        this.setNativeInputValue(inputEl, "");

        const proto =
          inputEl instanceof HTMLTextAreaElement
            ? window.HTMLTextAreaElement.prototype
            : window.HTMLInputElement.prototype;
        const descriptor = Object.getOwnPropertyDescriptor(proto, "value");
        let running = "";
        for (let i = 0; i < cleanPin.length; i++) {
          const ch = cleanPin[i];
          running += ch;
          inputEl.dispatchEvent(
            new KeyboardEvent("keydown", {
              key: ch,
              bubbles: true,
              cancelable: true
            })
          );
          if (descriptor && descriptor.set) {
            descriptor.set.call(inputEl, running);
          } else {
            inputEl.value = running;
          }
          inputEl.dispatchEvent(
            new InputEvent("input", {
              bubbles: true,
              inputType: "insertText",
              data: ch
            })
          );
          inputEl.dispatchEvent(
            new KeyboardEvent("keyup", {
              key: ch,
              bubbles: true,
              cancelable: true
            })
          );
        }

        this.setNativeInputValue(inputEl, cleanPin);
        inputEl.dispatchEvent(
          new InputEvent("input", {
            bubbles: true,
            inputType: "insertText",
            data: cleanPin
          })
        );
        const lastChar = cleanPin[cleanPin.length - 1];
        inputEl.dispatchEvent(
          new KeyboardEvent("keydown", {
            key: lastChar,
            bubbles: true,
            cancelable: true
          })
        );
        inputEl.dispatchEvent(
          new KeyboardEvent("keyup", {
            key: lastChar,
            bubbles: true,
            cancelable: true
          })
        );
        lastInput = inputEl;
      } else {
        return false;
      }

      scheduleAuthRescans();

      setTimeout(() => {
        const scope = pinInfo.dialog || document;
        const submitBtn =
          scope.querySelector('button[type="submit"]') ||
          Array.from(scope.querySelectorAll('[role="button"], button')).find((el) => {
            if (isVisuallyHidden(el) || el.disabled || el.getAttribute("aria-disabled") === "true") return false;
            const t = cleanText(el.textContent || el.getAttribute("aria-label") || "");
            return /^(continue|tiếp tục|submit|gửi|confirm|xác nhận|done|xong|restore|khôi phục|restore messages|khôi phục tin nhắn)$/i.test(t);
          });

        if (submitBtn && document.contains(submitBtn)) {
          submitBtn.click();
        } else if (lastInput && document.contains(lastInput)) {
          lastInput.dispatchEvent(
            new KeyboardEvent("keydown", {
              key: "Enter",
              code: "Enter",
              keyCode: 13,
              which: 13,
              bubbles: true,
              cancelable: true
            })
          );
        }
        scheduleAuthRescans();
      }, 150);

      return true;
    },

    forceSync() {
      scanNow(true);
    },

    returnToMessengerHome() {
      location.assign("https://www.messenger.com/");
      return true;
    },

    selectThread(href) {
      const grid = document.querySelector('[role="navigation"] [role="grid"]');
      if (grid) {
        const targetId = extractThreadId(href);
        const links = grid.querySelectorAll('a[href*="/t/"]');
        for (const a of links) {
          if (a.getAttribute("href") === href || (targetId && extractThreadId(a.getAttribute("href")) === targetId)) {
            a.click();
            setTimeout(() => scanNow(true), 120);
            setTimeout(() => scanNow(true), 450);
            return true;
          }
        }
      }
      if (href && href.startsWith("/")) {
        location.assign("https://www.messenger.com" + href);
        return true;
      }
      return false;
    },

    selectSearchResult(index) {
      const listbox = document.querySelector('[role="listbox"]');
      if (!listbox) return false;
      const options = listbox.querySelectorAll('[role="option"]');
      const opt = options[index];
      if (!opt) return false;
      const clickable = opt.querySelector("a, [role='link'], [role='button']") || opt;
      clickable.click();
      setTimeout(() => scanNow(true), 250);
      setTimeout(() => scanNow(true), 600);
      return true;
    },

    sendText(text) {
      const box =
        document.querySelector('[role="main"] [role="textbox"][contenteditable="true"][data-lexical-editor="true"]') ||
        document.querySelector('[role="main"] [role="textbox"][contenteditable="true"]');
      if (!box) return false;

      sendQueue.push(String(text));
      processSendQueue();
      return true;
    },

    sendQuickReaction() {
      const regions = document.querySelectorAll('[role="main"] [role="region"]');
      const composer = regions[regions.length - 1];
      if (!composer) return false;
      const buttons = composer.querySelectorAll('[role="button"], button');
      const lastBtn = buttons[buttons.length - 1];
      if (lastBtn) {
        lastBtn.click();
        setTimeout(() => scanMessagesOnly(true), 200);
        return true;
      }
      return false;
    },

    sendFile(base64, filename, mimeType) {
      const input = document.querySelector('[role="main"] input[type="file"]');
      if (!input) return false;

      const binary = atob(base64);
      const bytes = new Uint8Array(binary.length);
      for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
      const file = new File([bytes], filename, { type: mimeType || "application/octet-stream" });

      const dt = new DataTransfer();
      dt.items.add(file);
      input.files = dt.files;
      input.dispatchEvent(new Event("change", { bubbles: true }));

      let attempts = 0;
      const maxAttempts = 8;
      const pollSendFile = () => {
        attempts += 1;
        const box =
          document.querySelector('[role="main"] [role="textbox"][contenteditable="true"][data-lexical-editor="true"]') ||
          document.querySelector('[role="main"] [role="textbox"][contenteditable="true"]');
        const composer = findComposerRegion(box);
        const sendBtn = findEnabledSendButton(composer);

        if (sendBtn) {
          sendBtn.click();
          setTimeout(() => scanMessagesOnly(true), 300);
          setTimeout(() => scanMessagesOnly(true), 800);
          return;
        }

        if (attempts >= maxAttempts) {
          const target = box || document.querySelector('[role="main"]');
          if (target) {
            try {
              target.focus({ preventScroll: true });
            } catch (_) {
              target.focus();
            }
            dispatchEnterToElement(target);
          }
          setTimeout(() => scanMessagesOnly(true), 300);
          setTimeout(() => scanMessagesOnly(true), 800);
          return;
        }

        setTimeout(pollSendFile, 150);
      };

      setTimeout(pollSendFile, 150);
      return true;
    },

    // Scoped strictly to article toolbar so we NEVER hit inert buttons on other rows
    replyToMessage(domIndex) {
      const article = hoverArticle(domIndex);
      if (!article) return false;

      setTimeout(() => {
        const toolbar = article.querySelector('[role="toolbar"]') || article;
        const replyBtn = toolbar.querySelector(
          '[role="button"][aria-label*="Trả lời" i], [role="button"][aria-label*="Reply" i]'
        );
        if (replyBtn && !replyBtn.closest('[data-inert-contents="true"]')) {
          replyBtn.click();
        }
      }, 80);
      return true;
    },

    // Exact cancel button in sibling banner before composer region
    cancelReply() {
      const main = document.querySelector('[role="main"]');
      if (!main) return false;
      const closeBtn = main.querySelector(
        '[role="button"][aria-label*="Hủy câu trả lời" i], [role="button"][aria-label*="Cancel reply" i], [role="button"][aria-label*="Close" i]'
      );
      if (closeBtn) {
        closeBtn.click();
        return true;
      }
      return false;
    },

    // Fixed React: scoped to article toolbar, normalizes U+FE0F variation selector on <img alt="❤">
    reactToMessage(domIndex, emoji) {
      const article = hoverArticle(domIndex);
      if (!article) return false;

      const normTarget = normalizeEmoji(emoji);
      const emojiKeywords = {
        "❤": ["❤", "love", "tim", "yêu thích"],
        "😆": ["😆", "haha", "cười"],
        "😮": ["😮", "wow", "ngạc nhiên"],
        "😢": ["😢", "sad", "buồn"],
        "😠": ["😠", "angry", "phẫn nộ"],
        "👍": ["👍", "like", "thích"]
      };
      const keys = emojiKeywords[normTarget] || [normTarget];

      setTimeout(() => {
        const toolbar = article.querySelector('[role="toolbar"]') || article;
        const reactBtn = toolbar.querySelector(
          '[role="button"][aria-label*="Bày tỏ cảm xúc" i], [role="button"][aria-label*="React" i]'
        );
        if (!reactBtn || reactBtn.closest('[data-inert-contents="true"]')) return;
        reactBtn.click();

        setTimeout(() => {
          const menu =
            document.querySelector('[role="menu"][aria-label*="Cảm xúc" i]') ||
            document.querySelector('[role="menu"][aria-label*="Reaction" i]') ||
            document.querySelector('[role="menu"]');
          const scope = menu || document;
          const items = scope.querySelectorAll('[role="menuitemradio"], [role="button"], button');
          for (const el of items) {
            const label = normalizeEmoji(el.getAttribute("aria-label") || "").toLowerCase();
            const txt = normalizeEmoji(cleanText(el.textContent));
            const img = el.querySelector("img[alt]");
            const imgAlt = normalizeEmoji(img ? img.getAttribute("alt") : "");
            const matched = keys.some(
              (k) =>
                imgAlt === k ||
                txt === k ||
                imgAlt.includes(k) ||
                label.includes(k.toLowerCase())
            );
            if (matched) {
              el.click();
              setTimeout(() => scanMessagesOnly(true), 250);
              break;
            }
          }
        }, 150);
      }, 80);

      return true;
    },

    // Fixed scroll-up: searches DESCENDANTS of [role="log"] for the true overflow-y: auto/scroll viewport
    loadOlderMessages() {
      const log = document.querySelector('[role="main"] [role="log"]');
      if (!log) return false;
      const candidates = [log, ...Array.from(log.querySelectorAll("div"))];
      for (const el of candidates) {
        const st = getComputedStyle(el);
        if ((st.overflowY === "auto" || st.overflowY === "scroll") && el.scrollHeight > el.clientHeight + 20) {
          el.scrollTop = Math.max(0, el.scrollTop - 900);
          setTimeout(() => scanMessagesOnly(true), 450);
          return true;
        }
      }
      return false;
    },

    switchFolder(folder) {
      const nav = document.querySelector('[role="navigation"]');
      if (!nav) return false;
      const map = {
        chats: ["chats", "đoạn chat"],
        marketplace: ["marketplace"],
        requests: ["requests", "tin nhắn đang chờ"],
        archive: ["archive", "kho lưu trữ"]
      };
      const targets = map[folder] || [folder];
      const links = nav.querySelectorAll('a, [role="button"], button');
      for (const el of links) {
        const label = ((el.getAttribute("aria-label") || "") + " " + cleanText(el.textContent)).toLowerCase();
        if (targets.some((t) => label.includes(t))) {
          el.click();
          setTimeout(() => scanNow(true), 280);
          return true;
        }
      }
      return false;
    },

    searchThreads(query) {
      const input = document.querySelector('[role="navigation"] input[role="combobox"], [role="navigation"] input[type="search"]');
      if (!input) return false;
      input.focus();
      const setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, "value").set;
      setter.call(input, query || "");
      input.dispatchEvent(new Event("input", { bubbles: true }));
      if (!query) {
        const exitBtn = document.querySelector('[aria-label*="Thoát chế độ gõ trước" i], [aria-label*="Exit" i]');
        if (exitBtn) exitBtn.click();
      }
      setTimeout(() => scanNow(true), 250);
      return true;
    },

    startCall(video) {
      const main = document.querySelector('[role="main"]');
      if (!main) return false;
      const buttons = main.querySelectorAll('button, [role="button"]');
      for (const btn of buttons) {
        const label = (btn.getAttribute("aria-label") || "").toLowerCase();
        if (video) {
          if (label.includes("video") || label.includes("gọi video")) {
            btn.click();
            return true;
          }
        } else {
          if ((label.includes("audio") || label.includes("thoại") || label.includes("call")) && !label.includes("video")) {
            btn.click();
            return true;
          }
        }
      }
      return false;
    }
  };

  function boot() {
    applyHeadlessClasses(false);
    const observer = new MutationObserver((mutations) => {
      let touchedLog = false;
      let touchedOther = false;
      for (const m of mutations) {
        const target = m.target.nodeType === Node.ELEMENT_NODE ? m.target : m.target.parentElement;
        if (target && target.closest && target.closest('[role="log"]')) {
          touchedLog = true;
        } else {
          touchedOther = true;
        }
      }
      if (touchedLog) scheduleFastLogScan();
      if (touchedOther) scheduleSidebarScan();
    });

    if (document.body) {
      observer.observe(document.body, {
        childList: true,
        subtree: true,
        characterData: true,
        attributes: true,
        attributeFilter: ["aria-current", "aria-expanded", "aria-label"]
      });
    }

    // Watch document.title for instant unread badge updates
    const titleEl = document.querySelector("title");
    if (titleEl) {
      new MutationObserver(() => scheduleSidebarScan()).observe(titleEl, { childList: true });
    }

    scanNow(true);
    setInterval(() => scanNow(false), 4000);
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", boot, { once: true });
  } else {
    boot();
  }
})();
