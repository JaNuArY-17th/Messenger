//! What can be done with a conversation, shared by the context menu and the hover button.
use messenger_core::l10n::{Key, Language};
use messenger_core::model::{Capabilities, Conversation};
use messenger_store::ThreadAction;

#[derive(Clone, Debug, PartialEq)]
pub enum Command {
    Thread(ThreadAction),
    /// Starts selecting several conversations.
    Select,
    CopyLink(String),
}

impl Command {
    pub fn needs_confirmation(&self) -> bool {
        matches!(self, Self::Thread(ThreadAction::Delete | ThreadAction::Block(true)))
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Entry {
    pub label: &'static str,
    pub command: Command,
    pub starts_section: bool,
    pub danger: bool,
}

pub struct Target<'a> {
    pub thread: &'a Conversation,
    pub capabilities: Capabilities,
    pub is_direct: bool,
    pub is_pinned: bool,
    pub is_blocked: bool,
    /// The unified inbox has no multi-selection.
    pub is_unified: bool,
}

pub fn entries(target: &Target, lang: Language) -> Vec<Entry> {
    let &Target { thread, capabilities, is_direct, is_pinned, is_blocked, is_unified } = target;
    let mut list = Vec::new();
    let mut add = |label, command, starts_section, danger| {
        list.push(Entry { label, command, starts_section, danger });
    };
    let action = Command::Thread;

    if thread.is_unread {
        add(lang.pick("Đánh dấu đã đọc", "Mark as read"), action(ThreadAction::MarkRead), false, false);
    }
    let mute = if thread.is_muted { Key::UnmuteButton } else { Key::MuteButton };
    add(mute.text(lang), action(ThreadAction::Mute(!thread.is_muted)), false, false);
    if is_direct {
        add(lang.pick("Xem trang cá nhân", "View profile"), action(ThreadAction::OpenProfile), false, false);
    }
    if capabilities.contains(Capabilities::PINNING) {
        let label =
            if is_pinned { lang.pick("Bỏ ghim chat", "Unpin chat") } else { lang.pick("Ghim chat", "Pin chat") };
        add(label, action(ThreadAction::Pin(!is_pinned)), true, false);
    }
    if capabilities.contains(Capabilities::CONVERSATION_MANAGEMENT) {
        if !is_unified {
            add(lang.pick("Chọn đoạn chat", "Select chats"), Command::Select, false, false);
            if let Some(url) = messenger_url(&thread.href) {
                add(lang.pick("Sao chép liên kết", "Copy link"), Command::CopyLink(url), false, false);
            }
        }
        add(Key::ArchiveThreadLabel.text(lang), action(ThreadAction::Archive), !is_direct, false);
    }
    if capabilities.contains(Capabilities::BLOCKING) && is_direct {
        let label = if is_blocked { lang.pick("Bỏ chặn", "Unblock") } else { lang.pick("Chặn…", "Block…") };
        add(label, action(ThreadAction::Block(!is_blocked)), true, false);
    }
    if capabilities.contains(Capabilities::DELETION) {
        add(lang.pick("Xóa đoạn chat…", "Delete chat…"), action(ThreadAction::Delete), false, true);
    }
    list
}

/// Web address of a conversation. Only Messenger offers link copying.
fn messenger_url(href: &str) -> Option<String> {
    (href.starts_with('/') && !href.starts_with("//")).then(|| format!("https://www.messenger.com{href}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn labels(capabilities: Capabilities, is_direct: bool, is_unified: bool) -> Vec<&'static str> {
        let thread = Conversation { is_unread: true, href: "/t/1".into(), ..Default::default() };
        let target =
            Target { thread: &thread, capabilities, is_direct, is_pinned: false, is_blocked: false, is_unified };
        entries(&target, Language::En).into_iter().map(|entry| entry.label).collect()
    }

    #[test]
    fn capabilities_gate_entries() {
        assert_eq!(
            labels(Capabilities::MESSENGER, true, false),
            [
                "Mark as read",
                "Mute",
                "View profile",
                "Pin chat",
                "Select chats",
                "Copy link",
                "Archive conversation",
                "Block…",
                "Delete chat…"
            ]
        );
        assert_eq!(labels(Capabilities::ZALO, true, false), ["Mark as read", "Mute", "View profile", "Pin chat"]);
        assert_eq!(labels(Capabilities::INSTAGRAM, false, true), ["Mark as read", "Mute", "Pin chat", "Delete chat…"]);
    }

    #[test]
    fn toggles_reflect_the_current_state() {
        let thread = Conversation { is_muted: true, ..Default::default() };
        let target = Target {
            thread: &thread,
            capabilities: Capabilities::MESSENGER,
            is_direct: true,
            is_pinned: true,
            is_blocked: true,
            is_unified: true,
        };
        let commands: Vec<_> = entries(&target, Language::En).into_iter().map(|entry| entry.command).collect();
        for action in [ThreadAction::Mute(false), ThreadAction::Pin(false), ThreadAction::Block(false)] {
            assert!(commands.contains(&Command::Thread(action)), "{action:?}");
        }
        assert!(Command::Thread(ThreadAction::Block(true)).needs_confirmation());
        assert!(!Command::Thread(ThreadAction::Block(false)).needs_confirmation());
    }

    #[test]
    fn only_site_relative_links_are_copied() {
        assert_eq!(messenger_url("/t/1").as_deref(), Some("https://www.messenger.com/t/1"));
        assert_eq!(messenger_url("//evil.example"), None);
        assert_eq!(messenger_url("https://x.example"), None);
    }
}
