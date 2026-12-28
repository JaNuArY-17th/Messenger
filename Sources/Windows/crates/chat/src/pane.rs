//! The conversation pane: header, banners, message list and composer.
use gpui_kit::component::{
    Disableable as _, Sizable as _,
    button::{Button, ButtonVariants as _},
    h_flex,
    skeleton::Skeleton,
    v_flex,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::{Key, Language, language, tr};
use messenger_core::model::{
    AccountId, CallDestination, CallKind, Capabilities, ProviderId, UncertainSend, resolve_typing_senders,
    typing_subtitle,
};
use messenger_store::{ConnectionState, Overlay, Session, Workspace};
use messenger_ui::{Avatar, EmojiText, Glyph, MediaImage, glyph, palette};

use crate::composer::Composer;
use crate::composer::widgets::{chat_accent, chat_theme, icon_button, theme_color};
use crate::messages::MessageList;

#[derive(Clone, Debug, PartialEq)]
pub enum ChatEvent {
    /// The user wants the collapsed inbox back.
    ExpandInbox,
    Call(CallDestination, CallKind),
}

pub struct ChatPane {
    workspace: Entity<Workspace>,
    messages: Entity<MessageList>,
    composer: Entity<Composer>,
    inbox_collapsed: bool,
    _subscriptions: [Subscription; 1],
}

impl EventEmitter<ChatEvent> for ChatPane {}

impl ChatPane {
    pub fn new(workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let observer = cx.observe(&workspace, |_, _, cx| cx.notify());
        Self {
            messages: cx.new(|cx| MessageList::new(workspace.clone(), window, cx)),
            composer: cx.new(|cx| Composer::new(workspace.clone(), window, cx)),
            workspace,
            inbox_collapsed: false,
            _subscriptions: [observer],
        }
    }

    pub fn set_inbox_collapsed(&mut self, collapsed: bool, cx: &mut Context<Self>) {
        if self.inbox_collapsed != collapsed {
            self.inbox_collapsed = collapsed;
            cx.notify();
        }
    }

    pub fn focus_composer(&self, window: &mut Window, cx: &mut Context<Self>) {
        self.composer.update(cx, |composer, cx| composer.focus(window, cx));
    }

    fn session<'a>(&self, cx: &'a App) -> &'a Entity<Session> {
        self.workspace.read(cx).active_session()
    }

    fn update_session(&self, cx: &mut Context<Self>, update: impl FnOnce(&mut Session, &mut Context<Session>)) {
        let session = self.session(cx).clone();
        session.update(cx, update);
    }

    fn render_header(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        let session = self.session(cx).read(cx);
        let theme = chat_theme(session);
        let accent = chat_accent(session, cx);
        let themed = |pick: fn(&messenger_core::model::ConversationTheme) -> &Option<String>| {
            theme.and_then(|theme| theme_color(pick(theme).as_deref()))
        };
        let title_color = themed(|t| &t.title).unwrap_or(colors.text);
        let subtitle_color = themed(|t| &t.subtitle).unwrap_or(colors.text_muted);
        let background = themed(|t| &t.header);

        let header = session.header.as_ref().filter(|h| Some(&h.thread_id) == session.selected_thread_id.as_ref());
        let thread = session.active_thread();
        let identity = match header.map(|h| &h.title).or(thread.map(|t| &t.title)) {
            None => h_flex()
                .gap(px(11.))
                .child(Skeleton::new().size(px(34.)).rounded(px(17.)))
                .child(Skeleton::new().w(px(132.)).h(px(14.)).rounded(px(6.))),
            Some(title) => {
                let avatar = header.and_then(|h| h.avatar_url.clone()).or_else(|| thread?.avatar_url.clone());
                let is_group = header
                    .and_then(|h| h.is_group)
                    .unwrap_or_else(|| session.selected_thread_id.as_ref().is_some_and(|id| session.is_group(id)));
                let subtitle = if session.is_other_typing {
                    let senders = resolve_typing_senders(
                        &session.typing_senders,
                        session.active_messages(),
                        is_group,
                        avatar.as_deref(),
                        title.as_str(),
                    );
                    let text = typing_subtitle(
                        &senders,
                        is_group,
                        language() == Language::Vi,
                        tr(Key::TypingIndicator),
                    );
                    Some((SharedString::from(text), accent, FontWeight::SEMIBOLD))
                } else {
                    header
                        .map(|h| SharedString::from(h.subtitle.clone()))
                        .filter(|text| !text.is_empty() && text != "End-to-end encrypted")
                        .map(|text| (text, subtitle_color, FontWeight::NORMAL))
                };
                h_flex()
                    .min_w_0()
                    .gap(px(11.))
                    .child(
                        Avatar::new(title.clone(), px(34.))
                            .url(avatar)
                            .members(thread.and_then(|t| t.avatar_members.clone()))
                            .fetcher(session.media_fetcher()),
                    )
                    .child(
                        v_flex()
                            .min_w_0()
                            .gap(px(1.5))
                            .child(
                                div()
                                    .truncate()
                                    .text_size(px(14.5))
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .text_color(title_color)
                                    .child(EmojiText::new(title.clone())),
                            )
                            .children(subtitle.map(|(text, color, weight)| {
                                div().truncate().text_size(px(11.)).font_weight(weight).text_color(color).child(text)
                            })),
                    )
            }
        };

        let can_call = matches!(session.provider, ProviderId::Messenger | ProviderId::Instagram);
        let destination = call_destination(session);
        let show_info = self.workspace.read(cx).show_info;
        let round = |button: Button| button.size(px(34.)).rounded(px(17.));
        let calls = can_call.then(|| {
            [
                (CallKind::Audio, "audio-call", Glyph::Phone, language().pick("Gọi thoại", "Audio call")),
                (CallKind::Video, "video-call", Glyph::Videocamera, language().pick("Gọi video", "Video call")),
            ]
            .map(|(kind, id, icon, label)| {
                let destination = destination.clone();
                round(icon_button(id, icon, px(19.2), accent, label)).disabled(destination.is_none()).on_click(
                    cx.listener(move |_, _, _, cx| {
                        if let Some(destination) = destination.clone() {
                            cx.emit(ChatEvent::Call(destination, kind));
                        }
                    }),
                )
            })
        });

        h_flex()
            .flex_none()
            .w_full()
            .h(px(56.))
            .px(px(16.))
            .gap(px(11.))
            .border_b_1()
            .border_color(colors.panel_border)
            .when_some(background, |this, color| this.bg(color))
            .when(self.inbox_collapsed, |this| {
                let label = language().pick("Hiện danh sách đoạn chat", "Show chat list");
                this.child(
                    round(icon_button("expand-inbox", Glyph::PanelLeftOpen, px(16.), title_color, label))
                        .bg(colors.field)
                        .on_click(cx.listener(|_, _, _, cx| cx.emit(ChatEvent::ExpandInbox))),
                )
            })
            .child(div().flex_1().min_w_0().child(identity))
            .child(
                h_flex().flex_none().gap(px(6.)).children(calls.into_iter().flatten()).child(
                    round(icon_button(
                        "thread-info",
                        Glyph::InfoCircle,
                        px(19.2),
                        if show_info { colors.text } else { accent },
                        tr(Key::ThreadInfoHelp),
                    ))
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.workspace.update(cx, |workspace, cx| workspace.toggle_info(cx));
                    })),
                ),
            )
    }

    /// Connection and encryption notices, under the header.
    fn render_top_banner(&self, cx: &mut Context<Self>) -> Option<AnyElement> {
        let colors = palette(cx);
        let session = self.session(cx).read(cx);
        let provider = session.provider;
        // The empty message list already asks for the restore with a full explanation.
        let restore = session.restore.needed && !session.active_messages().is_empty();
        let sync = |cx: &mut Context<Self>| {
            Button::new("reconnect")
                .small()
                .label(tr(Key::Retry))
                .on_click(cx.listener(|this, _, _, cx| this.update_session(cx, |session, cx| session.force_sync(cx))))
        };
        let (icon, color, text, action) = match session.connection {
            ConnectionState::Expired => (
                Glyph::Key,
                colors.danger,
                language().pick("Phiên đăng nhập đã hết hạn", "Your session has expired"),
                Some(
                    Button::new("sign-in-again")
                        .small()
                        .label(language().pick("Đăng nhập lại", "Sign in again"))
                        .on_click(cx.listener(move |this, _, _, cx| this.open(Overlay::Connect(provider), cx))),
                ),
            ),
            ConnectionState::Failed => (
                Glyph::DangerTriangle,
                colors.danger,
                language().pick("Không kết nối được", "Couldn’t connect"),
                Some(sync(cx)),
            ),
            ConnectionState::Offline => {
                (Glyph::DangerTriangle, colors.warning, tr(Key::CachedHistoryOffline), Some(sync(cx)))
            }
            ConnectionState::Reconnecting => (Glyph::Refresh, colors.text_muted, tr(Key::Connecting), None),
            ConnectionState::Online | ConnectionState::Syncing if restore => (
                Glyph::ShieldLock,
                colors.accent,
                tr(Key::EncryptedRestorePromptTitle),
                Some(
                    Button::new("restore-history")
                        .small()
                        .label(tr(Key::RestoreEncryptedMessages))
                        .on_click(cx.listener(|this, _, _, cx| this.open(Overlay::Restore, cx))),
                ),
            ),
            ConnectionState::Online | ConnectionState::Syncing => return None,
        };
        Some(banner("connection-banner", icon, color, text, cx).children(action).into_any_element())
    }

    fn open(&self, overlay: Overlay, cx: &mut Context<Self>) {
        self.workspace.update(cx, |workspace, cx| workspace.open_overlay(overlay, cx));
    }

    /// Questions about this conversation, above the composer.
    fn render_bottom_banners(&self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let colors = palette(cx);
        let session = self.session(cx).read(cx);
        let mut banners = Vec::new();
        let is_request = session.capabilities.contains(Capabilities::MESSAGE_REQUESTS)
            && session.active_thread().is_some_and(|thread| thread.folder.as_deref() == Some("pending"));
        let request = session.selected_thread_id.clone().filter(|_| is_request);
        let uncertain = uncertain_send(session).cloned();
        let can_discard = session.capabilities.contains(Capabilities::OUTBOX_RESOLUTION);

        if let Some(thread_id) = request {
            let text = language().pick(
                "Người này muốn nhắn tin cho bạn. Họ chưa biết bạn đã xem tin nhắn.",
                "This person wants to message you. They don’t know you’ve seen this yet.",
            );
            banners.push(
                banner("request-banner", Glyph::InboxIn, colors.accent, text, cx)
                    .child(Button::new("accept-request").primary().small().label(tr(Key::AcceptRequestLabel)).on_click(
                        cx.listener(move |this, _, _, cx| {
                            let id = thread_id.clone();
                            this.update_session(cx, |session, cx| session.accept_request(id, cx));
                        }),
                    ))
                    .into_any_element(),
            );
        }
        if let Some(send) = uncertain {
            let resolve = |id: &'static str, label: &'static str, delivered: bool, cx: &mut Context<Self>| {
                let request_id = send.client_request_id.clone();
                Button::new(id).small().label(label).on_click(cx.listener(move |this, _, _, cx| {
                    let request_id = request_id.clone();
                    this.update_session(cx, |session, cx| session.resolve_uncertain(request_id, delivered, cx));
                }))
            };
            let discard = language().pick("Đã kiểm tra, chưa gửi", "Checked, not sent");
            banners.push(
                banner("uncertain-banner", Glyph::DangerTriangle, colors.warning, tr(Key::UncertainSendWarning), cx)
                    .child(resolve("confirm-delivered", tr(Key::ConfirmSendDelivered), true, cx))
                    .when(can_discard, |this| this.child(resolve("confirm-not-sent", discard, false, cx)))
                    .into_any_element(),
            );
        }
        banners
    }

    fn send_dropped(&mut self, paths: &ExternalPaths, cx: &mut Context<Self>) {
        let paths = paths.paths().to_vec();
        if can_drop(self.session(cx).read(cx)) && !paths.is_empty() {
            self.update_session(cx, |session, cx| session.send_files(paths, cx));
        }
    }
}

fn can_drop(session: &Session) -> bool {
    session.selected_thread_id.is_some() && session.capabilities.contains(Capabilities::ATTACHMENTS)
}

fn uncertain_send(session: &Session) -> Option<&UncertainSend> {
    let thread = session.selected_thread_id.as_ref()?;
    session.uncertain_sends.iter().find(|send| &send.thread_id == thread)
}

fn banner(id: &'static str, icon: Glyph, color: Hsla, text: &'static str, cx: &App) -> Stateful<Div> {
    h_flex()
        .id(id)
        .role(Role::Status)
        .aria_label(text)
        .flex_none()
        .flex_wrap()
        .mx(px(10.))
        .my(px(4.))
        .px(px(14.))
        .py(px(7.))
        .gap(px(8.))
        .rounded(px(10.))
        .bg(color.opacity(0.1))
        .child(glyph(icon, px(14.)).flex_none().text_color(color))
        .child(
            div()
                .flex_1()
                .min_w(px(160.))
                .text_size(px(12.))
                .font_weight(FontWeight::MEDIUM)
                .text_color(palette(cx).text)
                .child(text),
        )
}

fn call_destination(session: &Session) -> Option<CallDestination> {
    let thread_id = session.selected_thread_id.clone()?;
    let account = AccountId { provider: session.provider, value: session.account_id.clone()? };
    let header = session.header.as_ref().filter(|header| header.thread_id == thread_id);
    let thread = session.active_thread();
    let is_e2ee = thread.is_some_and(|t| t.is_e2ee) || header.is_some_and(|h| h.is_e2ee);
    let url = [thread.map(|t| &t.href), header.map(|h| &h.href)]
        .into_iter()
        .flatten()
        .find_map(|href| call_url(session.provider, href, is_e2ee))?;
    Some(CallDestination {
        account,
        thread_id,
        title: header.map(|h| &h.title).or(thread.map(|t| &t.title)).cloned().unwrap_or_default(),
        url,
        avatar_url: header.and_then(|h| h.avatar_url.clone()).or_else(|| thread?.avatar_url.clone()),
    })
}

/// The provider's web page for a conversation. Anything but a plain thread link is refused.
fn call_url(provider: ProviderId, href: &str, is_e2ee: bool) -> Option<String> {
    let hosts: &[&str] = match provider {
        ProviderId::Messenger => &["messenger.com", "www.messenger.com"],
        ProviderId::Instagram => &["instagram.com", "www.instagram.com"],
        ProviderId::Zalo | ProviderId::Telegram | ProviderId::WhatsApp => return None,
    };
    let path = match href.strip_prefix("https://") {
        Some(rest) => {
            let (host, path) = rest.split_once('/')?;
            hosts.contains(&host.to_ascii_lowercase().as_str()).then_some(path)?
        }
        None if provider == ProviderId::Messenger => href.strip_prefix('/')?,
        None => return None,
    };
    let path = path.split(['?', '#']).next()?;
    let segments: Vec<&str> = path.split('/').filter(|segment| !segment.is_empty()).collect();
    match (provider, segments.as_slice()) {
        (ProviderId::Messenger, ["t", id] | ["e2ee", "t", id]) if id.bytes().all(|b| b.is_ascii_digit()) => {
            let encrypted = is_e2ee || segments[0] == "e2ee";
            Some(format!("https://www.messenger.com/{}t/{id}", if encrypted { "e2ee/" } else { "" }))
        }
        (ProviderId::Instagram, ["direct", "t", id])
            if id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-') =>
        {
            Some(format!("https://www.instagram.com/direct/t/{id}/"))
        }
        _ => None,
    }
}

impl Render for ChatPane {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        let session = self.session(cx).read(cx);
        if session.selected_thread_id.is_none() {
            return v_flex()
                .size_full()
                .items_center()
                .justify_center()
                .gap(px(12.))
                .text_size(px(14.))
                .text_color(colors.text_muted)
                .when(self.inbox_collapsed, |this| {
                    let label = language().pick("Hiện danh sách đoạn chat", "Show chat list");
                    this.child(
                        Button::new("expand-inbox")
                            .label(label)
                            .on_click(cx.listener(|_, _, _, cx| cx.emit(ChatEvent::ExpandInbox))),
                    )
                })
                .child(glyph(Glyph::ChatRoundDots, px(32.)).text_color(colors.text_muted))
                .child(tr(Key::NoThreadSelected))
                .into_any_element();
        }
        let accent = chat_accent(session, cx);
        let theme = chat_theme(session);
        let wallpaper = theme
            .and_then(|theme| theme.wallpaper_url())
            .map(|url| MediaImage::new(url.to_owned(), session.media_fetcher()).absolute().inset_0().size_full());
        let background = theme.and_then(|theme| theme_color(theme.background.as_deref()));
        let accepts_files = can_drop(session);
        let drop_hint = h_flex()
            .id("drop-hint")
            .invisible()
            .absolute()
            .inset_0()
            .justify_center()
            .bg(colors.scrim)
            .border_2()
            .border_dashed()
            .border_color(accent.opacity(0.75))
            .when(accepts_files, |this| {
                this.group_drag_over::<ExternalPaths>("chat-pane", |style| style.visible())
            })
            .child(
                v_flex()
                    .items_center()
                    .gap(px(10.))
                    .px(px(24.))
                    .py(px(18.))
                    .rounded(px(14.))
                    .bg(colors.overlay)
                    .shadow_lg()
                    .text_size(px(15.))
                    .font_weight(FontWeight::SEMIBOLD)
                    .text_color(colors.text)
                    .child(glyph(Glyph::FileSend, px(30.)).text_color(accent))
                    .child(tr(Key::DropFileToSend)),
            );

        v_flex()
            .id("chat-pane")
            .group("chat-pane")
            .relative()
            .size_full()
            .overflow_hidden()
            .when_some(background, |this, color| this.bg(color))
            .children(wallpaper)
            .child(self.render_header(cx))
            .children(self.render_top_banner(cx))
            .child(div().flex_1().min_h_0().child(self.messages.clone()))
            .children(self.render_bottom_banners(cx))
            .child(self.composer.clone())
            .when(accepts_files, |this| {
                this.on_drop(cx.listener(|this, paths: &ExternalPaths, _, cx| this.send_dropped(paths, cx)))
            })
            .child(drop_hint)
            .into_any_element()
    }
}

#[cfg(test)]
mod tests {
    use messenger_core::model::ProviderId::{Instagram, Messenger, Zalo};

    use super::call_url;

    #[test]
    fn call_urls_accept_thread_links_only() {
        let url = |provider, href, e2ee| call_url(provider, href, e2ee);
        assert_eq!(url(Messenger, "/t/42/", false).as_deref(), Some("https://www.messenger.com/t/42"));
        assert_eq!(url(Messenger, "/t/42/", true).as_deref(), Some("https://www.messenger.com/e2ee/t/42"));
        assert_eq!(
            url(Messenger, "https://www.messenger.com/e2ee/t/42?x=1", false).as_deref(),
            Some("https://www.messenger.com/e2ee/t/42")
        );
        assert_eq!(
            url(Instagram, "https://instagram.com/direct/t/a_b-1", false).as_deref(),
            Some("https://www.instagram.com/direct/t/a_b-1/")
        );
        for bad in ["", "/t/", "/t/abc", "/settings", "//evil.example/t/1", "https://evil.example/t/1", "javascript:/t/1"] {
            assert_eq!(url(Messenger, bad, false), None, "{bad}");
        }
        assert_eq!(url(Instagram, "/direct/t/1", false), None);
        assert_eq!(url(Instagram, "https://user@www.instagram.com/direct/t/1", false), None);
        assert_eq!(url(Zalo, "/t/1", false), None);
    }
}
