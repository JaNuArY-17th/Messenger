//! Reading and checking session cookies that the user pastes, and other sign-in checks.

use std::collections::HashMap;

use crate::model::ProviderId;
use crate::secrets::Cookies;
use crate::transport::BackendError;

/// Cookies kept for Messenger. The first three are required.
pub const MESSENGER_COOKIES: [&str; 8] = ["c_user", "xs", "datr", "sb", "fr", "wd", "ps_l", "ps_n"];
/// Cookies kept for Instagram. The first three are required.
pub const INSTAGRAM_COOKIES: [&str; 8] =
    ["sessionid", "csrftoken", "ds_user_id", "mid", "ig_did", "rur", "shbid", "shbts"];

fn rules(provider: ProviderId) -> Option<(&'static [&'static str; 8], &'static str)> {
    match provider {
        ProviderId::Messenger => Some((&MESSENGER_COOKIES, "c_user")),
        ProviderId::Instagram => Some((&INSTAGRAM_COOKIES, "ds_user_id")),
        ProviderId::Zalo | ProviderId::Telegram | ProviderId::WhatsApp => None,
    }
}

/// The cookies the provider uses, or `None` when they do not form a session. Zalo has none.
pub fn validated_cookies(provider: ProviderId, cookies: &Cookies) -> Option<Cookies> {
    let (names, id_name) = rules(provider)?;
    let filled = |name: &&str| cookies.get(name).is_some_and(|value| !value.trim().is_empty());
    let id: i64 = cookies.get(id_name)?.parse().ok()?;
    (id > 0 && names[..3].iter().all(filled)).then(|| {
        let mut kept = Cookies::default();
        for name in names.iter().filter(|name| filled(name)) {
            kept.insert(*name, cookies.get(name).unwrap_or_default());
        }
        kept
    })
}

/// Reads cookies from a JSON array of `{name, value}` objects (extra fields are ignored), a JSON
/// object, a `Cookie:` header or `name=value` lines. Unreadable input gives no cookies.
pub fn parse_session_cookies(input: &str) -> Cookies {
    #[derive(serde::Deserialize)]
    struct Item {
        name: Option<serde_json::Value>,
        value: Option<serde_json::Value>,
    }
    let mut cookies = Cookies::default();
    let mut add = |name: &str, value: &str| {
        let (name, value) = (name.trim(), value.trim());
        if !name.is_empty() && !value.is_empty() {
            cookies.insert(name, value);
        }
    };
    let input = input.trim();
    if let Ok(items) = serde_json::from_str::<Vec<Item>>(input) {
        for item in &items {
            if let (Some(name), Some(value)) =
                (item.name.as_ref().and_then(|n| n.as_str()), item.value.as_ref().and_then(|v| v.as_str()))
            {
                add(name, value);
            }
        }
    } else if let Ok(map) = serde_json::from_str::<HashMap<String, String>>(input) {
        for (name, value) in &map {
            add(name, value);
        }
    } else {
        for part in input.split([';', '\n', '\r']) {
            let Some((name, value)) = part.split_once('=') else { continue };
            let name = name.trim();
            let is_header = name.get(..7).is_some_and(|prefix| prefix.eq_ignore_ascii_case("cookie:"));
            add(if is_header { &name[7..] } else { name }, value);
        }
    }
    cookies
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum CookieLoginStatus {
    #[default]
    Empty,
    /// The clipboard had no text.
    MissingText,
    Incomplete,
    /// The cookies belong to another network.
    WrongPlatform,
    Ready,
    Submitting,
    /// The session was refused; new cookies are needed.
    Rejected,
    /// A temporary failure; the same cookies can be sent again.
    Retry,
}

/// Identifies one submission, so results that arrive after [`CookieLoginDraft::clear`] are ignored.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SubmissionId(u64);

/// Cookie fields of one sign-in screen. Nothing is sent until [`Self::begin_submit`].
#[derive(Clone, Debug, Default)]
pub struct CookieLoginDraft {
    status: CookieLoginStatus,
    cookies: Cookies,
    generation: u64,
}

impl CookieLoginDraft {
    pub fn status(&self) -> CookieLoginStatus {
        self.status
    }

    pub fn can_submit(&self) -> bool {
        matches!(self.status, CookieLoginStatus::Ready | CookieLoginStatus::Retry)
    }

    /// Replaces the fields with pasted text.
    pub fn paste(&mut self, text: Option<&str>, provider: ProviderId) {
        if self.status == CookieLoginStatus::Submitting {
            return;
        }
        self.cookies = Cookies::default();
        let Some(text) = text.filter(|text| !text.trim().is_empty()) else {
            self.status = CookieLoginStatus::MissingText;
            return;
        };
        let parsed = parse_session_cookies(text);
        let other = match provider {
            ProviderId::Messenger => ProviderId::Instagram,
            ProviderId::Instagram | ProviderId::Zalo => ProviderId::Messenger,
            ProviderId::Telegram | ProviderId::WhatsApp => {
                self.status = CookieLoginStatus::WrongPlatform;
                return;
            }
        };
        if provider == ProviderId::Zalo || validated_cookies(other, &parsed).is_some() {
            self.status = CookieLoginStatus::WrongPlatform;
        } else if let Some(cookies) = validated_cookies(provider, &parsed) {
            self.cookies = cookies;
            self.status = CookieLoginStatus::Ready;
        } else {
            self.status = CookieLoginStatus::Incomplete;
        }
    }

    /// Changes one field; a blank value removes it.
    pub fn update_field(&mut self, name: &str, value: &str, provider: ProviderId) {
        if self.status == CookieLoginStatus::Submitting {
            return;
        }
        let Some((names, _)) = rules(provider) else {
            self.cookies = Cookies::default();
            self.status = CookieLoginStatus::Empty;
            return;
        };
        self.cookies.insert(name, value.trim());
        self.cookies.retain(|name, value| names.contains(&name) && !value.is_empty());
        self.status = if self.cookies.is_empty() {
            CookieLoginStatus::Empty
        } else if validated_cookies(provider, &self.cookies).is_some() {
            CookieLoginStatus::Ready
        } else {
            CookieLoginStatus::Incomplete
        };
    }

    /// Starts signing in. `None` when there is nothing to send or a submission is running.
    pub fn begin_submit(&mut self) -> Option<(SubmissionId, Cookies)> {
        if !self.can_submit() {
            return None;
        }
        self.status = CookieLoginStatus::Submitting;
        Some((SubmissionId(self.generation), self.cookies.clone()))
    }

    /// Records the result. Never show the raw error: the status says what to do next.
    pub fn finish_submit(&mut self, submission: SubmissionId, result: Result<(), &BackendError>) {
        if submission.0 != self.generation || self.status != CookieLoginStatus::Submitting {
            return;
        }
        let status = match result {
            Ok(()) => CookieLoginStatus::Empty,
            Err(error) if matches!(error.status(), Some(400 | 401 | 403)) => CookieLoginStatus::Rejected,
            Err(_) => {
                self.status = CookieLoginStatus::Retry;
                return;
            }
        };
        self.clear();
        self.status = status;
    }

    /// Discards the fields and ignores a running submission.
    pub fn clear(&mut self) {
        *self = Self { generation: self.generation + 1, ..Self::default() };
    }
}

/// Whether text is a six-digit PIN for restoring encrypted history.
pub fn is_six_digit_restore_pin(value: &str) -> bool {
    value.len() == 6 && value.bytes().all(|b| b.is_ascii_digit())
}

/// Explains why encrypted history could not be restored, from the backend's `state` and `error`.
pub fn history_restore_failure_message(state: &str, error: Option<&str>) -> String {
    let detail = error.unwrap_or_default().trim();
    let timed_out = detail == "timed_out";
    match state {
        "backup_load_failed" if timed_out => {
            "Loading your encrypted backup timed out. Check your connection and try again.".into()
        }
        "backup_load_failed" => "Could not load your encrypted backup from Messenger. Try again in a moment.".into(),
        "device_registration_failed" if timed_out => {
            "Messenger accepted the PIN, but registering this device for end-to-end encryption timed out. Try again."
                .into()
        }
        "device_registration_failed" if !detail.is_empty() => {
            format!("Messenger accepted the PIN, but E2EE device setup failed ({detail}).")
        }
        "device_registration_failed" => {
            "Messenger accepted the PIN, but could not register this device for end-to-end encryption. Try again."
                .into()
        }
        "key_derivation_failed" | "device_prepare_failed" => {
            "Could not prepare encrypted history keys on this device. Try again.".into()
        }
        "enrollment_failed" if detail.is_empty() => {
            "Messenger accepted the PIN but could not register this device for encrypted history. Try again later."
                .into()
        }
        "enrollment_failed" => {
            format!("Messenger accepted the PIN but could not register this device ({detail}). Try again later.")
        }
        _ if timed_out => {
            "PIN verification timed out before Messenger responded. Check your connection and try again.".into()
        }
        _ if detail.is_empty() => "Messenger did not complete encrypted history restore. Your PIN was not confirmed; \
                                   check your connection and try again."
            .into(),
        _ => detail.to_owned(),
    }
}

#[cfg(test)]
mod tests {
    use super::ProviderId::{Instagram, Messenger, Zalo};
    use super::*;

    const MESSENGER: &str =
        "Cookie: c_user=123; xs=example==; datr=device; sb=browser; fr=fresh; unrelated=ignore";
    const INSTAGRAM: &str =
        r#"{"sessionid":"example","csrftoken":"test","ds_user_id":"42","mid":"test","extra":"ignore"}"#;

    fn pasted(text: &str, provider: ProviderId) -> CookieLoginDraft {
        let mut draft = CookieLoginDraft::default();
        draft.paste(Some(text), provider);
        draft
    }

    fn http(status: u16) -> BackendError {
        BackendError::Http { status, code: None, message: "no".into(), request_id: None }
    }

    #[test]
    fn parses_every_format() {
        let array = r#"[{"name":"c_user","value":"1","httpOnly":true,"expirationDate":1.5},
                        {"name":"xs","value":" s "},{"name":"empty","value":""},{"value":"x"}]"#;
        let cookies = parse_session_cookies(array);
        assert_eq!((cookies.get("c_user"), cookies.get("xs"), cookies.len()), (Some("1"), Some("s"), 2));
        let cookies = parse_session_cookies("COOKIE: c_user=1; xs=a=b==\r\ndatr = d \nnoise");
        assert_eq!((cookies.get("c_user"), cookies.get("xs"), cookies.get("datr")), (Some("1"), Some("a=b=="), Some("d")));
        assert!(parse_session_cookies("  ").is_empty());
        assert!(parse_session_cookies("đĐđĐ=1").get("đĐđĐ").is_some());
    }

    #[test]
    fn validates_per_provider() {
        let cookies = parse_session_cookies("sessionid=abc; csrftoken=csrf; ds_user_id=123; xs=unrelated; mid=device");
        let valid = validated_cookies(Instagram, &cookies).unwrap();
        assert_eq!((valid.get("mid"), valid.get("xs")), (Some("device"), None));
        assert!(validated_cookies(Zalo, &cookies).is_none());
        for bad in ["sessionid=a; ds_user_id=1", "sessionid=a; csrftoken=b; ds_user_id=bad", "sessionid=a; csrftoken=b; ds_user_id=0"] {
            assert!(validated_cookies(Instagram, &parse_session_cookies(bad)).is_none(), "{bad}");
        }
    }

    #[test]
    fn an_invalid_paste_replaces_the_draft() {
        for text in [None, Some(""), Some("   "), Some("unrelated text"), Some("c_user=123; xs=abc"), Some("c_user=oops; xs=x; datr=d")] {
            let mut draft = pasted(MESSENGER, Messenger);
            assert!(draft.can_submit());
            draft.paste(text, Messenger);
            assert!(draft.begin_submit().is_none(), "{text:?}");
        }
    }

    #[test]
    fn refuses_other_and_mixed_platforms() {
        assert_eq!(pasted(MESSENGER, Instagram).status(), CookieLoginStatus::WrongPlatform);
        assert_eq!(pasted(INSTAGRAM, Messenger).status(), CookieLoginStatus::WrongPlatform);
        assert_eq!(pasted(MESSENGER, Zalo).status(), CookieLoginStatus::WrongPlatform);
        let mixed = format!("{MESSENGER}; sessionid=abc; csrftoken=test; ds_user_id=42");
        for provider in [Instagram, Messenger] {
            assert_eq!(pasted(&mixed, provider).status(), CookieLoginStatus::WrongPlatform);
        }
    }

    #[test]
    fn submits_once_with_only_provider_cookies() {
        let mut draft = pasted(MESSENGER, Messenger);
        let (id, cookies) = draft.begin_submit().unwrap();
        assert_eq!(cookies.names().collect::<Vec<_>>(), ["c_user", "datr", "fr", "sb", "xs"]);
        assert_eq!(cookies.get("xs"), Some("example=="));
        draft.paste(Some(INSTAGRAM), Instagram);
        draft.update_field("xs", "", Messenger);
        assert_eq!(draft.status(), CookieLoginStatus::Submitting);
        assert!(draft.begin_submit().is_none());
        draft.finish_submit(id, Ok(()));
        assert_eq!(draft.status(), CookieLoginStatus::Empty);
        assert!(draft.cookies.is_empty());
    }

    #[test]
    fn only_temporary_failures_keep_the_cookies() {
        let mut draft = pasted(INSTAGRAM, Instagram);
        let (id, _) = draft.begin_submit().unwrap();
        draft.finish_submit(id, Err(&http(503)));
        assert_eq!(draft.status(), CookieLoginStatus::Retry);
        let (id, _) = draft.begin_submit().unwrap();
        draft.finish_submit(id, Err(&http(401)));
        assert_eq!(draft.status(), CookieLoginStatus::Rejected);
        assert!(!draft.can_submit() && draft.cookies.is_empty());
    }

    #[test]
    fn results_after_clear_are_ignored() {
        let mut draft = pasted(MESSENGER, Messenger);
        let (old, _) = draft.begin_submit().unwrap();
        draft.clear();
        draft.paste(Some(INSTAGRAM), Instagram);
        draft.begin_submit().unwrap();
        draft.finish_submit(old, Err(&http(401)));
        assert_eq!(draft.status(), CookieLoginStatus::Submitting);
    }

    #[test]
    fn fields_can_be_filled_one_by_one() {
        let mut draft = CookieLoginDraft::default();
        for (name, value) in [("c_user", "123"), ("xs", " token "), ("other", "x"), ("fr", "  ")] {
            draft.update_field(name, value, Messenger);
            assert_eq!(draft.status(), CookieLoginStatus::Incomplete);
        }
        draft.update_field("datr", "device", Messenger);
        assert_eq!(draft.status(), CookieLoginStatus::Ready);
        assert_eq!(draft.begin_submit().unwrap().1.names().collect::<Vec<_>>(), ["c_user", "datr", "xs"]);
        let mut draft = CookieLoginDraft::default();
        draft.update_field("xs", "a", Messenger);
        draft.update_field("xs", "", Messenger);
        assert_eq!(draft.status(), CookieLoginStatus::Empty);
    }

    #[test]
    fn restore_pin_and_messages() {
        assert!(is_six_digit_restore_pin("012345"));
        for bad in ["12345", "1234567", "12345a", "１２３４５６"] {
            assert!(!is_six_digit_restore_pin(bad));
        }
        assert!(history_restore_failure_message("enrollment_failed", Some(" busy ")).contains("(busy)"));
        assert!(history_restore_failure_message("backup_load_failed", Some("timed_out")).contains("timed out"));
        assert_eq!(history_restore_failure_message("restore_failed", Some("why")), "why");
        assert!(history_restore_failure_message("restore_failed", None).contains("not confirmed"));
    }
}
