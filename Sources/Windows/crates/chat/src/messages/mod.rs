//! The message list and everything drawn inside it.
mod actions;
mod attachments;
mod bubble;
mod files;
mod placeholders;
mod policy;
mod reactions;
mod rows;
mod scroll;
mod style;

pub use reactions::ReactionDetails;

use std::collections::{HashMap, HashSet};
use std::rc::Rc;

use gpui_kit::component::button::Button;
use gpui_kit::component::scroll::ScrollableElement as _;
use gpui_kit::component::{Icon, IconName};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::{Key, Language, language, tr};
use messenger_core::model::{Capabilities, ProviderId, TypingSender};
use messenger_store::media::MediaFetcher;
use messenger_store::{Session, Settings, Workspace};
use messenger_ui::{EmojiText, palette};

use crate::composer::EmojiPicker;
use rows::Row;
use style::ChatStyle;

/// Height assumed for rows that were never measured, so the scrollbar is sized for all of them.
const ROW_HINT: Pixels = px(56.);
const OVERDRAW: Pixels = px(600.);

type ThreadKey = (ProviderId, Option<String>);

/// Where the user stopped reading a conversation.
struct Position {
    message_id: String,
    offset: Pixels,
    /// Newest message at that time; later ones count as unread on return.
    last_id: String,
}

/// The reaction bar or, after "+", the full picker over one message.
struct Picker {
    message_id: String,
    full: Option<Entity<EmojiPicker>>,
}

pub(crate) struct MessageList {
    workspace: Entity<Workspace>,
    session: Entity<Session>,
    thread: ThreadKey,
    list: ListState,
    rows: Vec<Row>,
    typing: bool,
    typing_senders: Vec<TypingSender>,
    send_revision: u64,

    /// Scrolled up far enough that new messages must not move the view.
    away: bool,
    unread: usize,
    /// Hover controls stay hidden while the list moves under the pointer.
    moving: bool,
    last_offset: Pixels,
    /// List width the height hints were applied at; GPUI drops them when it changes.
    hinted_width: Pixels,
    positions: HashMap<ThreadKey, Position>,
    restore: Option<Position>,

    /// Quoted message to reveal once enough history is loaded.
    pending_jump: Option<String>,
    /// Pulsing message, with a counter that restarts the animation.
    highlighted: Option<(String, usize)>,
    notice: Option<SharedString>,

    hovered: Option<String>,
    picker: Option<Picker>,
    open_menu: Option<String>,
    /// Attachments being fetched for opening or saving.
    opening: HashSet<String>,

    /// Newest message to acknowledge, and the one the session was last told about.
    read_target: Option<String>,
    read_reported: Option<String>,

    motion_task: Task<()>,
    highlight_task: Task<()>,
    notice_task: Task<()>,
    read_task: Task<()>,
    _subscriptions: Vec<Subscription>,
}

/// Inputs shared by every row of one frame.
struct RowContext {
    style: ChatStyle,
    capabilities: Capabilities,
    fetcher: MediaFetcher,
    language: Language,
    is_group: bool,
    title: SharedString,
    avatar_url: Option<String>,
    bubble_width: Pixels,
}

impl MessageList {
    pub fn new(workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let session = workspace.read(cx).active_session().clone();
        let list = ListState::new(0, ListAlignment::Bottom, OVERDRAW);
        list.set_follow_mode(FollowMode::Tail);
        let view = cx.weak_entity();
        list.set_scroll_handler(move |_, window, cx| {
            // The list is still borrowed here; look at it once the event is done.
            let view = view.clone();
            window.defer(cx, move |window, cx| {
                view.update(cx, |this, cx| this.on_user_scroll(window, cx)).ok();
            });
        });
        let subscriptions = vec![
            cx.observe_in(&workspace, window, |this, _, window, cx| this.sync(window, cx)),
            cx.observe_window_activation(window, |this, window, cx| this.update_read_target(window, cx)),
            cx.observe_global_in::<Settings>(window, |this, _, cx| {
                this.list.remeasure();
                cx.notify();
            }),
            cx.on_app_quit(|_, _| async { files::remove_temp_files() }),
        ];
        let provider = session.read(cx).provider;
        let mut this = Self {
            workspace,
            session,
            thread: (provider, None),
            list,
            rows: Vec::new(),
            typing: false,
            typing_senders: Vec::new(),
            send_revision: 0,
            away: false,
            unread: 0,
            moving: false,
            last_offset: px(0.),
            hinted_width: px(0.),
            positions: HashMap::new(),
            restore: None,
            pending_jump: None,
            highlighted: None,
            notice: None,
            hovered: None,
            picker: None,
            open_menu: None,
            opening: HashSet::new(),
            read_target: None,
            read_reported: None,
            motion_task: Task::ready(()),
            highlight_task: Task::ready(()),
            notice_task: Task::ready(()),
            read_task: Task::ready(()),
            _subscriptions: subscriptions,
        };
        this.sync(window, cx);
        this
    }

    fn row_context(&self, width: Pixels, cx: &App) -> RowContext {
        let session = self.session.read(cx);
        let header = session.header.as_ref().filter(|h| Some(&h.thread_id) == session.selected_thread_id.as_ref());
        let thread = session.active_thread();
        let is_group = header
            .and_then(|h| h.is_group)
            .unwrap_or_else(|| session.selected_thread_id.as_ref().is_some_and(|id| session.is_group(id)));
        let avatar_url = header.and_then(|h| h.avatar_url.clone()).or_else(|| thread?.avatar_url.clone());
        RowContext {
            style: ChatStyle::new(session, cx),
            capabilities: session.capabilities,
            fetcher: session.media_fetcher(),
            language: language(),
            is_group,
            title: header.map(|h| &h.title).or(thread.map(|t| &t.title)).cloned().unwrap_or_default().into(),
            avatar_url: avatar_url.filter(|_| !is_group),
            bubble_width: ((width - px(32.)) * 0.52).floor().clamp(px(220.), px(560.)),
        }
    }

    fn render_list(&mut self, size: Size<Pixels>, window: &mut Window, cx: &mut Context<Self>) -> AnyElement {
        self.track_layout(size.width, window, cx);
        let context = Rc::new(self.row_context(size.width, cx));
        let rows = list(
            self.list.clone(),
            cx.processor(move |this, index, window, cx| this.render_row(index, &context, window, cx)),
        );
        div()
            .id("message-list")
            .role(Role::Log)
            .relative()
            .size_full()
            .child(rows.size_full())
            .vertical_scrollbar(&self.list)
            .into_any_element()
    }

    fn render_row(
        &mut self,
        index: usize,
        context: &RowContext,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        if index == 0 {
            return self.render_history_header(context, cx);
        }
        let session = self.session.read(cx);
        // The list and the session agree after `sync`; a row in between draws nothing.
        let row = self.rows.get(index - 1);
        let message = session.active_messages().get(index - 1).filter(|m| row.is_some_and(|row| row.id == m.id));
        match message.cloned() {
            Some(message) => {
                let group = session.grouping.get(&message.id).copied().unwrap_or_default();
                self.render_message(message, group, index == 1, context, window, cx)
            }
            None if index == self.rows.len() + 1 => self.render_footer(context, cx),
            None => div().into_any_element(),
        }
    }

    fn render_jump_button(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        let label = tr(Key::ScrollToLatest);
        div().absolute().bottom(px(12.)).left_0().right_0().flex().justify_center().child(
            div()
                .relative()
                .child(
                    Button::new("jump-to-latest")
                        .size(px(34.))
                        .p_0()
                        .rounded(px(17.))
                        .bg(colors.overlay)
                        .border_color(colors.panel_border)
                        .shadow_md()
                        .tooltip(label)
                        .accessibility_label(label)
                        .child(Icon::new(IconName::ChevronDown).size(px(16.)).text_color(colors.text))
                        .on_click(cx.listener(|this, _, window, cx| {
                            this.cancel_jump();
                            this.follow_end(cx);
                            this.update_read_target(window, cx);
                        })),
                )
                .when(self.unread > 0, |this| {
                    this.child(
                        div()
                            .absolute()
                            .top(px(-6.))
                            .right(px(-6.))
                            .min_w(px(18.))
                            .px(px(4.))
                            .py(px(1.))
                            .rounded_full()
                            .bg(colors.accent)
                            .text_color(colors.on_accent)
                            .text_size(px(10.))
                            .font_weight(FontWeight::BOLD)
                            .text_center()
                            .child(if self.unread > 99 { "99+".into() } else { self.unread.to_string() }),
                    )
                }),
        )
    }
}

impl Render for MessageList {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        let body = if self.rows.is_empty() {
            self.render_empty(cx).into_any_element()
        } else {
            let view = cx.entity();
            container_query(move |size, window, cx| view.update(cx, |this, cx| this.render_list(size, window, cx)))
                .into_any_element()
        };
        div()
            .relative()
            .size_full()
            .min_h_0()
            .child(body)
            .when(self.away && !self.rows.is_empty(), |this| this.child(self.render_jump_button(cx)))
            .when_some(self.notice.clone(), |this, notice| {
                this.child(
                    div().absolute().top(px(8.)).left_0().right_0().flex().justify_center().child(
                        div()
                            .id("message-notice")
                            .role(Role::Status)
                            .aria_label(notice.clone())
                            .px(px(14.))
                            .py(px(8.))
                            .rounded(px(16.))
                            .bg(colors.overlay)
                            .border_1()
                            .border_color(colors.panel_border)
                            .shadow_md()
                            .text_size(px(12.))
                            .text_color(colors.text)
                            .child(EmojiText::new(notice)),
                    ),
                )
            })
    }
}
