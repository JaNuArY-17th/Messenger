// DOM backed actions for auth, navigation, conversation, and composer.
  let activeHistoryRequest = null;
  let activeThreadLoadRequest = null;
  let threadSelectionGeneration = 0;

  // Collapse Messenger's optional details drawer so the headless page layout remains stable.
  function autoCollapseRightDrawer() {
    if (!headlessMode) return;
    try {
      const main = document.querySelector(META_SELECTORS.main);
      if (!main) return;
      const expandedInfoBtn = main.querySelector(
        META_SELECTORS.expanded_thread_info_button
      );
      if (expandedInfoBtn) {
        expandedInfoBtn.click();
      }
    } catch (_) {}
  }

// Commands exposed to native Swift through the bridge.
// Concatenated in order inside the shared bridge closure.
  function setNativeInputValue(el, value) {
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
  }

  const ACTION_DOM_ADAPTER = {
    setUltraLite(ultraLite) {
      ultraLiteMode = !!ultraLite;
      applyHeadlessClasses();
    },

    submitLogin(email, password) {
      const emailInput = document.querySelector(META_SELECTORS.input_name_email_2);
      const passInput = document.querySelector(META_SELECTORS.input_name_pass_2);
      if (!emailInput && !passInput) return false;

      if (emailInput) setNativeInputValue(emailInput, email);
      if (passInput) setNativeInputValue(passInput, password);

      const submitBtn =
        document.querySelector(META_SELECTORS.button_name_login) ||
        document.querySelector(META_SELECTORS.login_button_legacy_id) ||
        document.querySelector(META_SELECTORS.button_type_submit) ||
        document.querySelector(META_SELECTORS.input_type_submit) ||
        Array.from(document.querySelectorAll(META_SELECTORS.auth_button_candidates)).find((el) => {
          if (isVisuallyHidden(el)) return false;
          const t = cleanText(el.textContent || el.getAttribute("aria-label") || "");
          return /^(log in|sign in|đăng nhập|continue|tiếp tục)$/i.test(t);
        });

      setTimeout(() => {
        if (submitBtn) {
          submitBtn.click();
        } else {
          const form = (passInput && passInput.closest(META_SELECTORS.form)) || (emailInput && emailInput.closest(META_SELECTORS.form));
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
          setNativeInputValue(tfInputs.digitInputs[i], chars[i]);
          lastInput = tfInputs.digitInputs[i];
        }
      } else if (tfInputs.singleInput) {
        setNativeInputValue(tfInputs.singleInput, cleanCode);
        lastInput = tfInputs.singleInput;
      } else {
        return false;
      }

      setTimeout(() => {
        const submitBtn =
          document.querySelector(META_SELECTORS.button_type_submit) ||
          document.querySelector(META_SELECTORS.input_type_submit) ||
          document.querySelector(META_SELECTORS.checkpoint_submit_button) ||
          Array.from(document.querySelectorAll(META_SELECTORS.button)).find((el) => {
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
        document.querySelector(META_SELECTORS.main),
        document.querySelector(META_SELECTORS.navigation)
      ].filter(Boolean);

      for (const root of roots) {
        const candidates = Array.from(root.querySelectorAll(META_SELECTORS.button_or_role_button_or_link));
        for (const el of candidates) {
          if (isVisuallyHidden(el)) continue;
          if (el.closest(META_SELECTORS.textbox)) continue;
          const label = cleanText(el.getAttribute("aria-label") || el.textContent || "");
          if (!label || !restoreBtnPattern.test(label)) continue;
          el.click();
          scheduleAuthRescans();
          return true;
        }
      }

      const settingsBtn = Array.from(
        document.querySelectorAll(
          META_SELECTORS.settings_help_buttons
        )
      ).find((el) => !isVisuallyHidden(el));

      if (settingsBtn) {
        settingsBtn.click();
        setTimeout(() => {
          const privacyItem = Array.from(document.querySelectorAll(META_SELECTORS.menuitem)).find((el) => {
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
            const e2eeItem = Array.from(document.querySelectorAll(META_SELECTORS.menuitem)).find((el) => {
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
                document.querySelectorAll(META_SELECTORS.button_menuitem)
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
        Array.from(document.querySelectorAll(META_SELECTORS.dialog)).find(
          (d) => !isVisuallyHidden(d)
        ) ||
        document;

      const controls = Array.from(
        openDialog.querySelectorAll(META_SELECTORS.button_tab_radio)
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
            document.querySelectorAll(META_SELECTORS.dialog_dialog_button_dialog_button)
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
          setNativeInputValue(pinInfo.digitInputs[i], chars[i]);
          lastInput = pinInfo.digitInputs[i];
        }
      } else if (pinInfo.singleInput) {
        const inputEl = pinInfo.singleInput;
        inputEl.focus();
        setNativeInputValue(inputEl, "");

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

        setNativeInputValue(inputEl, cleanPin);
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
          scope.querySelector(META_SELECTORS.button_type_submit) ||
          Array.from(scope.querySelectorAll(META_SELECTORS.button)).find((el) => {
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
      activeHistoryRequest = null;
      activeThreadLoadRequest = null;
      const gen = ++threadSelectionGeneration;
      const scheduleSelectionScans = () => {
        scanMessagesOnly(true);
        for (const delay of [150, 500, 1200, 2200]) {
          setTimeout(() => {
            if (threadSelectionGeneration === gen) scanNow(true);
          }, delay);
        }
      };
      const grid = document.querySelector(META_SELECTORS.navigation_grid);
      if (grid) {
        const targetId = extractThreadId(href);
        const links = grid.querySelectorAll(META_SELECTORS.a_href_t);
        for (const a of links) {
          if (a.getAttribute("href") === href || (targetId && extractThreadId(a.getAttribute("href")) === targetId)) {
            const hasSnippet = Array.from(a.querySelectorAll(META_SELECTORS.span_dir_auto)).filter((el) => {
              if (el.closest(META_SELECTORS.abbr) || el.querySelector(META_SELECTORS.abbr)) return false;
              if (el.getAttribute("aria-hidden") === "true") return false;
              if (el.parentElement && el.parentElement.closest(META_SELECTORS.span_dir_auto)) return false;
              const txt = extractTextWithEmoji(el);
              return txt.length > 0 && txt !== "·";
            }).length >= 2;
            if (!hasSnippet) {
              try {
                window.dispatchEvent(new Event("focus"));
                document.dispatchEvent(new Event("visibilitychange"));
              } catch (_) {}
            }
            a.click();
            scheduleSelectionScans();
            return true;
          }
        }
      }
      if (href && href.startsWith("/")) {
        if (typeof LIGHTSPEED_ADAPTER !== "undefined" && LIGHTSPEED_ADAPTER.navigateSPA(href)) {
          scheduleSelectionScans();
          return true;
        }
        location.assign("https://www.messenger.com" + href);
        return true;
      }
      return false;
    },

    selectSearchResult(index) {
      const listbox = document.querySelector(META_SELECTORS.listbox);
      if (!listbox) return false;
      const options = listbox.querySelectorAll(META_SELECTORS.option);
      const opt = options[index];
      if (!opt) return false;
      const clickable = opt.querySelector(META_SELECTORS.link_button) || opt;
      clickable.click();
      setTimeout(() => scanNow(true), 250);
      setTimeout(() => scanNow(true), 600);
      return true;
    },

    sendText(text, threadId, messageId, requestId, replyRequestID) {
      const box = queryComposerBox();
      if (!box) {
        recordSendDiagnostic("noBox");
        return false;
      }

      if (!threadId || !isThreadActiveForSend(threadId)) {
        recordSendDiagnostic("threadMismatch");
        return false;
      }
      if (!replyMatches(threadId, messageId, replyRequestID)) {
        recordSendDiagnostic("replyMismatch");
        return false;
      }
      return new Promise(resolve => {
        sendQueue.push({rawText: String(text), threadId, messageId, requestID: requestId, replyRequestID, resolve});
        processSendQueue();
      });
    },

    sendQuickReaction() {
      const regions = document.querySelectorAll(META_SELECTORS.main_region);
      const composer = regions[regions.length - 1];
      if (!composer) return false;
      const buttons = composer.querySelectorAll(META_SELECTORS.button);
      const lastBtn = buttons[buttons.length - 1];
      if (lastBtn) {
        lastBtn.click();
        setTimeout(() => scanMessagesOnly(true), 200);
        return true;
      }
      return false;
    },

    sendFile(base64, filename, mimeType) {
      if (activeFileSend) return false;
      const input = document.querySelector(META_SELECTORS.main_file_input);
      if (!input) return false;

      const requestId = `${Date.now()}-${Math.random().toString(36).slice(2)}`;
      activeFileSend = requestId;
      const finish = () => {
        if (activeFileSend === requestId) activeFileSend = null;
      };

      const binary = atob(base64);
      const bytes = new Uint8Array(binary.length);
      for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
      const file = new File([bytes], filename, { type: mimeType || "application/octet-stream" });

      const dt = new DataTransfer();
      dt.items.add(file);
      input.files = dt.files;
      input.dispatchEvent(new Event("change", { bubbles: true }));

      let attempts = 0;
      const maxAttempts = 16;
      const pollSendFile = () => {
        if (activeFileSend !== requestId) return;
        attempts += 1;
        const box =
          document.querySelector(META_SELECTORS.main_textbox) ||
          document.querySelector(META_SELECTORS.main_textbox_2);
        const composer = findComposerRegion(box);
        const sendBtn = findEnabledSendButton(composer);

        if (sendBtn) {
          sendBtn.click();
          setTimeout(() => scanMessagesOnly(true), 300);
          setTimeout(() => scanMessagesOnly(true), 800);
          setTimeout(() => {
            post({ type: "fileSendState", status: "submitted" });
            finish();
          }, 1500);
          return;
        }

        if (attempts >= maxAttempts) {
          post({ type: "fileSendState", status: "failed", error: "Messenger did not show its send button. The attachment is still in the composer. Check it before trying again." });
          finish();
          return;
        }

        setTimeout(pollSendFile, 150);
      };

      setTimeout(pollSendFile, 150);
      return requestId;
    },

    // Scoped strictly to article/row toolbar so we NEVER hit inert buttons on other rows
    async replyToMessage(messageID, threadID, requestID) {
      const result = status => ({requestID, threadID, messageID, status});
      if (!requestID || !messageID || !threadID) return result("bridgeError");
      if (extractThreadId(location.pathname) !== threadID) return result("wrongThread");
      if (isSendingText) return result("busy");

      clearPreparedReply();
      const generation = replyGeneration;
      activeReplyRequestID = requestID;
      const isCurrent = () => generation === replyGeneration && activeReplyRequestID === requestID &&
        extractThreadId(location.pathname) === threadID;
      const fail = status => {
        if (activeReplyRequestID === requestID) clearPreparedReply(requestID);
        return result(status);
      };
      for (let i = 0; i < 20 && replyBannerButton() && isCurrent(); i++) {
        await new Promise(resolve => setTimeout(resolve, 60));
      }
      if (!isCurrent()) return result("cancelled");
      if (replyBannerButton()) return fail("bannerNotConfirmed");
      const located = await locateReplyTarget(messageID, threadID, generation, requestID);
      if (located.status !== "found") return located.status === "cancelled" ? result("cancelled") : fail(located.status);

      const diagnostics = {toolbar: false, blocked: false, missing: 0, remounts: 0};
      let previous = located.article;
      const deadline = Date.now() + 2500;
      for (let attempt = 0; attempt < 30; attempt++) {
        if (!isCurrent()) return result("cancelled");
        const article = findMessageArticle(messageID, threadID);
        if (article && (article !== previous || attempt % 3 === 0)) {
          hoverArticle(messageID, threadID, { scroll: false });
        }
        previous = article;
        await new Promise(resolve => setTimeout(resolve, 80));
        if (!isCurrent()) return result("cancelled");
        const currentArticle = findMessageArticle(messageID, threadID);
        if (!currentArticle) diagnostics.missing++;
        else if (currentArticle !== article) diagnostics.remounts++;
        const replyBtn = currentArticle && resolveReplyControl(currentArticle, diagnostics);
        if (replyBtn && replyBtn.isConnected && findMessageArticle(messageID, threadID) === currentArticle) {
          replyBtn.click();
          let visibleSamples = 0;
          for (let i = 0; i < 20; i++) {
            await new Promise(resolve => setTimeout(resolve, 65));
            if (!isCurrent()) return result("cancelled");
            const button = replyBannerButton();
            if (button) {
              visibleSamples++;
              if (visibleSamples >= 2) {
                preparedReply = {requestID, threadID, messageID};
                return result("prepared");
              }
            } else {
              visibleSamples = 0;
            }
          }
          return fail("bannerNotConfirmed");
        }
        if (Date.now() >= deadline) break;
      }
      const status = findMessageArticle(messageID, threadID) ? "replyActionNotFound" : "targetNotFound";
      return {...fail(status), diagnostics};
    },

    // Exact cancel button in sibling banner before composer region
    cancelReply(requestID) {
      return clearPreparedReply(requestID);
    },

    // Fixed React: scoped to article toolbar, normalizes U+FE0F variation selector on <img alt="❤">
    reactToMessage(messageId, threadId, emoji) {
      const article = hoverArticle(messageId, threadId);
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
        if (findMessageArticle(messageId, threadId) !== article) return;
        const toolbar = article.querySelector(META_SELECTORS.toolbar) || article;
        const reactBtn = Array.from(toolbar.querySelectorAll(META_SELECTORS.button_or_aria_control))
          .find(button => /react|bày tỏ cảm xúc|thêm cảm xúc|add reaction/i.test(
            `${button.getAttribute("aria-label") || ""} ${button.getAttribute("title") || ""} ${cleanText(button.textContent)}`
          ));
        if (!reactBtn || reactBtn.closest(META_SELECTORS.inert_contents)) return;
        reactBtn.click();

        setTimeout(() => {
          if (extractThreadId(location.pathname) !== threadId) return;
          const menu =
            document.querySelector(META_SELECTORS.menu) ||
            document.querySelector(META_SELECTORS.menu_2) ||
            document.querySelector(META_SELECTORS.menu_3);
          const scope = menu || document;
          const items = scope.querySelectorAll(META_SELECTORS.menuitemradio_button);
          let clickedQuick = false;
          for (const el of items) {
            const label = normalizeEmoji(el.getAttribute("aria-label") || "").toLowerCase();
            const txt = normalizeEmoji(cleanText(el.textContent));
            const img = el.querySelector(META_SELECTORS.img_2);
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
              clickedQuick = true;
              setTimeout(() => scanMessagesOnly(true), 250);
              break;
            }
          }

          if (!clickedQuick) {
            const moreBtn = Array.from(scope.querySelectorAll(META_SELECTORS.button_or_aria_control))
              .find(btn =>
                /more|khác|thêm|add/i.test(`${btn.getAttribute("aria-label") || ""} ${btn.getAttribute("title") || ""}`) &&
                !btn.hasAttribute("aria-checked")
              );
            if (moreBtn) {
              moreBtn.click();
              setTimeout(() => {
                if (extractThreadId(location.pathname) !== threadId) return;
                const pickerButtons = document.querySelectorAll('[role="dialog"] button, [role="grid"] button, [role="listbox"] button, [role="menu"] button');
                for (const btn of pickerButtons) {
                  const img = btn.querySelector(META_SELECTORS.img_2);
                  const alt = normalizeEmoji(img ? img.getAttribute("alt") : "");
                  const txt = normalizeEmoji(cleanText(btn.textContent));
                  if (alt === normTarget || txt === normTarget) {
                    btn.click();
                    setTimeout(() => scanMessagesOnly(true), 250);
                    break;
                  }
                }
              }, 180);
            }
          }
        }, 150);
      }, 80);

      return true;
    },

    async fetchReactionDetails(messageId, threadId) {
      const fail = status => ({ status, itemsJSON: "[]" });
      if (extractThreadId(location.pathname) !== threadId) return fail("cancelled");
      if (typeof LIGHTSPEED_ADAPTER !== "undefined" && LIGHTSPEED_ADAPTER.isReady()) {
        try {
          const lsItems = await LIGHTSPEED_ADAPTER.queryReactionDetails(threadId, messageId);
          if (Array.isArray(lsItems) && lsItems.length > 0) {
            return { status: "ok", itemsJSON: JSON.stringify(lsItems) };
          }
        } catch (_) {}
      }
      const article = findMessageArticle(messageId, threadId);
      if (!article) return fail("missing");

      const btns = Array.from(article.querySelectorAll(META_SELECTORS.reaction_count_buttons))
        .filter(btn => !btn.closest(META_SELECTORS.toolbar));
      if (!btns.length) return fail("missing");

      const beforeDialogs = new Set(Array.from(document.querySelectorAll(META_SELECTORS.dialog)));
      btns[0].click();

      const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
      const deadline = Date.now() + 1600;
      let dialog = null;

      while (Date.now() < deadline) {
        await delay(60);
        if (extractThreadId(location.pathname) !== threadId) break;
        const dialogs = Array.from(document.querySelectorAll(META_SELECTORS.dialog));
        dialog = dialogs.find(d => !beforeDialogs.has(d))
          || dialogs.find(d =>
            /cảm xúc|reaction/i.test(d.getAttribute("aria-label") || cleanText(d.textContent).slice(0, 80)) &&
            d.querySelector('[role="tab"], img[src]')
          );
        if (dialog && dialog.querySelectorAll('img[src], svg image, [role="listitem"], [role="row"]').length > 0) {
          await delay(90);
          break;
        }
      }

      if (!dialog) return fail("unavailable");

      const items = [];
      const seen = new Set();
      try {
        const candidateRows = Array.from(
          dialog.querySelectorAll('[role="listitem"], [role="row"], [role="button"], a[href]')
        ).filter(el => {
          if (el.closest('[role="tablist"]') || el.getAttribute("role") === "tab") return false;
          const label = (el.getAttribute("aria-label") || "").toLowerCase();
          if (label.includes("đóng") || label.includes("close")) return false;
          return Boolean(el.querySelector(META_SELECTORS.avatar_images) || el.querySelector('img'));
        });

        for (const row of candidateRows) {
          const imgs = Array.from(row.querySelectorAll('img, svg image'));
          let emoji = "";
          let avatarURL = null;
          for (const img of imgs) {
            const alt = cleanText(img.getAttribute("alt"));
            const src = img.currentSrc || img.getAttribute("src") ||
              img.getAttribute("href") || img.getAttribute("xlink:href") || "";
            if (isEmojiLike(alt)) {
              emoji = alt;
            } else if (!avatarURL && src && !src.startsWith("data:image/svg")) {
              avatarURL = src;
            }
          }
          if (!emoji) {
            const match = cleanText(row.textContent).match(/\p{Extended_Pictographic}/u);
            if (match) emoji = match[0];
          }
          if (!emoji) continue;

          const spans = Array.from(row.querySelectorAll(META_SELECTORS.span_dir_auto))
            .map(el => cleanText(el.textContent))
            .filter(t => t && t !== emoji && !/^\d+$/.test(t));
          const reactorName = spans[0] || "";
          if (!reactorName) continue;

          const subtitle = spans.length > 1 ? spans[1] : null;
          const canRemove = Boolean(subtitle && /gỡ|remove/i.test(subtitle));
          const link = row.tagName === "A" ? row : row.querySelector('a[href]');
          const profileHref = link ? link.getAttribute("href") : null;

          const dedupKey = `${reactorName}|${emoji}`;
          if (seen.has(dedupKey)) continue;
          seen.add(dedupKey);

          items.push({
            id: `${items.length}_${reactorName}_${emoji}`,
            reactorName,
            avatarURL,
            emoji,
            subtitle,
            profileHref,
            canRemove
          });
        }
      } finally {
        const closeBtn = Array.from(dialog.querySelectorAll(META_SELECTORS.button_or_aria_control))
          .find(btn => /đóng|close/i.test(`${btn.getAttribute("aria-label") || ""} ${btn.getAttribute("title") || ""}`));
        if (closeBtn) {
          closeBtn.click();
        } else {
          dialog.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", code: "Escape", bubbles: true }));
        }
      }

      return {
        status: items.length ? "loaded" : "empty",
        itemsJSON: JSON.stringify(items)
      };
    },

    async loadOlderMessages(requestId, threadId, oldestKnownId) {
      let geometry = "";
      let added = 0;
      let beforeCount = 0;
      let afterCount = 0;
      let boundaryIndex = -1;
      let messagesJSON = "[]";
      const result = status => ({
        requestId, threadId, status, geometry, added: String(added),
        beforeCount: String(beforeCount), afterCount: String(afterCount),
        boundaryIndex: String(boundaryIndex), messagesJSON
      });
      if (extractThreadId(location.pathname) !== threadId) return result("cancelled");
      activeHistoryRequest = requestId;
      const current = () => activeHistoryRequest === requestId &&
        extractThreadId(location.pathname) === threadId;
      const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
      const deadline = Date.now() + 9000;

      // Lightspeed ReStore pagination:
      // 1) Immediately return older messages already cached in ReStore beyond the initial 80-message window.
      // 2) If ReStore stops at oldestKnownId, scroll the hidden Messenger viewport to trigger E2EE history sync
      //    into ReStore, then read back Lightspeed rows (matching canonical Lightspeed message IDs).
      const useLightspeed = typeof LIGHTSPEED_ADAPTER !== "undefined" && LIGHTSPEED_ADAPTER.isReady();
      if (useLightspeed) {
        const readLightspeedWindow = async () => {
          const res = await LIGHTSPEED_ADAPTER.queryMessages(threadId, { limit: 10000 });
          if (!res || !Array.isArray(res.messages) || !res.messages.length) return [];
          return await hydrateLightspeedMessages(res.messages);
        };

        const initialLs = await readLightspeedWindow();
        beforeCount = initialLs.length;
        const initialBoundary = initialLs.findIndex(m => m.id === oldestKnownId);
        if (initialBoundary > 0) {
          // Return up to 60 older messages before oldestKnownId + the boundary slice so Swift merges cleanly.
          const sliceStart = Math.max(0, initialBoundary - 60);
          const page = initialLs.slice(sliceStart);
          added = initialBoundary - sliceStart;
          afterCount = page.length;
          boundaryIndex = initialBoundary - sliceStart;
          messagesJSON = JSON.stringify(page);
          return result("loaded");
        }

        // Only stay on the Lightspeed scroll-trigger path if oldestKnownId is a Lightspeed ID (found at 0)
        // or ReStore has messages for this thread; otherwise fall through to DOM scraper.
        if (initialBoundary === 0) {
          let lastCount = initialLs.length;
          let stableSamples = 0;
          let lastEdgeNudgeAt = 0;
          while (current() && Date.now() < deadline) {
            const log = document.querySelector(META_SELECTORS.main_log);
            const owner = log && messageScrollOwner(log);
            if (!owner) return result("noViewport");

            const extent = Math.max(0, owner.scrollHeight - owner.clientHeight);
            const reverse = owner.scrollTop < -1 || getComputedStyle(owner).flexDirection === "column-reverse";
            const historyEdge = reverse ? -extent : 0;
            const from = owner.scrollTop;
            const distance = Math.abs(from - historyEdge);
            geometry = `LS ${owner.tagName} ${owner.clientHeight}/${owner.scrollHeight}, offset ${Math.round(from)} to ${historyEdge}`;
            if (distance > 1) {
              owner.scrollTop = from + Math.sign(historyEdge - from) * Math.min(distance, Math.max(owner.clientHeight * 0.6, 200));
            } else if (extent > 1 && Date.now() - lastEdgeNudgeAt >= 650) {
              lastEdgeNudgeAt = Date.now();
              owner.scrollTop = historyEdge + (reverse ? 1 : 1) * Math.min(24, extent);
              await delay(50);
              if (!current()) return result("cancelled");
              if (owner.isConnected) owner.scrollTop = historyEdge;
            }

            await delay(280);
            if (!current()) return result("cancelled");

            const latestLs = await readLightspeedWindow();
            afterCount = latestLs.length;
            boundaryIndex = latestLs.findIndex(m => m.id === oldestKnownId);
            if (boundaryIndex > 0) {
              const sliceStart = Math.max(0, boundaryIndex - 60);
              const page = latestLs.slice(sliceStart);
              added = boundaryIndex - sliceStart;
              boundaryIndex = boundaryIndex - sliceStart;
              messagesJSON = JSON.stringify(page);
              return result("loaded");
            }

            if (latestLs.length === lastCount) {
              stableSamples += 1;
            } else {
              lastCount = latestLs.length;
              stableSamples = 0;
            }
            if (extent <= 1 && boundaryIndex === 0 && stableSamples >= 5) {
              return result("exhausted");
            }
          }
          return result(current() ? "noChange" : "cancelled");
        }
      }

      let previousIDs = null;
      let stableSamples = 0;
      let lastEdgeNudgeAt = 0;
      const initialMessages = scrapeMessages() ?? [];
      beforeCount = initialMessages.length;
      let previousMessages = initialMessages;
      let accumulatedMessages = initialMessages;
      while (current() && Date.now() < deadline) {
        const log = document.querySelector(META_SELECTORS.main_log);
        const owner = log && messageScrollOwner(log);
        if (!owner) return result("noViewport");

        const extent = Math.max(0, owner.scrollHeight - owner.clientHeight);
        const reverse = owner.scrollTop < -1 || getComputedStyle(owner).flexDirection === "column-reverse";
        const historyEdge = reverse ? -extent : 0;
        const from = owner.scrollTop;
        const distance = Math.abs(from - historyEdge);
        geometry = `${owner.tagName} ${owner.clientHeight}/${owner.scrollHeight}, offset ${Math.round(from)} to ${historyEdge}`;
        if (boundaryIndex > 0) {
          // Hold this window still for the confirmation sample.
        } else if (distance > 1) {
          // Keep adjacent virtualized windows overlapping so the native boundary can
          // be observed even when Messenger replaces rows during the scroll.
          owner.scrollTop = from + Math.sign(historyEdge - from) * Math.min(distance, owner.clientHeight * 0.42);
        } else if (extent > 1 && Date.now() - lastEdgeNudgeAt >= 650) {
          // Re-trigger the history boundary while Messenger is fetching a page.
          lastEdgeNudgeAt = Date.now();
          owner.scrollTop = historyEdge + 1 * Math.min(24, extent);
          await delay(50);
          if (!current()) return result("cancelled");
          if (owner.isConnected) owner.scrollTop = historyEdge;
        }

        await delay(260);
        if (!current()) return result("cancelled");
        const messages = scrapeMessages() ?? [];
        const ids = messages.map(message => message.id);
        const identity = window.__MessengerMessageIdentity;
        const stitched = identity?.prependOverlappingMessages(accumulatedMessages, previousMessages, messages);
        if (!accumulatedMessages.length || ids.includes(oldestKnownId) && !accumulatedMessages.some(m => m.id === oldestKnownId)) {
          accumulatedMessages = previousMessages = messages;
        } else if (stitched?.connected) {
          accumulatedMessages = stitched.messages;
          previousMessages = messages;
        }
        afterCount = accumulatedMessages.length;
        boundaryIndex = accumulatedMessages.findIndex(message => message.id === oldestKnownId);
        if (previousIDs && ids.length === previousIDs.length && ids.every((id, index) => id === previousIDs[index])) {
          stableSamples += 1;
        } else {
          stableSamples = 0;
        }
        previousIDs = ids;

        if (boundaryIndex > 0 && stableSamples >= 1) {
          added = boundaryIndex;
          messagesJSON = JSON.stringify(accumulatedMessages);
          scheduleFastLogScan();
          return result("loaded");
        }

        // Only report exhaustion when the DOM itself confirms the boundary is
        // stable and has no scrollable history range. A stalled network request
        // with a scrollable viewport remains retryable (noChange).
        if (extent <= 1 && boundaryIndex === 0 && stableSamples >= 4) return result("exhausted");
      }
      return result(current() ? "noChange" : "cancelled");
    },

    async loadMoreThreads(requestId, knownIDs) {
      activeThreadLoadRequest = requestId;
      const known = new Set(knownIDs);
      const tail = knownIDs.at(-1);
      const rows = new Map();
      const finish = status => ({requestId, status, threadsJSON: JSON.stringify([...rows.values()])});
      const deadline = Date.now() + 6500;
      let nudged = false;
      try {
        while (activeThreadLoadRequest === requestId && Date.now() < deadline) {
          const page = scrapeThreads() || [];
          const index = page.findIndex(item => item.id === tail);
          if (index >= 0 || page.some(item => rows.has(item.id))) {
            for (const item of page.slice(Math.max(0, index))) rows.set(item.id, item);
            if ([...rows.keys()].some(id => !known.has(id))) return finish("loaded");
          }
          const owner = threadScrollOwner();
          if (!owner) return finish("noViewport");
          const end = owner.scrollHeight - owner.clientHeight;
          if (owner.scrollTop < end - 1) {
            owner.scrollTop = Math.min(end, owner.scrollTop + owner.clientHeight * 0.68);
          } else if (!nudged) {
            nudged = true;
            owner.scrollTop = Math.max(0, end - 36);
          }
          await new Promise(resolve => setTimeout(resolve, 160));
        }
        return finish(activeThreadLoadRequest === requestId ? "noChange" : "cancelled");
      } finally {
        if (activeThreadLoadRequest === requestId) activeThreadLoadRequest = null;
      }
    },

    async scrollToLatestMessages(requestId, threadId) {
      activeHistoryRequest = requestId;
      let previous = null;
      const deadline = Date.now() + 6000;
      while (activeHistoryRequest === requestId && extractThreadId(location.pathname) === threadId && Date.now() < deadline) {
        const log = document.querySelector(META_SELECTORS.main_log);
        const owner = log && messageScrollOwner(log);
        if (!owner) { await new Promise(resolve => setTimeout(resolve, 150)); continue; }
        const reverse = owner.scrollTop < -1 || getComputedStyle(owner).flexDirection === "column-reverse";
        owner.scrollTop = reverse ? 0 : owner.scrollHeight;
        await new Promise(resolve => setTimeout(resolve, 200));
        if (!owner.isConnected) continue;
        if (activeHistoryRequest !== requestId || extractThreadId(location.pathname) !== threadId) return null;
        const distance = reverse ? -owner.scrollTop : owner.scrollHeight - owner.clientHeight - owner.scrollTop;
        const messages = scrapeMessages();
        const last = messages?.at(-1)?.id;
        if (distance <= 2 && last && last === previous) return JSON.stringify(messages);
        previous = distance <= 2 ? last : null;
      }
      return null;
    },

    switchFolder(folder) {
      activeThreadLoadRequest = null;
      const nav = document.querySelector(META_SELECTORS.navigation);
      if (!nav) return false;
      const map = {
        chats: ["chats", "đoạn chat"],
        marketplace: ["marketplace"],
        requests: ["requests", "tin nhắn đang chờ"],
        archive: ["archive", "kho lưu trữ"]
      };
      const targets = map[folder] || [folder];
      const links = nav.querySelectorAll(META_SELECTORS.generic_clickables);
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
      if (query) activeThreadLoadRequest = null;
      const input = document.querySelector(META_SELECTORS.navigation_combobox_navigation);
      if (!input) return false;
      input.focus();
      const setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, "value").set;
      setter.call(input, query || "");
      input.dispatchEvent(new Event("input", { bubbles: true }));
      if (!query) {
        const exitBtn = document.querySelector(META_SELECTORS.exit_typing_mode);
        if (exitBtn) exitBtn.click();
      }
      setTimeout(() => scanNow(true), 250);
      return true;
    },

    startCall(video) {
      const main = document.querySelector(META_SELECTORS.main);
      if (!main) return false;
      const buttons = main.querySelectorAll(META_SELECTORS.auth_button_candidates);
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
    },

    toggleMuteThread(threadId) {
      const clickMuteInScope = (scope) => {
        if (!scope) return false;
        const candidates = Array.from(scope.querySelectorAll(META_SELECTORS.button_menuitem));
        const btn = candidates.find((el) => {
          if (isVisuallyHidden(el)) return false;
          const label = cleanText((el.getAttribute("aria-label") || "") + " " + (el.textContent || ""));
          return /^(tắt thông báo|bật thông báo|mute|unmute|mute notifications|unmute notifications|tắt thông báo về cuộc trò chuyện|bật thông báo về cuộc trò chuyện)/i.test(label);
        });
        if (!btn) return false;
        btn.click();

        setTimeout(() => {
          const dialog = Array.from(document.querySelectorAll(META_SELECTORS.dialog)).find((d) => !isVisuallyHidden(d));
          if (dialog) {
            const radios = Array.from(dialog.querySelectorAll("[role=\"radio\"], input[type=\"radio\"]"));
            const untilBackOn = radios.find((r) => {
              const t = cleanText((r.getAttribute("aria-label") || "") + " " + (r.textContent || "") + " " + (r.closest("label")?.textContent || ""));
              return /cho đến khi|until i turn it back on/i.test(t);
            });
            if (untilBackOn) untilBackOn.click();

            const confirmBtn = Array.from(dialog.querySelectorAll(META_SELECTORS.button)).find((b) => {
              if (isVisuallyHidden(b) || b.disabled) return false;
              const t = cleanText(b.textContent || b.getAttribute("aria-label") || "");
              return /^(tắt thông báo|mute|xác nhận|confirm|ok|lưu|save)$/i.test(t);
            });
            if (confirmBtn) confirmBtn.click();
          }
          setTimeout(() => scanNow(true), 300);
          setTimeout(() => scanNow(true), 800);
        }, 180);
        return true;
      };

      const main = document.querySelector(META_SELECTORS.main);
      if (clickMuteInScope(main)) return true;

      const infoBtn = main && Array.from(main.querySelectorAll(META_SELECTORS.button)).find((b) => {
        const label = cleanText(b.getAttribute("aria-label") || "");
        return /thông tin|conversation information|details/i.test(label);
      });
      if (infoBtn) {
        infoBtn.click();
        setTimeout(() => {
          const updatedMain = document.querySelector(META_SELECTORS.main);
          clickMuteInScope(updatedMain);
        }, 250);
        return true;
      }

      if (threadId) {
        const grid = document.querySelector(META_SELECTORS.navigation_grid);
        const rowLink = grid && Array.from(grid.querySelectorAll(META_SELECTORS.a_href_t)).find((a) =>
          extractThreadId(a.getAttribute("href") || "") === threadId
        );
        const row = rowLink?.closest("[role=\"row\"]") || rowLink?.parentElement;
        const menuBtn = row && Array.from(row.querySelectorAll(META_SELECTORS.button)).find((b) => {
          const label = cleanText(b.getAttribute("aria-label") || "");
          return /menu|tùy chọn|more|actions/i.test(label);
        });
        if (menuBtn) {
          menuBtn.click();
          setTimeout(() => {
            const menu = document.querySelector(META_SELECTORS.menu_3);
            clickMuteInScope(menu || document);
          }, 180);
          return true;
        }
      }
      return false;
    },

    async probeLightspeed() {
      if (typeof LIGHTSPEED_ADAPTER === "undefined") return null;
      const status = await LIGHTSPEED_ADAPTER.probeSchema();
      post({ type: "lightspeedStatus", lightspeedStatus: status });
      return status;
    },

    async queryLightspeedThreads(folder = "chats", limit = 60) {
      if (typeof LIGHTSPEED_ADAPTER === "undefined") return [];
      return (await LIGHTSPEED_ADAPTER.queryThreads(folder, limit)) || [];
    },

    async queryLightspeedMessages(threadId, limit = 80, beforeTimestampMs = null) {
      if (typeof LIGHTSPEED_ADAPTER === "undefined") return null;
      return await LIGHTSPEED_ADAPTER.queryMessages(threadId, { limit, beforeTimestampMs });
    },

    async queryLightspeedReactions(threadId, messageId) {
      if (typeof LIGHTSPEED_ADAPTER === "undefined") return [];
      return (await LIGHTSPEED_ADAPTER.queryReactionDetails(threadId, messageId)) || [];
    }
  };
