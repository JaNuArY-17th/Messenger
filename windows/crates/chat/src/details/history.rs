//! Collects photos, videos, links and files from older pages of a conversation.
use std::collections::HashSet;

use messenger_core::model::{Message, MessageAttachment};
use messenger_store::{SharedCursor, SharedPage};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SharedTab {
    Media,
    Links,
    Files,
}

impl SharedTab {
    pub const ALL: [Self; 3] = [Self::Media, Self::Links, Self::Files];
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MediaFilter {
    Photos,
    Videos,
}

#[derive(Clone, Debug)]
pub struct SharedItem {
    pub id: String,
    pub message_id: String,
    pub timestamp_ms: i64,
    pub attachment: MessageAttachment,
}

impl SharedItem {
    pub fn from_message(message: &Message) -> Vec<Self> {
        let links = links_in(&message.text).into_iter().map(|url| MessageAttachment {
            id: url.clone(),
            kind: "link".into(),
            url,
            ..Default::default()
        });
        let mut seen = HashSet::new();
        let mut items = Vec::new();
        for attachment in message.attachments.iter().cloned().chain(links) {
            let key = match attachment.kind.as_str() {
                "image" | "video" | "file" => format!("{}:{}", attachment.kind, attachment.id),
                "link" if url_host(&attachment.url).is_some() => format!("link:{}", attachment.url),
                _ => continue,
            };
            if seen.insert(key.clone()) {
                items.push(Self {
                    id: format!("{}:{key}", message.id),
                    message_id: message.id.clone(),
                    timestamp_ms: message.timestamp_ms.unwrap_or(0),
                    attachment,
                });
            }
        }
        items
    }

    pub fn matches(&self, tab: SharedTab, filter: Option<MediaFilter>) -> bool {
        match (tab, self.attachment.kind.as_str()) {
            (SharedTab::Media, "image") => filter != Some(MediaFilter::Videos),
            (SharedTab::Media, "video") => filter != Some(MediaFilter::Photos),
            (SharedTab::Links, "link") | (SharedTab::Files, "file") => true,
            _ => false,
        }
    }
}

/// Host of an `http` or `https` URL; `None` for anything else.
pub fn url_host(url: &str) -> Option<&str> {
    let (scheme, rest) = url.split_once("://")?;
    if !scheme.eq_ignore_ascii_case("http") && !scheme.eq_ignore_ascii_case("https") {
        return None;
    }
    let authority = rest.split(['/', '?', '#', '\\']).next()?;
    let host = authority.rsplit('@').next()?.split(':').next()?;
    (!host.is_empty()).then_some(host)
}

/// Web links in message text. `www.` addresses get an `https` scheme.
pub fn links_in(text: &str) -> Vec<String> {
    link_ranges(text).into_iter().map(|(_, url)| url).collect()
}

/// Byte ranges and targets of the web links in message text.
pub fn link_ranges(text: &str) -> Vec<(std::ops::Range<usize>, String)> {
    let mut links = Vec::new();
    let mut segment_start = 0;
    let delimiters = text
        .char_indices()
        .filter(|(_, c)| c.is_whitespace() || matches!(c, '<' | '>' | '"'))
        .map(|(start, c)| (start, start + c.len_utf8()))
        .chain(std::iter::once((text.len(), text.len())));
    for (delimiter_start, delimiter_end) in delimiters {
        if segment_start < delimiter_start {
            let word = &text[segment_start..delimiter_start];
            // ASCII lowercasing keeps byte offsets valid in `word`.
            let lower = word.to_ascii_lowercase();
            let start = ["https://", "http://", "www."].iter().filter_map(|prefix| lower.find(prefix)).min();
            if let Some(start) = start
                && !word[..start].ends_with(char::is_alphanumeric)
            {
                let mut link = &word[start..];
                while let Some(last) = link.chars().last() {
                    let unmatched = |open, close| last == close && link.matches(close).count() > link.matches(open).count();
                    let trailing = matches!(last, '.' | ',' | ';' | ':' | '!' | '?' | '\'' | '“' | '”' | '‘' | '’' | '…' | '*')
                        || unmatched('(', ')')
                        || unmatched('[', ']')
                        || unmatched('{', '}');
                    if !trailing {
                        break;
                    }
                    link = &link[..link.len() - last.len_utf8()];
                }
                let url = if lower[start..].starts_with("www.") { format!("https://{link}") } else { link.to_owned() };
                if url_host(&url).is_some_and(|host| host.contains('.') || host == "localhost") {
                    let range = segment_start + start..segment_start + start + link.len();
                    links.push((range, url));
                }
            }
        }
        segment_start = delimiter_end;
    }
    links
}

/// Pages read by one request before asking the user whether to go on.
const PAGES_PER_LOAD: usize = 5;

#[derive(Debug)]
pub struct SharedHistory {
    pub items: Vec<SharedItem>,
    /// Encrypted history must be restored before older messages can load.
    pub restore: bool,
    pub paused: bool,
    pub failed: bool,
    cursor: Option<SharedCursor>,
    pages_left: usize,
    visited: HashSet<SharedCursor>,
    seen: HashSet<String>,
}

impl Default for SharedHistory {
    fn default() -> Self {
        Self {
            items: Vec::new(),
            restore: false,
            paused: false,
            failed: false,
            cursor: Some(SharedCursor::default()),
            pages_left: 0,
            visited: HashSet::new(),
            seen: HashSet::new(),
        }
    }
}

impl SharedHistory {
    /// Older messages exist and nothing blocks loading them.
    pub fn can_load(&self) -> bool {
        self.cursor.is_some() && !self.restore && !self.paused && !self.failed
    }

    /// Starts or resumes a load, also after a pause or a failure.
    pub fn begin(&mut self) {
        self.paused = false;
        self.failed = false;
        self.pages_left = PAGES_PER_LOAD;
    }

    /// The page to fetch next, or `None` when this load is over.
    pub fn next_page(&mut self) -> Option<SharedCursor> {
        if !self.can_load() {
            return None;
        }
        if self.pages_left == 0 {
            self.paused = true;
            return None;
        }
        self.pages_left -= 1;
        self.cursor.clone()
    }

    /// Adds the page fetched at `before`. Returns whether the load should go on: a page of plain
    /// text is not the end of an attachment search.
    pub fn accept(
        &mut self,
        before: &SharedCursor,
        page: SharedPage,
        tab: SharedTab,
        filter: Option<MediaFilter>,
    ) -> bool {
        let first_new = self.items.len();
        for item in page.messages.iter().rev().flat_map(SharedItem::from_message) {
            if self.seen.insert(item.id.clone()) {
                self.items.push(item);
            }
        }
        self.restore = page.restore;
        if let Some(next) = &page.next {
            if page.messages.is_empty() && next.token.is_none() {
                self.paused = true;
                return false;
            }
            let repeats_token = next.token.is_some() && next.token == before.token;
            if next == before || self.visited.contains(next) || repeats_token {
                self.failed = true;
                return false;
            }
            self.visited.insert(before.clone());
        }
        self.cursor = page.next;
        self.cursor.is_some() && !self.items[first_new..].iter().any(|item| item.matches(tab, filter))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn message(id: &str, text: &str, kinds: &[&str]) -> Message {
        let attachments = kinds.iter().map(|kind| MessageAttachment {
            id: format!("{id}-{kind}"),
            kind: (*kind).into(),
            url: "messengernative-media://media/1".into(),
            ..Default::default()
        });
        Message { id: id.into(), text: text.into(), attachments: attachments.collect(), ..Default::default() }
    }

    fn page(messages: Vec<Message>, more: bool) -> SharedPage {
        SharedPage::new(messages, more, None, false)
    }

    /// Runs one load against scripted pages and returns how many it fetched.
    fn load(history: &mut SharedHistory, pages: &mut Vec<SharedPage>, tab: SharedTab) -> usize {
        history.begin();
        let mut fetched = 0;
        while let Some(before) = history.next_page() {
            fetched += 1;
            if !history.accept(&before, pages.remove(0), tab, None) {
                break;
            }
        }
        fetched
    }

    #[test]
    fn skips_text_pages_until_a_match() {
        let mut history = SharedHistory::default();
        let mut pages = vec![
            page(vec![message("c", "hi", &[])], true),
            page(vec![message("b", "", &["file"])], true),
            page(vec![message("a", "", &["image"])], false),
        ];
        assert_eq!(load(&mut history, &mut pages, SharedTab::Files), 2);
        assert!(history.can_load() && history.items.len() == 1);
        assert_eq!(load(&mut history, &mut pages, SharedTab::Media), 1);
        assert!(!history.can_load() && !history.paused && !history.failed);
        assert_eq!(load(&mut history, &mut pages, SharedTab::Media), 0);
    }

    #[test]
    fn pauses_after_five_pages_and_resumes() {
        let mut history = SharedHistory::default();
        let mut pages: Vec<_> = (0..7).map(|i| page(vec![message(&i.to_string(), "text", &[])], true)).collect();
        assert_eq!(load(&mut history, &mut pages, SharedTab::Media), 5);
        assert!(history.paused && !history.can_load());
        history.begin();
        assert!(!history.paused && history.can_load());
    }

    #[test]
    fn empty_page_without_token_pauses() {
        let mut history = SharedHistory::default();
        assert_eq!(load(&mut history, &mut vec![page(vec![], true)], SharedTab::Media), 1);
        assert!(history.paused && !history.failed);
    }

    #[test]
    fn a_cursor_cycle_fails_instead_of_looping() {
        let mut history = SharedHistory::default();
        let repeated = || page(vec![message("a", "text", &[])], true);
        let mut pages = vec![repeated(), repeated()];
        assert_eq!(load(&mut history, &mut pages, SharedTab::Media), 2);
        assert!(history.failed && !history.can_load());
    }

    #[test]
    fn restore_stops_loading() {
        let mut history = SharedHistory::default();
        let blocked = SharedPage::new(vec![message("a", "", &[])], true, None, true);
        load(&mut history, &mut vec![blocked], SharedTab::Media);
        assert!(history.restore && !history.can_load() && !history.paused);
    }

    #[test]
    fn overlapping_pages_do_not_duplicate_items() {
        let mut history = SharedHistory::default();
        let mut pages = vec![
            page(vec![message("b", "", &["image"]), message("c", "", &["image"])], true),
            page(vec![message("a", "", &["image"]), message("b", "", &["image"])], false),
        ];
        load(&mut history, &mut pages, SharedTab::Media);
        load(&mut history, &mut pages, SharedTab::Media);
        let ids: Vec<_> = history.items.iter().map(|item| item.message_id.as_str()).collect();
        assert_eq!(ids, ["c", "b", "a"]);
    }

    #[test]
    fn finds_links_in_text() {
        assert_eq!(
            links_in("Xem https://a.vn/x?y=1, (http://b.com/z_(1)) và www.c.vn!"),
            ["https://a.vn/x?y=1", "http://b.com/z_(1)", "https://www.c.vn"]
        );
        assert_eq!(links_in("đây:HTTPS://Đ.vn"), ["HTTPS://Đ.vn"]);
        for text in ["", "a.b", "xhttp://a.vn", "https://", "file:///c:/x", "javascript://a.vn", "http://word"] {
            assert!(links_in(text).is_empty(), "{text}");
        }
    }

    #[test]
    fn items_keep_supported_kinds_and_safe_links_once() {
        let mut source = message("m", "https://a.vn https://a.vn", &["image", "sticker", "file"]);
        for url in ["https://a.vn", "javascript:alert(1)"] {
            source.attachments.push(MessageAttachment { kind: "link".into(), url: url.into(), ..Default::default() });
        }
        let kinds: Vec<_> = SharedItem::from_message(&source).into_iter().map(|item| item.attachment.kind).collect();
        assert_eq!(kinds, ["image", "file", "link"]);
    }

    #[test]
    fn hosts_come_from_web_urls_only() {
        assert_eq!(url_host("https://user@a.vn:80/x"), Some("a.vn"));
        assert_eq!(url_host("ftp://a.vn"), None);
        assert_eq!(url_host("https:///x"), None);
    }
}
