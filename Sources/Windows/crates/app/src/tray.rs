//! Notification-area icon: click opens the window, right-click shows recent chats and Quit.
use messenger_core::l10n::{Language, language};
use messenger_core::model::{ProviderId, WorkspaceConversation};
use tray_icon::menu::{Menu, MenuEvent, MenuItem, PredefinedMenuItem};
use tray_icon::{Icon, MouseButton, MouseButtonState, TrayIcon, TrayIconBuilder, TrayIconEvent};

const RECENT_LIMIT: usize = 6;
const TITLE_LIMIT: usize = 40;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TrayCommand {
    Open,
    /// Index into the conversations last passed to [`Tray::update`].
    OpenRecent(usize),
    Calls(ProviderId),
    Sync,
    Quit,
}

pub struct Tray {
    icon: TrayIcon,
    shown: Option<(usize, Vec<String>, Vec<ProviderId>, Language)>,
}

impl Tray {
    pub fn new(commands: async_channel::Sender<TrayCommand>) -> anyhow::Result<Self> {
        let clicks = commands.clone();
        TrayIconEvent::set_event_handler(Some(move |event| {
            if let TrayIconEvent::Click { button: MouseButton::Left, button_state: MouseButtonState::Up, .. } = event {
                let _ = clicks.try_send(TrayCommand::Open);
            }
        }));
        MenuEvent::set_event_handler(Some(std::sync::Arc::new(move |event: MenuEvent| {
            if let Some(command) = parse(event.id.as_ref()) {
                let _ = commands.try_send(command);
            }
        })));
        let icon = TrayIconBuilder::new()
            .with_tooltip("Messenger")
            .with_icon(Icon::from_resource(1, None)?)
            .with_menu_on_left_click(false)
            .build()?;
        Ok(Self { icon, shown: None })
    }

    /// Rebuilds the menu and tooltip when something visible changed.
    pub fn update(
        &mut self,
        unread: usize,
        recent: &[WorkspaceConversation],
        accounts: &[ProviderId],
    ) -> anyhow::Result<()> {
        let language = language();
        let titles: Vec<String> = recent.iter().take(RECENT_LIMIT).map(|c| label(&c.conversation.title)).collect();
        let calls: Vec<ProviderId> = accounts.iter().copied().filter(|provider| supports_calls(*provider)).collect();
        let next = (unread, titles, calls, language);
        if self.shown.as_ref() == Some(&next) {
            return Ok(());
        }
        let menu = Menu::new();
        menu.append(&MenuItem::with_id("open", language.pick("Mở Messenger", "Open Messenger"), true, None))?;
        menu.append(&PredefinedMenuItem::separator())?;
        for (index, title) in next.1.iter().enumerate() {
            menu.append(&MenuItem::with_id(format!("recent:{index}"), title, true, None))?;
        }
        let calls = &next.2;
        if !next.1.is_empty() || !calls.is_empty() {
            menu.append(&PredefinedMenuItem::separator())?;
        }
        for provider in calls {
            let title = call_label(*provider, language);
            let id = format!("calls:{}", provider.as_str());
            menu.append(&MenuItem::with_id(id, title, true, None))?;
        }
        if !calls.is_empty() {
            menu.append(&PredefinedMenuItem::separator())?;
        }
        menu.append(&MenuItem::with_id("sync", language.pick("Đồng bộ tin nhắn", "Sync messages"), true, None))?;
        menu.append(&MenuItem::with_id("quit", language.pick("Thoát", "Quit"), true, None))?;
        self.icon.set_menu(Some(Box::new(menu)));
        self.icon.set_tooltip(Some(if unread > 0 { format!("Messenger ({unread})") } else { "Messenger".into() }))?;
        self.shown = Some(next);
        Ok(())
    }
}

fn supports_calls(provider: ProviderId) -> bool {
    matches!(provider, ProviderId::Messenger | ProviderId::Instagram)
}

fn call_provider(name: &str) -> Option<ProviderId> {
    ProviderId::ALL
        .into_iter()
        .find(|provider| supports_calls(*provider) && provider.as_str() == name)
}

fn call_label(provider: ProviderId, language: Language) -> String {
    language.pick(
        format!("Phiên gọi {}…", provider.title()),
        format!("{} call session…", provider.title()),
    )
}

fn parse(id: &str) -> Option<TrayCommand> {
    match id {
        "open" => Some(TrayCommand::Open),
        "sync" => Some(TrayCommand::Sync),
        "quit" => Some(TrayCommand::Quit),
        _ => {
            if let Some(name) = id.strip_prefix("calls:") {
                return call_provider(name).map(TrayCommand::Calls);
            }
            id.strip_prefix("recent:")?.parse().ok().map(TrayCommand::OpenRecent)
        }
    }
}

/// Menu text: shortened, with `&` escaped so it isn't read as an access key.
fn label(title: &str) -> String {
    let mut text: String = title.chars().take(TITLE_LIMIT).collect();
    if title.chars().count() > TITLE_LIMIT {
        text.push('…');
    }
    text.replace('&', "&&")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn menu_ids_round_trip() {
        assert_eq!(parse("recent:3"), Some(TrayCommand::OpenRecent(3)));
        assert_eq!(parse("calls:messenger"), Some(TrayCommand::Calls(ProviderId::Messenger)));
        assert_eq!(parse("calls:instagram"), Some(TrayCommand::Calls(ProviderId::Instagram)));
        assert_eq!(parse("calls:zalo"), None);
        assert_eq!(parse("quit"), Some(TrayCommand::Quit));
        assert_eq!(parse("recent:x"), None);
    }

    #[test]
    fn call_labels_are_localized() {
        assert_eq!(call_label(ProviderId::Messenger, Language::Vi), "Phiên gọi Messenger…");
        assert_eq!(call_label(ProviderId::Instagram, Language::En), "Instagram call session…");
    }

    #[test]
    fn labels_are_escaped_and_shortened() {
        assert_eq!(label("A & B"), "A && B");
        assert_eq!(label(&"ă".repeat(50)).chars().count(), TITLE_LIMIT + 1);
    }
}
