//! Details panel of the open conversation: identity, quick actions and collapsible sections.
use std::collections::HashSet;
use std::time::Duration;

use gpui_kit::component::{
    Disableable as _, Icon, IconName, Sizable as _,
    button::{Button, ButtonVariants as _},
    h_flex,
    input::{Input, InputEvent, InputState},
    scroll::ScrollableElement as _,
    v_flex,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::{Key, language, tr};
use messenger_core::model::{Capabilities, Conversation, ProviderId};
use messenger_core::usecase::media_url::https_host;
use messenger_store::{GroupAction, Overlay, Session, ThreadAction, Workspace};
use messenger_ui::{Avatar, Glyph, glyph, palette};

use super::history::SharedTab;
use super::library::{Back, SharedLibrary};
use super::members::Members;
use super::{Confirmation, action_row, confirm, is_open, text};
use crate::composer::widgets::note;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub(super) enum Section {
    ChatInfo,
    Members,
    Manage,
    Media,
    Privacy,
}

impl Section {
    fn title(self) -> &'static str {
        tr(match self {
            Self::ChatInfo => Key::InfoChatSection,
            Self::Members => Key::MembersSection,
            Self::Manage => Key::ManageSection,
            Self::Media => Key::MediaSection,
            Self::Privacy => Key::PrivacySection,
        })
    }

    fn id(self) -> &'static str {
        match self {
            Self::ChatInfo => "section-chat-info",
            Self::Members => "section-members",
            Self::Manage => "section-manage",
            Self::Media => "section-media",
            Self::Privacy => "section-privacy",
        }
    }
}

pub struct ThreadInfo {
    pub(super) workspace: Entity<Workspace>,
    pub(super) members: Members,
    expanded: HashSet<Section>,
    library: Option<(Entity<SharedLibrary>, Subscription)>,
    rename: Entity<InputState>,
    renaming: bool,
    link_copied: bool,
    /// The conversation shown, to notice when another one opens.
    thread: (ProviderId, Option<String>),
    _subscriptions: [Subscription; 2],
}

impl ThreadInfo {
    pub fn new(workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let rename = cx.new(|cx| InputState::new(window, cx).placeholder(tr(Key::RenameThreadLabel)));
        let subscriptions = [
            cx.observe_in(&workspace, window, |this, _, window, cx| this.sync(window, cx)),
            cx.subscribe(&rename, |this, _, event: &InputEvent, cx| match event {
                InputEvent::PressEnter { .. } => this.save_name(cx),
                InputEvent::Change => cx.notify(),
                _ => {}
            }),
        ];
        let session = workspace.read(cx).active_session().read(cx);
        Self {
            thread: (session.provider, session.selected_thread_id.clone()),
            members: Members::new(&workspace, window, cx),
            workspace,
            expanded: HashSet::new(),
            library: None,
            rename,
            renaming: false,
            link_copied: false,
            _subscriptions: subscriptions,
        }
    }

    pub(super) fn session(&self, cx: &App) -> Entity<Session> {
        self.workspace.read(cx).active_session().clone()
    }

    fn sync(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let session = self.session(cx);
        let thread = (session.read(cx).provider, session.read(cx).selected_thread_id.clone());
        if thread != self.thread {
            self.thread = thread;
            self.library = None;
            self.renaming = false;
            self.link_copied = false;
            self.members.reset(window, cx);
            if self.expanded.contains(&Section::Members) {
                session.update(cx, |session, cx| session.load_participants(cx));
            }
        }
        cx.notify();
    }

    pub(super) fn open_overlay(&self, overlay: Overlay, cx: &mut App) {
        self.workspace.update(cx, |workspace, cx| workspace.open_overlay(overlay, cx));
    }

    fn toggle(&mut self, section: Section, cx: &mut Context<Self>) {
        if !self.expanded.remove(&section) {
            self.expanded.insert(section);
            if section == Section::Members {
                self.session(cx).update(cx, |session, cx| session.load_participants(cx));
            }
        }
        cx.notify();
    }

    fn open_library(&mut self, tab: SharedTab, window: &mut Window, cx: &mut Context<Self>) {
        let (workspace, session) = (self.workspace.clone(), self.session(cx));
        let library = cx.new(|cx| SharedLibrary::new(workspace, session, tab, window, cx));
        let back = cx.subscribe(&library, |this, _, _: &Back, cx| {
            this.library = None;
            cx.notify();
        });
        self.library = Some((library, back));
        cx.notify();
    }

    fn copy_link(&mut self, link: String, cx: &mut Context<Self>) {
        cx.write_to_clipboard(ClipboardItem::new_string(link));
        self.link_copied = true;
        cx.spawn(async move |this, cx| {
            cx.background_executor().timer(Duration::from_secs(2)).await;
            let _ = this.update(cx, |this, cx| {
                this.link_copied = false;
                cx.notify();
            });
        })
        .detach();
        cx.notify();
    }

    fn save_name(&mut self, cx: &mut Context<Self>) {
        let name = self.rename.read(cx).value().trim().to_owned();
        if !self.renaming || name.is_empty() {
            return;
        }
        self.renaming = false;
        self.session(cx).update(cx, |session, cx| session.group_action(GroupAction::Rename(name), cx));
        cx.notify();
    }

    fn header(&self, session: &Session, thread: &Thread, cx: &Context<Self>) -> Div {
        let colors = palette(cx);
        let muted = thread.row.is_some_and(|row| row.is_muted);
        let subtitle = thread.subtitle.clone().or_else(|| muted.then(|| tr(Key::MutedBadge).to_owned()));
        v_flex()
            .items_center()
            .gap_2()
            .pt(px(22.))
            .px_4()
            .child(
                Avatar::new(thread.title.clone(), px(82.))
                    .url(thread.avatar_url.clone())
                    .members(thread.row.and_then(|row| row.avatar_members.clone()))
                    .fetcher(session.media_fetcher()),
            )
            .child(
                div()
                    .text_size(px(18.))
                    .font_weight(FontWeight::BOLD)
                    .text_center()
                    .line_clamp(2)
                    .child(thread.title.clone()),
            )
            .children(subtitle.map(|subtitle| note(subtitle, false, cx)))
            .when(thread.is_e2ee, |this| {
                this.child(
                    h_flex()
                        .gap(px(6.))
                        .px(px(11.))
                        .py(px(4.))
                        .rounded_full()
                        .bg(colors.field)
                        .text_size(px(11.))
                        .font_weight(FontWeight::SEMIBOLD)
                        .text_color(colors.text_muted)
                        .child(glyph(Glyph::Lock, px(13.)))
                        .child(tr(Key::E2eeBadge)),
                )
            })
    }

    fn quick_actions(&self, session: &Session, thread: &Thread, cx: &Context<Self>) -> Div {
        let colors = palette(cx);
        let button = |id: &'static str, icon: Glyph, label: &'static str, selected: bool| {
            Button::new(id)
                .ghost()
                .flex_1()
                .min_w_0()
                .h(px(82.))
                .p_0()
                .accessibility_label(label)
                .child(
                    v_flex()
                        .size_full()
                        .items_center()
                        .gap_2()
                        .pt(px(4.))
                        .child(
                            div()
                                .flex()
                                .items_center()
                                .justify_center()
                                .size(px(38.))
                                .rounded_full()
                                .bg(if selected { colors.accent.opacity(0.18) } else { colors.field })
                                .child(
                                    glyph(icon, px(16.)).text_color(if selected { colors.accent } else { colors.text }),
                                ),
                        )
                        .child(
                            div()
                                .w_full()
                                .whitespace_normal()
                                .text_center()
                                .text_size(px(11.))
                                .line_clamp(2)
                                .text_color(colors.text_muted)
                                .child(label),
                        ),
                )
        };
        let link = profile_link(session.provider, &thread.href);
        let muted = thread.row.is_some_and(|row| row.is_muted);
        let (mute_icon, mute_label) =
            if muted { (Glyph::BellOff, Key::UnmuteButton) } else { (Glyph::Bell, Key::MuteButton) };
        let thread_id = thread.id.clone();
        let copy_label = if self.link_copied { text("Đã sao chép", "Copied") } else { tr(Key::ProfileButton) };
        h_flex()
            .px(px(10.))
            .gap_1()
            .children(link.map(|link| {
                button("info-copy-link", Glyph::UserCircle, copy_label, false)
                    .on_click(cx.listener(move |this, _, _, cx| this.copy_link(link.clone(), cx)))
            }))
            .when(thread.row.is_some(), |this| {
                this.child(button("info-mute", mute_icon, tr(mute_label), muted).on_click(cx.listener(
                    move |this, _, _, cx| {
                        let thread_id = thread_id.clone();
                        this.session(cx).update(cx, |session, cx| {
                            session.thread_action(ThreadAction::Mute(!muted), thread_id, cx);
                        });
                    },
                )))
            })
            .child(
                button("info-search", Glyph::Magnifier, tr(Key::Search), false)
                    .on_click(cx.listener(|this, _, _, cx| this.open_overlay(Overlay::QuickSwitcher, cx))),
            )
    }

    fn section(&self, section: Section, session: &Session, thread: &Thread, cx: &Context<Self>) -> Div {
        let colors = palette(cx);
        let expanded = self.expanded.contains(&section);
        let chevron = if expanded { IconName::ChevronUp } else { IconName::ChevronDown };
        v_flex()
            .gap(px(2.))
            .child(
                Button::new(section.id())
                    .ghost()
                    .w_full()
                    .h(px(44.))
                    .px(px(10.))
                    .rounded(px(9.))
                    .accessibility_label(section.title())
                    .aria_expanded(expanded)
                    .child(
                        h_flex()
                            .w_full()
                            .justify_between()
                            .text_size(px(13.5))
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_color(colors.text)
                            .child(section.title())
                            .child(Icon::new(chevron).with_size(px(14.)).text_color(colors.text_muted)),
                    )
                    .on_click(cx.listener(move |this, _, _, cx| this.toggle(section, cx))),
            )
            .when(expanded, |this| {
                this.child(match section {
                    Section::ChatInfo => self.chat_info(session, thread, cx),
                    Section::Members => self.members_section(session, cx),
                    Section::Manage => self.manage(session, thread, cx),
                    Section::Media => v_flex().children(SharedTab::ALL.map(|tab| {
                        let id = SharedString::from(format!("info-shared-{tab:?}"));
                        action_row(id, tab.icon(), tab.title(), colors.text)
                            .on_click(cx.listener(move |this, _, window, cx| this.open_library(tab, window, cx)))
                    })),
                    Section::Privacy => self.privacy(session, thread, cx),
                })
            })
    }

    fn chat_info(&self, session: &Session, thread: &Thread, cx: &Context<Self>) -> Div {
        let colors = palette(cx);
        let (icon, label) = if thread.is_e2ee {
            (Glyph::ShieldLock, text("Đoạn chat được mã hóa đầu cuối", "End-to-end encrypted chat"))
        } else {
            (Glyph::ChatRound, session.provider.title())
        };
        let row = || h_flex().min_h(px(44.)).pl(px(18.)).pr(px(10.)).gap(px(10.)).text_color(colors.text_muted);
        v_flex()
            .child(
                row()
                    .text_size(px(12.))
                    .child(glyph(icon, px(16.)).flex_none().text_color(colors.accent))
                    .child(label),
            )
            .child(row().text_size(px(11.)).child(div().min_w_0().truncate().child(format!("ID: {}", thread.id))))
    }

    fn manage(&self, session: &Session, thread: &Thread, cx: &Context<Self>) -> Div {
        let colors = palette(cx);
        let capabilities = session.capabilities;
        let messenger = session.provider == ProviderId::Messenger;
        let can_rename = thread.is_group && capabilities.contains(Capabilities::GROUP_MANAGEMENT);
        let (accept_id, archive) = (thread.id.clone(), (thread.id.clone(), thread.title.clone()));
        let error = session
            .thread_action_error
            .clone()
            .or_else(|| session.participant_error.clone().filter(|_| !self.expanded.contains(&Section::Members)));
        v_flex()
            .when(messenger, |this| {
                let label = text("Thay đổi biểu tượng cảm xúc", "Change emoji");
                this.child(
                    action_row("info-emoji", Glyph::SmileCircle, label, colors.text_muted)
                        .on_click(cx.listener(|this, _, _, cx| this.open_overlay(Overlay::Emoji, cx))),
                )
            })
            .when(messenger && !thread.is_group && !thread.is_e2ee, |this| {
                let label = text("Chỉnh sửa biệt danh", "Edit nicknames");
                this.child(
                    action_row("info-nicknames", Glyph::PenNewSquare, label, colors.accent)
                        .on_click(cx.listener(|this, _, _, cx| this.open_overlay(Overlay::Nicknames(None), cx))),
                )
            })
            .when(can_rename && self.renaming, |this| {
                let empty = self.rename.read(cx).value().trim().is_empty();
                this.child(
                    h_flex()
                        .h(px(44.))
                        .pl(px(18.))
                        .pr(px(10.))
                        .gap(px(6.))
                        .on_key_down(cx.listener(|this, event: &KeyDownEvent, _, cx| {
                            if event.keystroke.key == "escape" {
                                cx.stop_propagation();
                                this.renaming = false;
                                cx.notify();
                            }
                        }))
                        .child(Input::new(&self.rename).id("info-rename-input").small())
                        .child(
                            Button::new("info-rename-save")
                                .small()
                                .label(tr(Key::SaveLabel))
                                .disabled(empty)
                                .on_click(cx.listener(|this, _, _, cx| this.save_name(cx))),
                        ),
                )
            })
            .when(can_rename && !self.renaming, |this| {
                let title = thread.title.clone();
                this.child(
                    action_row("info-rename", Glyph::PenNewSquare, tr(Key::RenameThreadLabel), colors.accent).on_click(
                        cx.listener(move |this, _, window, cx| {
                            this.renaming = true;
                            this.rename.update(cx, |input, cx| {
                                input.set_value(title.clone(), window, cx);
                                input.focus(window, cx);
                            });
                            cx.notify();
                        }),
                    ),
                )
            })
            .when(thread.is_request(session), |this| {
                this.child(
                    action_row("info-accept", Glyph::InboxIn, tr(Key::AcceptRequestLabel), colors.accent).on_click(
                        cx.listener(move |this, _, _, cx| {
                            let thread_id = accept_id.clone();
                            this.session(cx).update(cx, |session, cx| session.accept_request(thread_id, cx));
                        }),
                    ),
                )
            })
            .when(capabilities.contains(Capabilities::CONVERSATION_MANAGEMENT), |this| {
                this.child(
                    action_row("info-archive", Glyph::InboxArchive, tr(Key::ArchiveThreadLabel), colors.text_muted)
                        .on_click(cx.listener(move |this, _, window, cx| {
                            let (thread_id, title) = archive.clone();
                            let body = text(
                                "Đoạn chat sẽ chuyển vào Kho lưu trữ. Bạn có thể tìm lại ở đó.",
                                "The conversation moves to Archive, where you can find it again.",
                            );
                            let content = Confirmation {
                                title: language()
                                    .pick(format!("Lưu trữ “{title}”?"), format!("Archive “{title}”?"))
                                    .into(),
                                body: body.into(),
                                action: text("Lưu trữ", "Archive").into(),
                                destructive: false,
                            };
                            this.confirm_action(content, ThreadAction::Archive, thread_id, window, cx);
                        })),
                )
            })
            .children(error.map(|error| note(error, true, cx).px(px(18.)).py_1().line_clamp(3)))
    }

    fn privacy(&self, session: &Session, thread: &Thread, cx: &Context<Self>) -> Div {
        let colors = palette(cx);
        let capabilities = session.capabilities;
        let blocked = session.blocked_ids.contains(&thread.id);
        let can_block = capabilities.contains(Capabilities::BLOCKING) && !thread.is_group;
        let provider = session.provider;
        let (id, title) = (thread.id.clone(), thread.title.clone());
        let (delete_id, delete_title) = (id.clone(), title.clone());
        let leaves_group = provider == ProviderId::Instagram && thread.is_group;
        v_flex()
            .when(provider == ProviderId::Messenger, |this| {
                this.child(
                    action_row("info-restore", Glyph::ShieldLock, tr(Key::RestoreEncrypted), colors.accent)
                        .on_click(cx.listener(|this, _, _, cx| this.open_overlay(Overlay::Restore, cx))),
                )
            })
            .child(
                action_row("info-resync", Glyph::Refresh, tr(Key::ResyncChat), colors.text_muted).on_click(
                    cx.listener(|this, _, _, cx| {
                        this.session(cx).update(cx, |session, cx| session.force_sync(cx));
                    }),
                ),
            )
            .when(can_block, |this| {
                let label = if blocked { text("Bỏ chặn", "Unblock") } else { text("Chặn", "Block") };
                this.child(action_row("info-block", Glyph::Shield, label, colors.text_muted).on_click(cx.listener(
                    move |this, _, window, cx| {
                        if blocked {
                            let id = id.clone();
                            this.session(cx).update(cx, |session, cx| {
                                session.thread_action(ThreadAction::Block(false), id, cx);
                            });
                            return;
                        }
                        let network = provider.title();
                        let content = Confirmation {
                            title: language().pick(format!("Chặn “{title}”?"), format!("Block “{title}”?")).into(),
                            body: language()
                                .pick(
                                    format!("Người này sẽ không thể nhắn tin cho bạn trên {network}."),
                                    format!("This person won’t be able to message you on {network}."),
                                )
                                .into(),
                            action: text("Chặn", "Block").into(),
                            destructive: true,
                        };
                        this.confirm_action(content, ThreadAction::Block(true), id.clone(), window, cx);
                    },
                )))
            })
            .when(capabilities.contains(Capabilities::DELETION), |this| {
                let label = text("Xóa đoạn chat", "Delete chat");
                this.child(action_row("info-delete", Glyph::CloseCircle, label, colors.danger).on_click(cx.listener(
                    move |this, _, window, cx| {
                        let title = &delete_title;
                        let body = if leaves_group {
                            text(
                                "Bạn cũng sẽ rời nhóm này. Không thể hoàn tác.",
                                "You also leave this group. This can’t be undone.",
                            )
                        } else {
                            text(
                                "Đoạn chat sẽ bị xóa khỏi tài khoản của bạn. Không thể hoàn tác.",
                                "The conversation is removed from your account. This can’t be undone.",
                            )
                        };
                        let content = Confirmation {
                            title: language().pick(format!("Xóa “{title}”?"), format!("Delete “{title}”?")).into(),
                            body: body.into(),
                            action: tr(Key::Delete).into(),
                            destructive: true,
                        };
                        this.confirm_action(content, ThreadAction::Delete, delete_id.clone(), window, cx);
                    },
                )))
            })
    }

    /// Asks first, then acts on the conversation the question named even if another one opened.
    fn confirm_action(
        &self,
        content: Confirmation,
        action: ThreadAction,
        thread_id: String,
        window: &mut Window,
        cx: &mut App,
    ) {
        let session = self.session(cx);
        let run = move |cx: &mut App| {
            session.update(cx, |session, cx| session.thread_action(action, thread_id.clone(), cx));
        };
        confirm(content, run, window, cx);
    }
}

/// What the panel shows about the open conversation, from its header when loaded, else its row.
struct Thread<'a> {
    id: String,
    title: String,
    subtitle: Option<String>,
    avatar_url: Option<String>,
    href: String,
    is_e2ee: bool,
    is_group: bool,
    row: Option<&'a Conversation>,
}

impl<'a> Thread<'a> {
    fn of(session: &'a Session) -> Option<Self> {
        let id = session.selected_thread_id.clone()?;
        let row = session.active_thread();
        let header = session.header.as_ref().filter(|header| is_open(session, &header.thread_id));
        Some(Self {
            title: header.map(|h| &h.title).or(row.map(|row| &row.title)).cloned().unwrap_or_default(),
            subtitle: header
                .map(|header| header.subtitle.clone())
                // The encryption badge below already says this.
                .filter(|subtitle| !subtitle.is_empty() && subtitle != "End-to-end encrypted"),
            avatar_url: header.and_then(|h| h.avatar_url.clone()).or_else(|| row?.avatar_url.clone()),
            href: header.map(|h| &h.href).or(row.map(|row| &row.href)).cloned().unwrap_or_default(),
            is_e2ee: header.map(|h| h.is_e2ee).or(row.map(|row| row.is_e2ee)).unwrap_or_default(),
            is_group: session.is_group(&id),
            row,
            id,
        })
    }

    fn is_request(&self, session: &Session) -> bool {
        session.capabilities.contains(Capabilities::MESSAGE_REQUESTS)
            && self.row.is_some_and(|row| row.folder.as_deref() == Some("pending"))
    }

    fn sections(&self, session: &Session) -> Vec<Section> {
        let has = |capability| session.capabilities.contains(capability);
        let manage = has(Capabilities::CONVERSATION_MANAGEMENT)
            || self.is_request(session)
            || (self.is_group && has(Capabilities::GROUP_MANAGEMENT));
        let mut sections = vec![Section::ChatInfo];
        sections.extend(self.is_group.then_some(Section::Members));
        sections.extend(manage.then_some(Section::Manage));
        sections.extend([Section::Media, Section::Privacy]);
        sections
    }
}

/// Web link to the conversation; `None` when the provider has none.
fn profile_link(provider: ProviderId, href: &str) -> Option<String> {
    let host = https_host(href).map(|(host, _)| host);
    match (provider, host.as_deref()) {
        (ProviderId::Messenger, None) if href.starts_with('/') && !href.starts_with("//") => {
            Some(format!("https://www.messenger.com{href}"))
        }
        (ProviderId::Messenger, Some("www.messenger.com" | "www.facebook.com"))
        | (ProviderId::Instagram, Some("www.instagram.com")) => Some(href.to_owned()),
        _ => None,
    }
}

impl Render for ThreadInfo {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        if let Some((library, _)) = &self.library {
            return library.clone().into_any_element();
        }
        let cx: &Context<Self> = cx;
        let entity = self.session(cx);
        let session = entity.read(cx);
        let Some(thread) = Thread::of(session) else { return Empty.into_any_element() };
        let sections = thread.sections(session);
        v_flex()
            .id("thread-info")
            .size_full()
            .gap(px(22.))
            .text_color(palette(cx).text)
            .child(self.header(session, &thread, cx))
            .child(self.quick_actions(session, &thread, cx))
            .child(div().flex_none().h(px(1.)).mx(px(20.)).bg(palette(cx).panel_border))
            .child(
                v_flex()
                    .px(px(10.))
                    .pb(px(16.))
                    .gap(px(2.))
                    .children(sections.into_iter().map(|section| self.section(section, session, &thread, cx))),
            )
            .overflow_y_scrollbar()
            .into_any_element()
    }
}

#[cfg(test)]
mod tests {
    use messenger_core::model::ProviderId::{Instagram, Messenger, Zalo};

    use super::profile_link;

    #[test]
    fn links_only_point_at_the_provider() {
        assert_eq!(profile_link(Messenger, "/t/1/").as_deref(), Some("https://www.messenger.com/t/1/"));
        let instagram = "https://www.instagram.com/direct/t/1/";
        assert_eq!(profile_link(Instagram, instagram).as_deref(), Some(instagram));
        for (provider, href) in
            [(Messenger, "//evil.com/"), (Instagram, "https://evil.com/"), (Instagram, "/t/1"), (Zalo, "")]
        {
            assert_eq!(profile_link(provider, href), None);
        }
    }
}
