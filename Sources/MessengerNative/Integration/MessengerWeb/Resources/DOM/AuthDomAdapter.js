// DOM reads for login state, account controls, 2FA, and secure restore.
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
      META_SELECTORS.alert,
      META_SELECTORS.login_error_box,
      META_SELECTORS.login_error_class,
      META_SELECTORS.login_error_legacy_class,
      META_SELECTORS.error_test_id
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
        META_SELECTORS.input_autocomplete_one_time_code_inputmode_n
      )
    ).find(isVisibleInput);

    const restoreTitlePattern =
      /\bPIN\b|khôi phục|restore|bộ nhớ an toàn|secure storage|bộ nhớ tin nhắn|message storage|40 ký tự|40-character|one-time|mã dùng một lần|mã hóa đầu cuối|end-to-end/i;

    const dialogs = Array.from(document.querySelectorAll(META_SELECTORS.dialog)).filter(
      (d) => !isVisuallyHidden(d)
    );
    const pinDialog = dialogs.find((d) => {
      const txt = cleanText(d.textContent);
      const group = d.querySelector(META_SELECTORS.group);
      const hasPinGroup = !!(group && group.querySelectorAll(META_SELECTORS.div).length >= 6);
      if (!restoreTitlePattern.test(txt) && !hasPinGroup) return false;
      const hasDigitInputs = Array.from(d.querySelectorAll(META_SELECTORS.input_maxlength_1)).some(isVisibleInput);
      const hasEligibleInput = Array.from(d.querySelectorAll(META_SELECTORS.input)).some(
        (el) => isEligiblePinInput(el) && el.getAttribute("role") !== "combobox"
      );
      return hasDigitInputs || hasEligibleInput || hasPinGroup;
    });

    if (pinDialog) {
      const groupEl = pinDialog.querySelector(META_SELECTORS.group) || null;
      const digitInputs = Array.from(pinDialog.querySelectorAll(META_SELECTORS.input_maxlength_1)).filter(isVisibleInput);
      const preferredSelectors = [
        META_SELECTORS.input_autocomplete_one_time_code,
        META_SELECTORS.input_inputmode_numeric,
        META_SELECTORS.input_type_password,
        META_SELECTORS.input_type_tel,
        META_SELECTORS.input_type_text,
        META_SELECTORS.any_input,
        META_SELECTORS.textarea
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
      const parentDialog = directSingle.closest(META_SELECTORS.dialog) || null;
      return {
        singleInput: directSingle,
        digitInputs: [],
        groupEl: parentDialog ? parentDialog.querySelector(META_SELECTORS.group) || null : null,
        dialog: parentDialog
      };
    }

    if (!isCheckpoint) {
      const pageDigitInputs = Array.from(document.querySelectorAll(META_SELECTORS.input_maxlength_1)).filter(isVisibleInput);
      if (pageDigitInputs.length === 6) {
        const bodyText = cleanText(document.body ? document.body.textContent : "");
        if (restoreTitlePattern.test(bodyText)) {
          const parentDialog = pageDigitInputs[0].closest(META_SELECTORS.dialog) || null;
          return {
            singleInput: null,
            digitInputs: pageDigitInputs,
            groupEl: parentDialog ? parentDialog.querySelector(META_SELECTORS.group) || null : null,
            dialog: parentDialog
          };
        }
      }

      const inlineForms = Array.from(document.querySelectorAll(META_SELECTORS.main_main)).filter(
        (el) => !isVisuallyHidden(el) && !el.closest(META_SELECTORS.log)
      );
      for (const container of inlineForms) {
        const txt = cleanText(container.textContent);
        if (!restoreTitlePattern.test(txt)) continue;
        const single = Array.from(
          container.querySelectorAll(
            META_SELECTORS.input_autocomplete_one_time_code_inputmode_n_2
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
            groupEl: container.querySelector(META_SELECTORS.group) || null,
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
    const main = document.querySelector(META_SELECTORS.main);
    if (!main) return { available: false, message: null };
    const bannerPattern =
      /khôi phục tin nhắn|restore messages|nhập mã pin|enter pin|khôi phục lịch sử|restore chat history/i;
    const candidates = Array.from(main.querySelectorAll(META_SELECTORS.button_or_role_button_or_link));
    for (const el of candidates) {
      if (isVisuallyHidden(el)) continue;
      if (el.closest(META_SELECTORS.textbox)) continue;
      const label = cleanText(el.getAttribute("aria-label") || el.textContent || "");
      if (!label || !bannerPattern.test(label)) continue;
      const container = el.closest(META_SELECTORS.alert_region) || el;
      const msgText = cleanText(container.textContent) || label;
      return {
        available: true,
        message: msgText.slice(0, 180)
      };
    }
    return { available: false, message: null };
  }

  function findTwoFactorInputs() {
    const digitInputs = Array.from(document.querySelectorAll(META_SELECTORS.input_maxlength_1)).filter(isVisibleInput);
    const candidates = Array.from(
      document.querySelectorAll(
        META_SELECTORS.authentication_code_inputs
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
    const nodes = document.querySelectorAll(META_SELECTORS.button_button);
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
    const nodes = document.querySelectorAll(META_SELECTORS.button_or_role_button_or_link);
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
    const scope = root || document.querySelector(META_SELECTORS.main) || document.body || document;
    let title = "";
    const headings = scope.querySelectorAll(META_SELECTORS.heading);
    for (const h of headings) {
      if (isVisuallyHidden(h)) continue;
      const t = cleanText(h.textContent);
      if (t && t.length >= 3 && t.length <= 120) {
        title = t;
        break;
      }
    }

    let message = "";
    const blocks = scope.querySelectorAll(META_SELECTORS.p_dir_auto_dir_auto);
    for (const b of blocks) {
      if (isVisuallyHidden(b)) continue;
      if (b.closest(META_SELECTORS.button_heading_alert)) continue;
      if (b.querySelector(META_SELECTORS.p_dir_auto)) continue;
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

  function detectAuthState() {
    const path = location.pathname || "";
    const hasInbox = !!(
      document.querySelector(META_SELECTORS.navigation_grid) ||
      document.querySelector(META_SELECTORS.main_log) ||
      document.querySelector(META_SELECTORS.textbox_2)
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

    const emailInput = document.querySelector(META_SELECTORS.input_name_email);
    const passInput = document.querySelector(META_SELECTORS.input_name_pass);
    const hasVisibleLoginForm = isVisibleInput(emailInput) || isVisibleInput(passInput);
    const tfInputs = findTwoFactorInputs();
    const hasVisible2FAInput = !!(tfInputs.singleInput || tfInputs.digitInputs.length > 0);

    const unavailablePattern =
      /bạn hiện không xem được nội dung này|this content isn't available|this page isn't available|trang này hiện không hiển thị|liên kết bạn đã theo dõi có thể đã hết hạn|the link you followed may have expired/i;
    const headingText = Array.from(document.querySelectorAll(META_SELECTORS.heading))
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
        document.querySelector(META_SELECTORS.main) || document.body,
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
        !!document.querySelector(META_SELECTORS.input_name_approvals_code));
    if (is2FA) {
      const requiresCodeInput = hasVisible2FAInput;
      const errorMessage = findVisibleErrorMessage(document);
      const copy = extractPromptText(
        document.querySelector(META_SELECTORS.main) || document.querySelector(META_SELECTORS.form) || document.body,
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
      const formRoot = (emailInput && emailInput.closest(META_SELECTORS.form)) || (passInput && passInput.closest(META_SELECTORS.form)) || document;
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
