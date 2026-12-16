// DOM actions for text entry, send button selection, and send acknowledgement.
  const SEND_BUTTON_LABEL_RE = /^(gửi(\s+tin\s+nhắn)?|send(\s+message)?|nhấn(\s+enter)?\s+để\s+gửi|press\s+enter\s+to\s+send)$/i;
  let sendQueue = [];
  let isSendingText = false;
  let activeFileSend = null;
  let lastSendDiagnostics = { reason: "none", url: "", hasBox: false, sendBtnFound: false, recovered: false };

  function queryComposerBox() {
    return (
      document.querySelector(META_SELECTORS.main_textbox) ||
      document.querySelector(META_SELECTORS.main_textbox_2)
    );
  }

  function isThreadActiveForSend(threadId) {
    if (!threadId) return false;
    const urlThreadId = extractThreadId(location.pathname);
    if (urlThreadId) return urlThreadId === threadId;
    const navActive = document.querySelector('[role="navigation"] [role="grid"] a[aria-current="page"]');
    const navThreadId = extractThreadId(navActive?.getAttribute("href") || "");
    if (navThreadId) return navThreadId === threadId;
    const headerThreadId = typeof scrapeActiveHeader === "function" ? scrapeActiveHeader()?.threadId : "";
    return headerThreadId === threadId;
  }

  function recordSendDiagnostic(reason, extra = {}) {
    lastSendDiagnostics = {
      reason,
      url: location.pathname || "",
      hasBox: Boolean(queryComposerBox()),
      sendBtnFound: false,
      recovered: false,
      ...extra
    };
  }

  function findComposerRegion(box) {
    if (box) {
      const closest = box.closest(META_SELECTORS.region);
      if (closest) return closest;
    }
    const regions = document.querySelectorAll(META_SELECTORS.main_region);
    return regions[regions.length - 1] || null;
  }

  function findEnabledSendButtonInRoot(root) {
    if (!root) return null;
    const sendCandidates = root.querySelectorAll(META_SELECTORS.button);
    for (const btn of sendCandidates) {
      const svgLabel = btn.querySelector("svg[aria-label]")?.getAttribute("aria-label") || "";
      const label = cleanText(
        btn.getAttribute("aria-label") ||
        btn.getAttribute("title") ||
        svgLabel ||
        btn.textContent ||
        ""
      );
      const isDisabled =
        btn.disabled ||
        btn.getAttribute("aria-disabled") === "true";
      if (!isDisabled && SEND_BUTTON_LABEL_RE.test(label)) {
        return btn;
      }
    }
    return null;
  }

  function findEnabledSendButton(composer, box) {
    return (
      findEnabledSendButtonInRoot(composer) ||
      findEnabledSendButtonInRoot(box?.closest(META_SELECTORS.main)) ||
      findEnabledSendButtonInRoot(document.querySelector(META_SELECTORS.main))
    );
  }

  function focusComposerBox(box, activateEvents = false) {
    if (!box) return;
    if (activateEvents) {
      try {
        box.dispatchEvent(new MouseEvent("mousedown", { bubbles: true, cancelable: true }));
        box.dispatchEvent(new MouseEvent("mouseup", { bubbles: true, cancelable: true }));
        box.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true }));
      } catch (_) {}
    }
    try {
      box.focus({ preventScroll: true });
    } catch (_) {
      box.focus();
    }
    if (activateEvents) {
      try {
        box.dispatchEvent(new FocusEvent("focusin", { bubbles: true }));
      } catch (_) {}
    }
  }

  function placeCaretAtEnd(box) {
    const sel = window.getSelection();
    if (!sel || !box) return;
    let target = box;
    while (target.lastElementChild && target.lastElementChild.tagName !== "BR") {
      target = target.lastElementChild;
    }
    const range = document.createRange();
    range.selectNodeContents(target);
    const isOnlyBr =
      target.childNodes.length === 1 &&
      target.firstChild &&
      target.firstChild.nodeName === "BR";
    range.collapse(isOnlyBr);
    sel.removeAllRanges();
    sel.addRange(range);
  }

  function dispatchShiftEnter(box) {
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

  function waitForCondition(predicate, timeoutMs, intervalMs = 15) {
    return new Promise((resolve) => {
      if (predicate()) {
        resolve(true);
        return;
      }
      const deadline = Date.now() + timeoutMs;
      const tick = () => {
        if (predicate()) {
          resolve(true);
          return;
        }
        if (Date.now() >= deadline) {
          resolve(false);
          return;
        }
        setTimeout(tick, intervalMs);
      };
      setTimeout(tick, intervalMs);
    });
  }

  function hasInsertedContent(box) {
    if (!box) return false;
    if (cleanText(box.textContent).length > 0) return true;
    const composer = findComposerRegion(box);
    return Boolean(findEnabledSendButton(composer, box));
  }

  async function clearBoxTextAsync(box) {
    const sel = window.getSelection();
    if (!sel || !box) return;
    if (cleanText(box.textContent).length > 0) {
      const selectAllRange = document.createRange();
      selectAllRange.selectNodeContents(box);
      sel.removeAllRanges();
      sel.addRange(selectAllRange);
      document.execCommand("delete", false, null);
      await waitForCondition(() => !box.isConnected || cleanText(box.textContent).length === 0, 100, 15);
    }
    placeCaretAtEnd(box);
  }

  function insertViaExecCommand(box, rawText) {
    let anyOk = false;
    const lines = rawText.split("\n");
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].length > 0) {
        if (document.execCommand("insertText", false, lines[i])) {
          anyOk = true;
        }
      }
      if (i < lines.length - 1) {
        dispatchShiftEnter(box);
      }
    }
    return anyOk;
  }

  function dispatchPasteText(box, rawText) {
    try {
      const dt = new DataTransfer();
      dt.setData("text/plain", rawText);
      box.dispatchEvent(
        new ClipboardEvent("paste", {
          clipboardData: dt,
          bubbles: true,
          cancelable: true
        })
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  function dispatchBeforeInputText(box, rawText) {
    if (typeof InputEvent !== "function") return false;
    const lines = rawText.split("\n");
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].length > 0) {
        box.dispatchEvent(
          new InputEvent("beforeinput", {
            inputType: "insertText",
            data: lines[i],
            bubbles: true,
            cancelable: true
          })
        );
      }
      if (i < lines.length - 1) {
        dispatchShiftEnter(box);
      }
    }
    return true;
  }

  async function insertViaPasteOrBeforeInputAsync(box, rawText) {
    await clearBoxTextAsync(box);
    dispatchPasteText(box, rawText);
    if (await waitForCondition(() => hasInsertedContent(box), 220, 15)) {
      return true;
    }

    placeCaretAtEnd(box);
    dispatchBeforeInputText(box, rawText);
    if (await waitForCondition(() => hasInsertedContent(box), 220, 15)) {
      return true;
    }

    placeCaretAtEnd(box);
    insertViaExecCommand(box, rawText);
    return waitForCondition(() => hasInsertedContent(box), 220, 15);
  }

  async function insertTextIntoBoxAsync(box, rawText) {
    await clearBoxTextAsync(box);
    const execOk = insertViaExecCommand(box, rawText);
    if (cleanText(rawText).length === 0) {
      return { inserted: true, execOk };
    }
    // Lexical calls preventDefault() on beforeinput and flushes DOM asynchronously; wait before checking.
    if (await waitForCondition(() => hasInsertedContent(box), 250, 15)) {
      return { inserted: true, execOk };
    }

    const fallbackInserted = await insertViaPasteOrBeforeInputAsync(box, rawText);
    return { inserted: fallbackInserted, execOk };
  }

  function dispatchEnterToElement(el) {
    if (!el) return;
    focusComposerBox(el);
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
    const valid = () => isThreadActiveForSend(threadId) &&
      replyMatches(threadId, messageId, replyRequestID);

    const finishItem = (ok = false, reason = ok ? "ok" : "unknown", extra = {}) => {
      recordSendDiagnostic(reason, extra);
      resolve(ok);
      isSendingText = false;
      if (sendQueue.length > 0) {
        setTimeout(processSendQueue, 20);
      }
    };

    (async () => {
      let box = queryComposerBox();
      if (!box) {
        finishItem(false, "noBox");
        return;
      }
      if (!valid()) {
        finishItem(false, !isThreadActiveForSend(threadId) ? "threadMismatch" : "replyMismatch");
        return;
      }

      // Focus directly via DOM focus() + pointer/focusin events to wake untouched Lexical editors
      focusComposerBox(box, true);
      placeCaretAtEnd(box);

      // Yield briefly so Lexical's focus and selectionchange listeners settle before inserting text
      await new Promise((r) => setTimeout(r, 30));

      if (!box.isConnected) box = queryComposerBox();
      if (!box) return finishItem(false, "boxDetached");
      if (!valid()) {
        return finishItem(false, !isThreadActiveForSend(threadId) ? "threadMismatch" : "replyMismatch");
      }

      focusComposerBox(box, false);
      const activeMatch = document.activeElement === box;
      const { inserted, execOk } = await insertTextIntoBoxAsync(box, rawText);

      if (!box.isConnected) box = queryComposerBox();
      if (!box) return finishItem(false, "boxDetached", { execOk, activeMatch });

      if (cleanText(rawText).length > 0 && !inserted) {
        finishItem(false, "insertEmpty", { execOk, activeMatch });
        return;
      }

      let recoveredLexical = false;
      const findSendBtnNow = () => {
        if (!box.isConnected) box = queryComposerBox();
        if (!box) return null;
        return findEnabledSendButton(findComposerRegion(box), box);
      };

      await waitForCondition(() => Boolean(findSendBtnNow()), 220, 20);
      let sendBtn = findSendBtnNow();

      if (!sendBtn && cleanText(rawText).length > 0) {
        // Send button did not mount: perform a 1-shot self-healing re-insert via paste/beforeinput
        recoveredLexical = true;
        if (!box.isConnected) box = queryComposerBox();
        if (!box) return finishItem(false, "boxDetached", { execOk, activeMatch, recovered: true });
        focusComposerBox(box, true);
        await insertViaPasteOrBeforeInputAsync(box, rawText);
        await waitForCondition(() => Boolean(findSendBtnNow()), 250, 20);
        sendBtn = findSendBtnNow();
      }

      if (!box || !valid()) {
        return finishItem(false, !isThreadActiveForSend(threadId) ? "threadMismatch" : "replyMismatch", {
          execOk,
          activeMatch,
          recovered: recoveredLexical
        });
      }

      const usedSendBtn = Boolean(sendBtn);
      if (sendBtn) {
        sendBtn.click();
      } else {
        dispatchEnterToElement(box);
      }

      const cleared = await waitForCondition(() => {
        if (!box.isConnected) box = queryComposerBox();
        return !box || cleanText(box.textContent).length === 0;
      }, 1800, 25);

      if (cleared) {
        setTimeout(() => scanMessagesOnly(true), 150);
        setTimeout(() => scanMessagesOnly(true), 450);
        setTimeout(() => scanMessagesOnly(true), 900);
        if (messageId) clearPreparedReply(replyRequestID, false);
        finishItem(true, "ok", { execOk, activeMatch, sendBtnFound: usedSendBtn, recovered: recoveredLexical });
      } else {
        setTimeout(() => scanMessagesOnly(true), 200);
        finishItem(false, "submitTimeout", { execOk, activeMatch, sendBtnFound: usedSendBtn, recovered: recoveredLexical });
      }
    })();
  }
