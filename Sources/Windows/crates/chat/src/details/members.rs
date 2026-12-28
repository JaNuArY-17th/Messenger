//! Members section of the details panel: list, admin controls and adding people.
use gpui_kit::component::{
    Disableable as _, Sizable as _,
    button::{Button, ButtonVariants as _},
    h_flex,
    input::{InputEvent, InputState},
    menu::{DropdownMenu as _, PopupMenuItem},
    v_flex,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::{Key, language, remove_member_confirm_message, tr};
use messenger_core::model::{Capabilities, ProviderId, ThreadParticipant};
use messenger_store::{ConnectionState, GroupAction, Overlay, Session, Workspace};
use messenger_ui::{Avatar, Glyph, palette};

use super::info::ThreadInfo;
use super::{Confirmation, confirm, is_open, spinner, text};
use crate::composer::widgets::{icon_button, note, search_field};

/// Rows shown before "show more"; large groups have hundreds of members.
const PAGE: usize = 50;

pub(super) struct Members {
    add: Entity<InputState>,
    limit: usize,
    _subscription: Subscription,
}

impl Members {
    pub fn new(workspace: &Entity<Workspace>, window: &mut Window, cx: &mut Context<ThreadInfo>) -> Self {
        let add = cx.new(|cx| InputState::new(window, cx).placeholder(tr(Key::AddMemberPlaceholder)));
        let workspace = workspace.clone();
        let subscription = cx.subscribe(&add, move |_, input, event: &InputEvent, cx| {
            if matches!(event, InputEvent::Change) {
                let query = input.read(cx).value().trim().to_owned();
                let session = workspace.read(cx).active_session().clone();
                session.update(cx, |session, cx| session.search_participants(query, cx));
                cx.notify();
            }
        });
        Self { add, limit: PAGE, _subscription: subscription }
    }

    pub fn reset(&mut self, window: &mut Window, cx: &mut Context<ThreadInfo>) {
        self.limit = PAGE;
        self.add.update(cx, |input, cx| input.set_value("", window, cx));
    }
}

/// Admin controls need the provider's confirmation that the user is an admin of this group.
fn can_manage(session: &Session) -> bool {
    session.capabilities.contains(Capabilities::GROUP_MANAGEMENT)
        && session.participants.iter().any(|member| member.is_self && member.is_admin == Some(true))
}

fn can_edit_nickname(session: &Session, member: &ThreadParticipant) -> bool {
    if session.connection != ConnectionState::Online {
        return false;
    }
    match session.provider {
        ProviderId::Messenger => {
            let e2ee = session.header.as_ref().is_some_and(|header| header.is_e2ee);
            !e2ee && session.participants.len() > 1 && session.participants.iter().any(|member| member.is_self)
        }
        ProviderId::Zalo => member.can_edit_nickname == Some(true) && !member.is_self,
        ProviderId::Instagram | ProviderId::Telegram | ProviderId::WhatsApp => false,
    }
}

impl ThreadInfo {
    pub(super) fn members_section(&self, session: &Session, cx: &Context<Self>) -> Div {
        let members = &session.participants;
        let hidden = members.len().saturating_sub(self.members.limit);
        let manage = can_manage(session);
        v_flex()
            .gap(px(2.))
            .when(session.capabilities.contains(Capabilities::GROUP_MANAGEMENT), |this| {
                this.child(self.add_people(session, cx))
            })
            .when(members.is_empty() && session.is_loading_participants, |this| this.child(spinner()))
            .when(
                members.is_empty() && !session.is_loading_participants && session.participant_error.is_none(),
                |this| this.child(note(tr(Key::NoMembersLabel), false, cx).px(px(18.)).py_2()),
            )
            .children(members.iter().take(self.members.limit).map(|member| self.member(member, manage, session, cx)))
            .when(hidden > 0, |this| {
                let label = language().pick(format!("Hiện thêm ({hidden})"), format!("Show more ({hidden})"));
                this.child(Button::new("members-more").ghost().small().label(label).on_click(cx.listener(
                    |this, _, _, cx| {
                        this.members.limit += PAGE;
                        cx.notify();
                    },
                )))
            })
            .when(members.first().is_some_and(|member| member.partial == Some(true)), |this| {
                let partial = text("Chỉ hiển thị một phần danh sách.", "Only some members are available.");
                this.child(note(partial, false, cx).px(px(18.)))
            })
            .children(
                session
                    .participant_error
                    .clone()
                    .map(|error| note(error, true, cx).px(px(18.)).py_1().line_clamp(3)),
            )
    }

    fn member(&self, member: &ThreadParticipant, manage: bool, session: &Session, cx: &Context<Self>) -> Div {
        let colors = palette(cx);
        let name = member.primary_name().to_owned();
        let nickname = Some(member.nickname.clone()).filter(|nickname| !nickname.is_empty() && *nickname != name);
        let badge = |label: &'static str| {
            div()
                .flex_none()
                .px(px(5.))
                .py(px(1.5))
                .rounded_full()
                .bg(colors.accent.opacity(0.14))
                .text_color(colors.accent)
                .text_size(px(9.5))
                .font_weight(FontWeight::SEMIBOLD)
                .child(label)
        };
        h_flex()
            .h(px(48.))
            .pl(px(18.))
            .pr(px(10.))
            .gap_2()
            .rounded(px(9.))
            .hover(|style| style.bg(colors.hover))
            .child(
                Avatar::new(name.clone(), px(36.))
                    .url(Some(member.avatar_url.clone()).filter(|url| !url.is_empty()))
                    .fetcher(session.media_fetcher()),
            )
            .child(
                v_flex()
                    .flex_1()
                    .min_w_0()
                    .child(
                        h_flex()
                            .gap(px(3.))
                            .text_size(px(12.))
                            .font_weight(FontWeight::MEDIUM)
                            .child(div().min_w_0().truncate().child(name))
                            .when(member.is_self, |this| this.child(badge(tr(Key::SelfBadgeLabel))))
                            .when(member.is_admin == Some(true), |this| this.child(badge(tr(Key::AdminBadgeLabel)))),
                    )
                    .children(nickname.map(|nickname| note(nickname, false, cx).truncate())),
            )
            .when(manage && !member.is_self, |this| this.child(self.member_menu(member, cx)))
            .when(can_edit_nickname(session, member), |this| {
                let label = if session.provider == ProviderId::Zalo {
                    text("Sửa tên gợi nhớ", "Edit contact alias")
                } else {
                    text("Sửa biệt danh", "Edit nickname")
                };
                let id = SharedString::from(format!("member-nickname-{}", member.contact_id));
                let member = member.clone();
                this.child(icon_button(id, Glyph::PenNewSquare, px(16.), colors.accent, label).on_click(cx.listener(
                    move |this, _, _, cx| this.open_overlay(Overlay::Nicknames(Some(member.clone())), cx),
                )))
            })
    }

    fn member_menu(&self, member: &ThreadParticipant, cx: &Context<Self>) -> impl IntoElement + use<> {
        let colors = palette(cx);
        let session = self.session(cx);
        let id = SharedString::from(format!("member-menu-{}", member.contact_id));
        let member = member.clone();
        icon_button(id, Glyph::MenuDots, px(16.), colors.text_muted, tr(Key::More)).dropdown_menu_with_anchor(
            Anchor::TopRight,
            move |menu, _, _| {
                let is_admin = member.is_admin == Some(true);
                let admin_label = tr(if is_admin { Key::DemoteAdminLabel } else { Key::PromoteAdminLabel });
                let (admin_session, admin_id) = (session.clone(), member.contact_id.clone());
                let (session, member) = (session.clone(), member.clone());
                menu.item(PopupMenuItem::new(admin_label).on_click(move |_, _, cx| {
                    let action = GroupAction::SetAdmin(admin_id.clone(), !is_admin);
                    admin_session.update(cx, |session, cx| session.group_action(action, cx));
                }))
                .separator()
                .item(
                    PopupMenuItem::new(tr(Key::RemoveMemberLabel))
                        .on_click(move |_, window, cx| confirm_removal(&session, &member, window, cx)),
                )
            },
        )
    }

    fn add_people(&self, session: &Session, cx: &Context<Self>) -> Div {
        let colors = palette(cx);
        let searching = !self.members.add.read(cx).value().trim().is_empty();
        let candidates = session.participant_results.iter().filter_map(|result| {
            let id = result.native_user_id.clone()?;
            (!session.participants.iter().any(|member| member.contact_id == id)).then_some((id, result))
        });
        v_flex()
            .px(px(10.))
            .pb_2()
            .gap(px(2.))
            .child(search_field("members-add", &self.members.add, cx))
            .when(searching, |this| {
                this.children(candidates.map(|(id, result)| {
                    let title = result.title.clone();
                    let label = language().pick(format!("Thêm {title}"), format!("Add {title}"));
                    let button_id = SharedString::from(format!("member-add-{id}"));
                    h_flex()
                        .h(px(44.))
                        .px_2()
                        .gap_2()
                        .text_size(px(12.))
                        .child(
                            Avatar::new(title.clone(), px(30.))
                                .url(result.avatar_url.clone())
                                .fetcher(session.media_fetcher()),
                        )
                        .child(div().flex_1().min_w_0().truncate().child(title))
                        .child(
                            icon_button(button_id, Glyph::AddCircle, px(16.), colors.accent, label)
                                .disabled(session.is_loading_participants)
                                .on_click(cx.listener(move |this, _, window, cx| {
                                    let action = GroupAction::Add(id.clone());
                                    this.session(cx).update(cx, |session, cx| session.group_action(action, cx));
                                    this.members.reset(window, cx);
                                    cx.notify();
                                })),
                        )
                }))
            })
    }
}

fn confirm_removal(session: &Entity<Session>, member: &ThreadParticipant, window: &mut Window, cx: &mut App) {
    let Some(thread_id) = session.read(cx).selected_thread_id.clone() else { return };
    let content = Confirmation {
        title: tr(Key::RemoveMemberConfirmTitle).into(),
        body: remove_member_confirm_message(member.display_name(), language()).into(),
        action: tr(Key::RemoveMemberLabel).into(),
        destructive: true,
    };
    let (session, contact_id) = (session.clone(), member.contact_id.clone());
    let remove = move |cx: &mut App| {
        session.update(cx, |session, cx| {
            // Group actions apply to the open conversation, which may have changed meanwhile.
            if is_open(session, &thread_id) {
                session.group_action(GroupAction::Remove(contact_id.clone()), cx);
            }
        });
    };
    confirm(content, remove, window, cx);
}
