//! Checks on media URLs. Provider media is only ever loaded from these hosts, without cookies;
//! apply the same check to every redirect.

/// Host (lowercase) and explicit port of an `https` URL without user info.
///
/// Rejects anything another URL parser could read differently, such as backslashes.
pub fn https_host(url: &str) -> Option<(String, Option<u16>)> {
    if url.bytes().any(|b| b <= b' ' || b == 0x7f || b == b'\\') {
        return None;
    }
    let (scheme, rest) = url.split_once("://")?;
    if !scheme.eq_ignore_ascii_case("https") {
        return None;
    }
    let authority = rest.split(['/', '?', '#']).next()?;
    let (host, port) = match authority.split_once(':') {
        Some((host, port)) => (host, Some(port.parse().ok()?)),
        None => (authority, None),
    };
    let valid = !host.is_empty() && host.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-');
    valid.then(|| (host.to_ascii_lowercase(), port))
}

fn accepts(url: &str, domains: &[&str]) -> bool {
    https_host(url).is_some_and(|(host, port)| {
        port.is_none_or(|port| port == 443)
            && domains.iter().any(|domain| {
                host.strip_suffix(domain).is_some_and(|prefix| prefix.is_empty() || prefix.ends_with('.'))
            })
    })
}

/// Whether Instagram media may be loaded from this URL.
pub fn accepts_instagram_cdn(url: &str) -> bool {
    accepts(url, &["cdninstagram.com", "fbcdn.net"])
}

/// Whether Zalo media may be loaded from this URL.
pub fn accepts_zalo_cdn(url: &str) -> bool {
    accepts(url, &["zadn.vn", "zaloapp.com", "zalo.me", "zalo.vn"])
}

/// Attachment id in a `messengernative-media://media/<id>` URL, ready for
/// [`crate::api::messenger::MessengerApi::media`].
pub fn backend_attachment_id(url: &str) -> Option<String> {
    percent_decode(url.strip_prefix("messengernative-media://media/")?).filter(|id| !id.is_empty())
}

/// GIF id in a `messengernative-giphy://gif/<id>` URL.
pub fn giphy_id(url: &str) -> Option<&str> {
    url.strip_prefix("messengernative-giphy://gif/").filter(|id| !id.is_empty())
}

fn percent_decode(text: &str) -> Option<String> {
    let mut bytes = text.bytes();
    let mut decoded = Vec::with_capacity(text.len());
    while let Some(byte) = bytes.next() {
        decoded.push(match byte {
            b'%' => {
                let mut digit = || Some((bytes.next()? as char).to_digit(16)? as u8);
                digit()? << 4 | digit()?
            }
            _ => byte,
        });
    }
    String::from_utf8(decoded).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn instagram_hosts() {
        for url in [
            "https://scontent.cdninstagram.com/a",
            "https://video.fbcdn.net/a",
            "https://FBCDN.net:443?x",
        ] {
            assert!(accepts_instagram_cdn(url), "{url}");
        }
        for url in [
            "http://cdninstagram.com/a",
            "https://cdninstagram.com.evil.test/a",
            "https://evilfbcdn.net/a",
            "https://user@fbcdn.net/a",
            "https://fbcdn.net:444/a",
            "https://evil.test\\@fbcdn.net/a",
            "https://evil.test/https://fbcdn.net",
            "https://fbcdn.net\n/a",
            "//fbcdn.net/a",
            "",
        ] {
            assert!(!accepts_instagram_cdn(url), "{url}");
        }
    }

    #[test]
    fn zalo_hosts() {
        assert!(accepts_zalo_cdn("https://s120.avatar.zaloapp.com/a"));
        assert!(accepts_zalo_cdn("https://photo.zadn.vn/a"));
        for url in ["http://zadn.vn/a", "https://zadn.vn.evil.test/a", "https://user@zaloapp.com/a", "https://zadn.vn:444/a"] {
            assert!(!accepts_zalo_cdn(url), "{url}");
        }
    }

    #[test]
    fn internal_media_ids() {
        assert_eq!(backend_attachment_id("messengernative-media://media/att%2F1").as_deref(), Some("att/1"));
        assert_eq!(
            backend_attachment_id("messengernative-media://media/mid.%24cAAB%3A0").as_deref(),
            Some("mid.$cAAB:0")
        );
        assert_eq!(backend_attachment_id("messengernative-media://media/%zz"), None);
        assert_eq!(backend_attachment_id("https://example.com/photo.png"), None);
        assert_eq!(giphy_id("messengernative-giphy://gif/abc"), Some("abc"));
    }
}
