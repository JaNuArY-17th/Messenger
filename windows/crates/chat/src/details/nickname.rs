//! Dialog for nicknames (Messenger) and contact aliases (Zalo).
use gpui_kit::component::{
    Disableable as _,
    button::{Button, ButtonVariants as _},
    h_flex,
    input::{Input, InputEvent, InputState},
    scroll::ScrollableElement as _,
    v_flex,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::{Key, tr};
use messenger_core::model::{ProviderId, ThreadParticipant};
use messenger_store::{Overlay, Session, Workspace};
use messenger_ui::{Avatar, Glyph, glyph, palette};

use super::{close_overlay, dialog_shell, is_open, spinner, text};
use crate::composer::widgets::note;

const MAX_LENGTH: usize = 100;

pub struct NicknameEditor {
    workspace: Entity<Workspace>,
    session: Entity<Session>,
    thread_id: String,
    /// Opened for one member, so finishing the edit closes the dialog.
    single: bool,
    editing: Option<ThreadParticipant>,
    input: Entity<InputState>,
    /// Contact and nickname being saved.
    saving: Option<(String, String)>,
    error: Option<SharedString>,
    focus: FocusHandle,
    _subscriptions: [Subscription; 2],
}

impl NicknameEditor {
    pub fn new(workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let session = workspace.read(cx).active_session().clone();
        let target = match &workspace.read(cx).overlay {
            Some(Overlay::Nicknames(target)) => target.clone(),
            _ => None,
        };
        let zalo = session.read(cx).provider == ProviderId::Zalo;
        let placeholder =
            if zalo { text("Tên gợi nhớ", "Contact alias") } else { text("Nhập biệt danh", "Enter nickname") };
        let input = cx.new(|cx| InputState::new(window, cx).placeholder(placeholder));
        let subscriptions = [
            cx.subscribe_in(&input, window, |this, _, event: &InputEvent, _, cx| match event {
                InputEvent::PressEnter { .. } => this.save(false, cx),
                InputEvent::Change => cx.notify(),
                _ => {}
            }),
            cx.observe(&session, |this, _, cx| this.check_saved(cx)),
        ];
        let focus = cx.focus_handle();
        focus.focus(window, cx);
        let mut this = Self {
            thread_id: session.read(cx).selected_thread_id.clone().unwrap_or_default(),
            workspace,
            session,
            single: target.is_some(),
            editing: None,
            input,
            saving: None,
            error: None,
            focus,
            _subscriptions: subscriptions,
        };
        match target {
            Some(member) => this.edit(member, window, cx),
            None => this.session.update(cx, |session, cx| session.load_participants(cx)),
        }
        this
    }

    fn edit(&mut self, member: ThreadParticipant, window: &mut Window, cx: &mut Context<Self>) {
        self.input.update(cx, |input, cx| {
            input.set_value(member.nickname.clone(), window, cx);
            input.focus(window, cx);
        });
        self.editing = Some(member);
        self.error = None;
        cx.notify();
    }

    /// Back to the member list, or closes the dialog when there is none.
    fn step_back(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.saving.is_some() {
            return;
        }
        if self.single || self.editing.is_none() {
            close_overlay(&self.workspace, cx);
        } else {
            self.editing = None;
            self.error = None;
            self.focus.focus(window, cx);
            cx.notify();
        }
    }

    fn draft(&self, cx: &App) -> String {
        self.input.read(cx).value().trim().to_owned()
    }

    fn save(&mut self, remove: bool, cx: &mut Context<Self>) {
        let Some(member) = &self.editing else { return };
        let nickname = if remove { String::new() } else { self.draft(cx) };
        if self.saving.is_some() || nickname == member.nickname || (nickname.is_empty() && !remove) {
            return;
        }
        let session = self.session.read(cx);
        if session.provider != ProviderId::Zalo && nickname.chars().count() > MAX_LENGTH {
            self.error = Some(
                text("Biệt danh tối đa 100 ký tự.", "Nickname must be at most 100 characters.").into(),
            );
            cx.notify();
            return;
        }
        if !is_open(session, &self.thread_id) {
            close_overlay(&self.workspace, cx);
            return;
        }
        let contact_id = member.contact_id.clone();
        self.saving = Some((contact_id.clone(), nickname.clone()));
        self.error = None;
        self.session.update(cx, |session, cx| session.set_nickname(contact_id, nickname, cx));
        cx.notify();
    }

    /// The store reports no result, so the save ends when the member shows the new nickname or an
    /// error appears. The store clears old errors when a save starts.
    fn check_saved(&mut self, cx: &mut Context<Self>) {
        if let Some((contact_id, nickname)) = &self.saving {
            let session = self.session.read(cx);
            let error = session.participant_error.clone();
            let applied =
                session.participants.iter().any(|m| &m.contact_id == contact_id && &m.nickname == nickname);
            let switched = !is_open(session, &self.thread_id);
            if applied || switched {
                self.saving = None;
                self.editing = None;
                if self.single || switched {
                    close_overlay(&self.workspace, cx);
                }
            } else if let Some(error) = error {
                self.saving = None;
                self.error = Some(error.into());
            }
        }
        cx.notify();
    }

    fn editor(&self, member: &ThreadParticipant, zalo: bool, cx: &mut Context<Self>) -> Div {
        let busy = self.saving.is_some();
        let draft = self.draft(cx);
        v_flex()
            .gap_3()
            .p_4()
            .child(
                div().text_size(px(14.)).font_weight(FontWeight::SEMIBOLD).child(member.primary_name().to_owned()),
            )
            .when(zalo, |this| {
                this.child(note(
                    text(
                        "Áp dụng cho liên hệ này trên toàn tài khoản Zalo.",
                        "Applies to this contact across your Zalo account.",
                    ),
                    false,
                    cx,
                ))
            })
            .child(Input::new(&self.input).id("nickname").disabled(busy))
            .child(
                h_flex()
                    .gap_2()
                    .child(
                        Button::new("nickname-remove")
                            .label(text("Xóa", "Remove"))
                            .disabled(busy || member.nickname.is_empty())
                            .on_click(cx.listener(|this, _, _, cx| this.save(true, cx))),
                    )
                    .child(div().flex_1())
                    .child(
                        Button::new("nickname-cancel")
                            .label(tr(Key::Cancel))
                            .disabled(busy)
                            .on_click(cx.listener(|this, _, window, cx| this.step_back(window, cx))),
                    )
                    .child(
                        Button::new("nickname-save")
                            .primary()
                            .label(tr(Key::SaveLabel))
                            .loading(busy)
                            .disabled(draft.is_empty() || draft == member.nickname)
                            .on_click(cx.listener(|this, _, _, cx| this.save(false, cx))),
                    ),
            )
    }

    fn members(&self, cx: &mut Context<Self>) -> AnyElement {
        let colors = palette(cx);
        let session = self.session.read(cx);
        if session.header.as_ref().is_some_and(|header| header.is_e2ee) {
            let message = text(
                "Đoạn chat này chưa hỗ trợ đặt biệt danh qua Messenger.",
                "Messenger does not support nicknames for this conversation.",
            );
            return note(message, false, cx).p_4().into_any_element();
        }
        if session.participants.is_empty() {
            return match &session.participant_error {
                Some(error) => note(error.clone(), true, cx).p_4().into_any_element(),
                None if session.is_loading_participants => spinner().into_any_element(),
                None => note(tr(Key::NoMembersLabel), false, cx).p_4().into_any_element(),
            };
        }
        let fetcher = session.media_fetcher();
        let rows = session.participants.clone().into_iter().map(|member| {
            let name = member.display_name().to_owned();
            let real_name = (!member.nickname.is_empty() && !member.name.is_empty()).then(|| member.name.clone());
            Button::new(SharedString::from(format!("nickname-{}", member.contact_id)))
                .ghost()
                .w_full()
                .h(px(52.))
                .px_2()
                .accessibility_label(name.clone())
                .child(
                    h_flex()
                        .w_full()
                        .gap(px(10.))
                        .text_color(colors.text)
                        .child(
                            Avatar::new(name.clone(), px(36.))
                                .url(Some(member.avatar_url.clone()).filter(|url| !url.is_empty()))
                                .fetcher(fetcher.clone()),
                        )
                        .child(
                            v_flex()
                                .flex_1()
                                .min_w_0()
                                .items_start()
                                .child(
                                    div()
                                        .w_full()
                                        .truncate()
                                        .text_size(px(13.))
                                        .font_weight(FontWeight::SEMIBOLD)
                                        .child(name),
                                )
                                .children(real_name.map(|name| note(name, false, cx).w_full().truncate())),
                        )
                        .child(glyph(Glyph::PenNewSquare, px(14.)).flex_none().text_color(colors.text_muted)),
                )
                .on_click(cx.listener(move |this, _, window, cx| this.edit(member.clone(), window, cx)))
        });
        v_flex().max_h(px(340.)).p_2().gap_1().children(rows).overflow_y_scrollbar().into_any_element()
    }
}

impl Render for NicknameEditor {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let zalo = self.session.read(cx).provider == ProviderId::Zalo;
        let title = if zalo { text("Tên gợi nhớ", "Contact alias") } else { text("Biệt danh", "Nicknames") };
        let content = match self.editing.clone() {
            Some(member) => self.editor(&member, zalo, cx).into_any_element(),
            None => self.members(cx),
        };
        let workspace = self.workspace.clone();
        dialog_shell(title, px(390.), self.saving.is_some(), move |_, _, cx| close_overlay(&workspace, cx), cx)
            .track_focus(&self.focus)
            .on_key_down(cx.listener(|this, event: &KeyDownEvent, window, cx| {
                if event.keystroke.key == "escape" {
                    cx.stop_propagation();
                    this.step_back(window, cx);
                }
            }))
            .child(content)
            .children(self.error.clone().map(|error| note(error, true, cx).px_4().pb_3()))
    }
}
