// DOM actions for text entry, send button selection, and send acknowledgement.
  const SEND_BUTTON_LABEL_RE = /^(gửi|send|nhấn để gửi|press enter to send)$/i;
  let sendQueue = [];
  let isSendingText = false;
  let activeFileSend = null;

  function findComposerRegion(box) {
    if (box) {
      const closest = box.closest(META_SELECTORS.region);
      if (closest) return closest;
    }
    const regions = document.querySelectorAll(META_SELECTORS.main_region);
    return regions[regions.length - 1] || null;
  }

  function findEnabledSendButton(composer) {
    if (!composer) return null;
    const sendCandidates = composer.querySelectorAll(META_SELECTORS.button);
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
    const {rawText, threadId, messageId, replyRequestID, resolve} = sendQueue.shift();
    const valid = () => extractThreadId(location.pathname) === threadId &&
      replyMatches(threadId, messageId, replyRequestID);

    const finishItem = (ok = false) => {
      resolve(ok);
      isSendingText = false;
      if (sendQueue.length > 0) {
        setTimeout(processSendQueue, 20);
      }
    };

    const box =
      document.querySelector(META_SELECTORS.main_textbox) ||
      document.querySelector(META_SELECTORS.main_textbox_2);
    if (!box || !valid()) {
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
      if (!box.isConnected || !valid()) return finishItem();
      const composer = findComposerRegion(box);
      const sendBtn = findEnabledSendButton(composer);
      if (sendBtn) {
        sendBtn.click();
      } else {
        dispatchEnterToElement(box);
      }

      const startedAt = Date.now();

      const waitUntilCleared = () => {
        const elapsed = Date.now() - startedAt;
        if (cleanText(box.textContent).length === 0) {
          setTimeout(() => scanMessagesOnly(true), 150);
          setTimeout(() => scanMessagesOnly(true), 450);
          setTimeout(() => scanMessagesOnly(true), 900);
          if (messageId) clearPreparedReply(replyRequestID, false);
          finishItem(true);
          return;
        }
        // A send button click is already the send action. Retrying with Enter
        // while React is updating the composer can submit the same text twice.
        if (elapsed >= 1000) {
          setTimeout(() => scanMessagesOnly(true), 200);
          finishItem();
          return;
        }
        setTimeout(waitUntilCleared, 25);
      };
      setTimeout(waitUntilCleared, 25);
    }, 35);
  }
