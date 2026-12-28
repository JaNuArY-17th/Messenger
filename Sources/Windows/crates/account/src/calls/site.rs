//! What each provider's web client may be trusted with: hosts, cookies and conversation pages.
use messenger_core::model::ProviderId;
use url::Url;

pub fn home(provider: ProviderId) -> &'static str {
    match provider {
        ProviderId::Instagram => "https://www.instagram.com/direct/inbox/",
        _ => "https://www.messenger.com/",
    }
}

/// The cookie that names the signed-in account.
pub fn account_cookie(provider: ProviderId) -> &'static str {
    match provider {
        ProviderId::Instagram => "ds_user_id",
        _ => "c_user",
    }
}

pub fn cookie_domains(provider: ProviderId) -> &'static [&'static str] {
    match provider {
        ProviderId::Instagram => &[".instagram.com"],
        _ => &[".messenger.com", ".facebook.com"],
    }
}

/// Saved cookies that may be handed to the web client.
pub fn cookie_names(provider: ProviderId) -> &'static [&'static str] {
    match provider {
        ProviderId::Instagram => &["sessionid", "csrftoken", "ds_user_id", "mid", "ig_did"],
        _ => &["c_user", "xs", "datr", "sb", "fr"],
    }
}

/// Hosts that may run a call, and so use the camera and microphone.
fn accepts_host(provider: ProviderId, host: &str) -> bool {
    match provider {
        ProviderId::Messenger => matches!(host, "messenger.com" | "www.messenger.com"),
        ProviderId::Instagram => matches!(host, "instagram.com" | "www.instagram.com"),
        ProviderId::Zalo | ProviderId::Telegram | ProviderId::WhatsApp => false,
    }
}

pub fn accepts_cookie_domain(provider: ProviderId, domain: &str) -> bool {
    let domain = domain.trim_matches('.').to_ascii_lowercase();
    accepts_host(provider, &domain)
        || provider == ProviderId::Messenger
            && matches!(domain.as_str(), "facebook.com" | "www.facebook.com" | "web.facebook.com")
}

pub fn accepts_platform(provider: ProviderId, platform: &str) -> bool {
    let platform = platform.trim().to_ascii_lowercase();
    match provider {
        ProviderId::Messenger => platform.starts_with("messenger") || platform.starts_with("facebook"),
        _ => platform == provider.as_str(),
    }
}

/// An https address without credentials or a port.
fn secure(url: &str) -> Option<Url> {
    let url = Url::parse(url).ok()?;
    let plain =
        url.scheme() == "https" && url.username().is_empty() && url.password().is_none() && url.port().is_none();
    plain.then_some(url)
}

pub fn trusted(provider: ProviderId, url: &str) -> bool {
    secure(url).is_some_and(|url| url.host_str().is_some_and(|host| accepts_host(provider, host)))
}

/// Where the view may go: the provider itself, and Facebook for signing in.
pub fn allows_navigation(provider: ProviderId, url: &str) -> bool {
    const SIGN_IN: [&str; 4] = ["facebook.com", "www.facebook.com", "web.facebook.com", "accountscenter.facebook.com"];
    secure(url)
        .is_some_and(|url| url.host_str().is_some_and(|host| accepts_host(provider, host) || SIGN_IN.contains(&host)))
}

pub fn is_sign_in_page(url: &str) -> bool {
    Url::parse(url).is_ok_and(|url| {
        let path = url.path().to_ascii_lowercase();
        ["/login", "/challenge", "/checkpoint"].iter().any(|part| path.contains(part))
    })
}

/// The conversation a thread page shows; `None` for any other address.
pub fn thread_of(provider: ProviderId, url: &str) -> Option<String> {
    if !trusted(provider, url) {
        return None;
    }
    let url = Url::parse(url).ok()?;
    let segments: Vec<&str> = url.path_segments()?.filter(|segment| !segment.is_empty()).collect();
    match (provider, segments.as_slice()) {
        (ProviderId::Messenger, ["t", id] | ["e2ee", "t", id]) if id.bytes().all(|b| b.is_ascii_digit()) => {
            Some((*id).to_owned())
        }
        (ProviderId::Instagram, ["direct", "t", id])
            if id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-') =>
        {
            Some((*id).to_owned())
        }
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ProviderId::{Instagram, Messenger};

    #[test]
    fn navigation_is_limited_to_https_provider_hosts() {
        assert!(allows_navigation(Messenger, "https://www.messenger.com/t/1"));
        assert!(allows_navigation(Instagram, "https://www.facebook.com/login"));
        for url in [
            "http://www.messenger.com/",
            "https://messenger.com.evil.test/",
            "https://evil.test/?u=https://www.messenger.com",
            "https://user@www.messenger.com/",
            "https://www.messenger.com:8443/",
            "about:blank",
            "https://www.instagram.com/",
        ] {
            assert!(!allows_navigation(Messenger, url), "{url}");
        }
        assert!(!trusted(Messenger, "https://www.facebook.com/"));
    }

    #[test]
    fn only_thread_pages_name_a_conversation() {
        assert_eq!(thread_of(Messenger, "https://www.messenger.com/e2ee/t/42/"), Some("42".into()));
        assert_eq!(thread_of(Instagram, "https://www.instagram.com/direct/t/a_b-1/"), Some("a_b-1".into()));
        assert_eq!(thread_of(Messenger, "https://www.messenger.com/t/name"), None);
        assert_eq!(thread_of(Instagram, "https://www.instagram.com/direct/inbox/"), None);
    }

    #[test]
    fn cookie_domains_and_platforms() {
        assert!(accepts_cookie_domain(Messenger, ".facebook.com"));
        assert!(!accepts_cookie_domain(Instagram, ".facebook.com"));
        assert!(accepts_platform(Messenger, " Facebook_Android"));
        assert!(!accepts_platform(Instagram, "messenger"));
    }
}
