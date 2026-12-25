//! New chat dialog: search people, open a direct chat or create a group.
use gpui_kit::component::button::Button;
use gpui_kit::component::input::{InputEvent, InputState};
use gpui_kit::component::scroll::ScrollableElement;
use gpui_kit::component::spinner::Spinner;
use gpui_kit::component::{Disableable, Sizable, h_flex, v_flex};
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use messenger_core::l10n::{Key, Language};
use messenger_core::model::{Capabilities, RemoteSearchResult};
use messenger_store::{Session, SessionEvent, Workspace};
use messenger_ui::{Glyph, Palette, glyph, palette};

use crate::row_view::{check_mark, open_arrow, person_row};
use crate::rows::result_key;
use crate::style::*;

/// Shortest query the providers search for.
const MIN_QUERY: usize = 2;

/// A direct chat being opened.
struct Opening {
    key: String,
    /// Chat that was open when it started.
    previous: Option<String>,
}

pub struct NewChatDialog {
    workspace: Entity<Workspace>,
    session: Entity<Session>,
    search: Entity<InputState>,
    group_mode: bool,
    opening: Option<Opening>,
    /// A group was requested and the dialog closes once it exists.
    creating: bool,
    _subscriptions: [Subscription; 3],
}

impl NewChatDialog {
    pub fn new(workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let session = workspace.read(cx).active_session().clone();
        // Results, errors and picks outlive the previous dialog in the store.
        session.update(cx, |session, cx| {
            clear_group(session, cx);
            session.search_new_chat(String::new(), cx);
        });
        let placeholder = lang(cx).pick("Tìm người", "Search people");
        let search = cx.new(|cx| {
            let input = InputState::new(window, cx).placeholder(placeholder);
            input.focus(window, cx);
            input
        });
        let subscriptions = [
            cx.observe(&session, |this, _, cx| this.session_changed(cx)),
            cx.subscribe(&session, |this, _, event, cx| {
                if matches!(event, SessionEvent::FocusComposer) && this.opening.is_some() {
                    this.close(cx);
                }
            }),
            cx.subscribe(&search, |this, _, event: &InputEvent, cx| match event {
                InputEvent::Change => this.apply_search(cx),
                InputEvent::PressEnter { secondary, .. } => this.submit(*secondary, cx),
                InputEvent::Focus | InputEvent::Blur => cx.notify(),
            }),
        ];
        Self {
            workspace,
            session,
            search,
            group_mode: false,
            opening: None,
            creating: false,
            _subscriptions: subscriptions,
        }
    }

    fn apply_search(&mut self, cx: &mut Context<Self>) {
        let query = self.search.read(cx).value().to_string();
        self.session.update(cx, |session, cx| session.search_new_chat(query, cx));
        cx.notify();
    }

    fn session_changed(&mut self, cx: &mut Context<Self>) {
        let session = self.session.read(cx);
        let mut done = false;
        if let Some(opening) = &self.opening {
            if session.new_chat_error.is_some() {
                self.opening = None;
            } else {
                // Messenger clears the results when it succeeds, even if that chat was already open.
                done = session.selected_thread_id != opening.previous || session.new_chat_results.is_empty();
            }
        }
        // The selection is only cleared once the group exists.
        done |= self.creating && !session.is_creating_group && session.group_selection.is_empty();
        if done {
            self.close(cx);
        }
        cx.notify();
    }

    fn close(&mut self, cx: &mut Context<Self>) {
        self.opening = None;
        self.creating = false;
        self.workspace.update(cx, |workspace, cx| workspace.close_overlay(cx));
    }

    fn pick(&mut self, result: RemoteSearchResult, cx: &mut Context<Self>) {
        if self.group_mode {
            if !self.session.read(cx).is_creating_group {
                self.creating = false;
                self.session.update(cx, |session, cx| session.toggle_group_member(result, cx));
            }
            return;
        }
        if self.opening.is_some() {
            return;
        }
        let previous = self.session.read(cx).selected_thread_id.clone();
        self.opening = Some(Opening { key: result_key(&result), previous: previous.clone() });
        let thread_id = result.native_thread_id.clone();
        let user_id = result.native_user_id.clone();
        self.session.update(cx, |session, cx| session.open_chat_with(result, cx));
        // Providers that know the thread select it at once, possibly the one already open.
        let selected = &self.session.read(cx).selected_thread_id;
        let at_once = *selected != previous
            || selected.as_ref().is_some_and(|selected| {
                thread_id.as_ref() == Some(selected) || user_id.is_some_and(|user| *selected == format!("u-{user}"))
            });
        if at_once {
            self.close(cx);
        }
        cx.notify();
    }

    fn create_group(&mut self, cx: &mut Context<Self>) {
        let session = self.session.read(cx);
        if session.group_selection.is_empty() || session.is_creating_group {
            return;
        }
        self.session.update(cx, |session, cx| session.create_group(cx));
        self.creating = self.session.read(cx).is_creating_group;
        cx.notify();
    }

    /// Enter takes the first result; Ctrl+Enter creates the group.
    fn submit(&mut self, secondary: bool, cx: &mut Context<Self>) {
        if self.group_mode && secondary {
            self.create_group(cx);
        } else if let Some(first) = self.session.read(cx).new_chat_results.first().cloned() {
            self.pick(first, cx);
        }
    }

    fn set_group_mode(&mut self, on: bool, cx: &mut Context<Self>) {
        if self.session.read(cx).is_creating_group {
            return;
        }
        self.group_mode = on;
        self.creating = false;
        if !on {
            self.session.update(cx, clear_group);
        }
        cx.notify();
    }

    fn header(&self, p: &Palette, lang: Language, cx: &mut Context<Self>) -> Div {
        let session = self.session.read(cx);
        let groups = session.capabilities.contains(Capabilities::GROUPS);
        let provider = session.provider.title();
        let title = if self.group_mode { lang.pick("Nhóm mới", "New group") } else { Key::NewChat.text(lang) };
        let hint: SharedString = if self.group_mode {
            lang.pick("Chọn người rồi tạo nhóm", "Select people, then create the group").into()
        } else {
            lang.pick(format!("Chọn một người trên {provider}"), format!("Choose someone on {provider}")).into()
        };
        let modes = groups.then(|| {
            h_flex()
                .flex_none()
                .gap(px(4.))
                .child(
                    pill("new-chat-direct", lang.pick("Đoạn chat", "Chats"), !self.group_mode, p, cx)
                        .on_click(cx.listener(|this, _, _, cx| this.set_group_mode(false, cx))),
                )
                .child(
                    pill("new-chat-group", lang.pick("Nhóm", "Groups"), self.group_mode, p, cx)
                        .on_click(cx.listener(|this, _, _, cx| this.set_group_mode(true, cx))),
                )
        });
        let colors = (button_fill(p), p.text_muted);
        let label = Key::Close.text(lang);
        let close = round_button("new-chat-close", label, glyph(Glyph::Close, px(11.)), 28., colors, p, cx)
            .on_click(cx.listener(|this, _, _, cx| this.close(cx)));
        h_flex()
            .flex_none()
            .gap(px(8.))
            .child(
                v_flex()
                    .flex_1()
                    .min_w_0()
                    .gap(px(3.))
                    .child(div().text_size(px(19.)).font_weight(FontWeight::BOLD).child(title))
                    .child(div().truncate().text_size(px(12.)).text_color(p.text_muted).child(hint)),
            )
            .children(modes)
            .child(close)
    }

    fn results(&self, p: &Palette, lang: Language, cx: &mut Context<Self>) -> AnyElement {
        let session = self.session.read(cx);
        if !session.new_chat_results.is_empty() {
            let fetcher = session.media_fetcher();
            let selection = session.group_selection.clone();
            let rows: Vec<_> = session
                .new_chat_results
                .clone()
                .into_iter()
                .map(|result| {
                    let key = result_key(&result);
                    let row = person_row(&result, 38., fetcher.clone(), p).py(px(7.)).bg(p.text.opacity(0.035));
                    let trailing = if self.group_mode {
                        let checked = selection.iter().any(|member| member.native_user_id == result.native_user_id);
                        check_mark(checked, p).into_any_element()
                    } else if self.opening.as_ref().is_some_and(|opening| opening.key == key) {
                        Spinner::new().small().into_any_element()
                    } else {
                        open_arrow(p).into_any_element()
                    };
                    row.child(trailing).on_click(cx.listener(move |this, _, _, cx| this.pick(result.clone(), cx)))
                })
                .collect();
            return v_flex().gap(px(4.)).children(rows).overflow_y_scrollbar().into_any_element();
        }
        if session.is_searching_new_chat {
            let widths = [146., 118., 162., 130., 150.];
            return v_flex().gap(px(4.)).children(widths.map(|width| person_skeleton(width, 38.))).into_any_element();
        }
        let searchable = self.search.read(cx).value().trim().chars().count() >= MIN_QUERY;
        let (icon, title, hint) = if !searchable {
            let hint: SharedString = lang.pick("Nhập ít nhất hai ký tự.", "Enter at least two characters.").into();
            (Glyph::UsersGroupRounded, lang.pick("Tìm một người", "Search for a person"), Some(hint))
        } else if session.new_chat_error.is_some() {
            (Glyph::DangerTriangle, lang.pick("Không thể tìm kiếm", "Search failed"), None)
        } else {
            (Glyph::UserCircle, lang.pick("Không tìm thấy ai", "No people found"), None)
        };
        notice(icon, title, hint, Vec::new(), p).into_any_element()
    }

    fn group_footer(&self, p: &Palette, lang: Language, cx: &mut Context<Self>) -> Div {
        let session = self.session.read(cx);
        let count = session.group_selection.len();
        let busy = session.is_creating_group;
        let summary: SharedString = if count == 0 {
            lang.pick("Chưa chọn ai", "No one selected").into()
        } else {
            lang.pick(format!("Đã chọn {count}"), format!("{count} selected")).into()
        };
        let disabled = count == 0 || busy;
        let (fill, text) = if disabled { (button_fill(p), p.text_muted) } else { (p.accent, p.on_accent) };
        let label = lang.pick("Tạo nhóm", "Create group");
        let create: Button = fill_button("new-chat-create", fill, text, p, cx)
            .rounded(px(13.))
            .h(px(30.))
            .min_w(px(110.))
            .px(px(14.))
            .accessibility_label(label)
            .disabled(disabled)
            .map(|button| {
                if busy {
                    button.child(Spinner::new().small())
                } else {
                    button.child(div().text_size(px(12.5)).font_weight(FontWeight::SEMIBOLD).child(label))
                }
            })
            .on_click(cx.listener(|this, _, _, cx| this.create_group(cx)));
        h_flex()
            .flex_none()
            .justify_between()
            .child(div().text_size(px(12.)).text_color(p.text_muted).child(summary))
            .child(create)
    }
}

fn clear_group(session: &mut Session, cx: &mut Context<Session>) {
    for member in session.group_selection.clone() {
        session.toggle_group_member(member, cx);
    }
}

impl Render for NewChatDialog {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        let lang = lang(cx);
        let clear = (!self.search.read(cx).value().is_empty()).then(|| {
            let label = lang.pick("Xóa tìm kiếm", "Clear search");
            let colors = (transparent_black(), p.text_muted);
            round_button("new-chat-clear", label, glyph(Glyph::CloseCircle, px(13.)), 20., colors, &p, cx).on_click(
                cx.listener(|this, _, window, cx| {
                    this.search.update(cx, |input, cx| {
                        input.set_value("", window, cx);
                        input.focus(window, cx);
                    });
                    this.apply_search(cx);
                }),
            )
        });
        let trailing = div().children(clear);
        let label = lang.pick("Tìm người", "Search people");
        let error = self.session.read(cx).new_chat_error.clone();

        v_flex()
            .w(px(420.))
            .h(px(460.))
            .max_h_full()
            .p(px(18.))
            .gap(px(14.))
            .rounded(px(14.))
            .bg(p.overlay)
            .border_1()
            .border_color(p.panel_border)
            .shadow_lg()
            .text_color(p.text)
            .child(self.header(&p, lang, cx))
            .child(search_field("new-chat-search", &self.search, label, trailing, &p, window, cx).flex_none())
            .child(div().flex_1().min_h_0().child(self.results(&p, lang, cx)))
            .when_some(error, |el, error| {
                el.child(div().flex_none().text_size(px(11.5)).text_color(p.danger).child(error))
            })
            .when(self.group_mode, |el| el.child(self.group_footer(&p, lang, cx)))
    }
}
