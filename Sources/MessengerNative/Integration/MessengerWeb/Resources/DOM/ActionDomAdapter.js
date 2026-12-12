// DOM backed actions for auth, navigation, conversation, and composer.
  let activeHistoryRequest = null;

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
      const grid = document.querySelector(META_SELECTORS.navigation_grid);
      if (grid) {
        const targetId = extractThreadId(href);
        const links = grid.querySelectorAll(META_SELECTORS.a_href_t);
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

    sendText(text) {
      const box =
        document.querySelector(META_SELECTORS.main_textbox) ||
        document.querySelector(META_SELECTORS.main_textbox_2);
      if (!box) return false;

      sendQueue.push(String(text));
      processSendQueue();
      return true;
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
    async replyToMessage(messageId, threadId) {
      const article = hoverArticle(messageId, threadId);
      if (!article) return false;

      const replyLabel = /reply|trả lời/i;
      const findReplyButton = (root, excludeOtherArticles) => {
        if (!root) return null;
        return Array.from(root.querySelectorAll(META_SELECTORS.button_or_aria_control))
          .find(button => {
            if (excludeOtherArticles) {
              const ownerArticle = button.closest(META_SELECTORS.article);
              if (ownerArticle && ownerArticle !== article) return false;
            }
            const label = `${button.getAttribute("aria-label") || ""} ${button.getAttribute("title") || ""} ${cleanText(button.textContent)}`;
            return replyLabel.test(label) &&
              !/replied|original|jump|tin nhắn gốc|đã trả lời/i.test(label) &&
              button.getAttribute("aria-disabled") !== "true" &&
              !button.closest(META_SELECTORS.inert_contents);
          }) || null;
      };

      const row = article.closest("[role=\"row\"]");
      for (let attempt = 0; attempt < 5; attempt++) {
        await new Promise(resolve => setTimeout(resolve, 80));
        if (!article.isConnected || extractThreadId(location.pathname) !== threadId) return false;
        const toolbar = article.querySelector(META_SELECTORS.toolbar) || (row && row.querySelector(META_SELECTORS.toolbar));
        const replyBtn =
          (toolbar && findReplyButton(toolbar, false)) ||
          findReplyButton(article, false) ||
          findReplyButton(row, true);
        if (replyBtn) {
          replyBtn.click();
          return true;
        }
      }
      return false;
    },

    // Exact cancel button in sibling banner before composer region
    cancelReply() {
      const main = document.querySelector(META_SELECTORS.main);
      if (!main) return false;
      const closeBtn = main.querySelector(
        META_SELECTORS.cancel_reply_buttons
      );
      if (closeBtn) {
        closeBtn.click();
        return true;
      }
      return false;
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
              setTimeout(() => scanMessagesOnly(true), 250);
              break;
            }
          }
        }, 150);
      }, 80);

      return true;
    },

    async loadOlderMessages(requestId, threadId, oldestKnownId) {
      let geometry = "";
      let added = 0;
      const result = status => ({ requestId, threadId, status, geometry, added: String(added) });
      if (extractThreadId(location.pathname) !== threadId) return result("cancelled");
      activeHistoryRequest = requestId;
      const current = () => activeHistoryRequest === requestId &&
        extractThreadId(location.pathname) === threadId;
      const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
      const deadline = Date.now() + 6000;
      let nudged = false;
      let windowIds = new Set((scrapeMessages() ?? []).map(message => message.id));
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
        if (distance > 1) {
          owner.scrollTop = from + Math.sign(historyEdge - from) * Math.min(distance, owner.clientHeight * 0.65);
        } else if (!nudged && extent > 1) {
          // A second gesture at an unchanged edge must produce a real scroll event.
          nudged = true;
          owner.scrollTop = historyEdge + (reverse ? 1 : -1) * Math.min(32, extent);
          await delay(50);
          if (!current()) return result("cancelled");
          owner.scrollTop = historyEdge;
        }

        await delay(distance > 1 ? 180 : 250);
        if (!current()) return result("cancelled");
        const ids = (scrapeMessages() ?? []).map(message => message.id);
        const oldestIndex = ids.indexOf(oldestKnownId);
        if (oldestIndex > 0) {
          added = oldestIndex;
          scanMessagesOnly(true);
          return result("loaded");
        }
        if (ids.some(id => windowIds.has(id))) {
          // Publish overlapping intermediate windows before the next step virtualizes them.
          scanMessagesOnly(false);
          windowIds = new Set(ids);
        } else if (ids.length && windowIds.size && owner.isConnected) {
          // A jump with no common rows cannot be safely ordered. Back off and retry.
          owner.scrollTop = (from + owner.scrollTop) / 2;
          await delay(180);
        }
      }
      return result(current() ? "noChange" : "cancelled");
    },

    switchFolder(folder) {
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
    }
  };
