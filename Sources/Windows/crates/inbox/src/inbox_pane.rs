//! Conversation list of the current route: unified or one provider.
use std::collections::{HashMap, HashSet};
use std::rc::Rc;

use gpui_kit::component::button::ButtonVariant;
use gpui_kit::component::input::{InputEvent, InputState};
use gpui_kit::component::menu::{ContextMenuExt, DropdownMenu, PopupMenu, PopupMenuItem};
use gpui_kit::component::scroll::ScrollableElement;
use gpui_kit::component::{VirtualListScrollHandle, WindowExt, h_flex, v_flex, v_virtual_list};
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use messenger_core::l10n::{Key, Language};
use messenger_core::model::{InboxFolder, ProviderId};
use messenger_store::{Overlay, Route, Settings, ThreadAction, Workspace};
use messenger_ui::{Glyph, Palette, glyph, palette};

use crate::menu::{Command, Entry, Target, entries};
use crate::row_view::*;
use crate::rows::{self, Content, Row, ThreadRow};
use crate::style::*;

/// Rows left below the viewport when the next page starts loading (about 360 px).
const LOAD_AHEAD_ROWS: usize = 6;

pub enum InboxEvent {
    /// The collapse button was pressed; the shell hides the pane.
    Collapse,
}

pub struct InboxPane {
    pub(crate) workspace: Entity<Workspace>,
    pub(crate) search: Entity<InputState>,
    /// Query last seen in the store, to tell a store reset from the user's typing.
    query: String,
    list_key: String,
    rows: Rc<Vec<Row>>,
    sizes: Rc<Vec<Size<Pixels>>>,
    scroll: VirtualListScrollHandle,
    /// Scroll position of the lists that are not shown, by list key.
    offsets: HashMap<String, Point<Pixels>>,
    /// Row count when a page was last requested, so one page is requested once.
    requested_at: Option<usize>,
    /// Row whose action menu is open; it keeps showing its menu button.
    menu_row: Option<SharedString>,
    /// Selected thread ids while selecting several conversations.
    selection: Option<HashSet<String>>,
    _subscriptions: Vec<Subscription>,
}

impl EventEmitter<InboxEvent> for InboxPane {}

impl InboxPane {
    pub fn new(workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let placeholder = search_placeholder(lang(cx));
        let search = cx.new(|cx| InputState::new(window, cx).placeholder(placeholder).clean_on_escape());
        let subscriptions = vec![
            cx.observe_in(&workspace, window, |this, _, window, cx| this.refresh(window, cx)),
            cx.observe_global_in::<Settings>(window, |this, window, cx| {
                let placeholder = search_placeholder(lang(cx));
                this.search.update(cx, |input, cx| input.set_placeholder(placeholder, window, cx));
                this.refresh(window, cx);
            }),
            cx.subscribe_in(&search, window, |this, _, event, _, cx| match event {
                InputEvent::Change => this.apply_search(cx),
                InputEvent::Focus | InputEvent::Blur => cx.notify(),
                InputEvent::PressEnter { .. } => {}
            }),
        ];
        let mut this = Self {
            workspace,
            search,
            query: String::new(),
            list_key: String::new(),
            rows: Rc::default(),
            sizes: Rc::default(),
            scroll: VirtualListScrollHandle::new(),
            offsets: HashMap::new(),
            requested_at: None,
            menu_row: None,
            selection: None,
            _subscriptions: subscriptions,
        };
        this.refresh(window, cx);
        this
    }

    /// Focuses the search field and selects its text, for the unified and provider routes alike.
    pub fn focus_search(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        // The selection bar replaces the search field.
        self.finish_selection(cx);
        self.search.update(cx, |input, cx| {
            input.focus(window, cx);
            input.select_all(window, cx);
        });
    }

    /// Rebuilds the rows from the store.
    fn refresh(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let workspace = self.workspace.read(cx);
        let key = rows::list_key(workspace, cx);
        let rows = rows::build(workspace, cx);
        let query = match workspace.route {
            Route::Unified => workspace.unified_search.clone(),
            Route::Provider(provider) => workspace.session(provider).read(cx).search_query.clone(),
        };

        if key != self.list_key {
            let offset = self.offsets.get(&key).copied().unwrap_or_default();
            let old = std::mem::replace(&mut self.list_key, key);
            self.offsets.insert(old, self.scroll.offset());
            self.scroll.set_offset(offset);
            self.requested_at = None;
            self.menu_row = None;
            self.selection = None;
        }
        if query != self.query {
            self.query = query.clone();
            if self.search.read(cx).value() != query {
                self.search.update(cx, |input, cx| input.set_value(query, window, cx));
            }
        }
        if rows.len() != self.rows.len() {
            self.requested_at = None;
        }
        let compact = rows::is_compact(cx);
        self.sizes = Rc::new(rows.iter().map(|row| size(px(0.), px(row.height(compact)))).collect());
        self.rows = Rc::new(rows);
        cx.notify();
    }

    fn apply_search(&mut self, cx: &mut Context<Self>) {
        let query = self.search.read(cx).value().to_string();
        self.query = query.clone();
        self.scroll.set_offset(Point::default());
        self.workspace.update(cx, |workspace, cx| match workspace.route {
            Route::Unified => workspace.set_unified_search(query, cx),
            Route::Provider(provider) => {
                workspace.session(provider).clone().update(cx, |session, cx| session.set_search(query, cx));
            }
        });
        cx.notify();
    }

    pub(crate) fn clear_search(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.search.update(cx, |input, cx| {
            input.set_value("", window, cx);
            input.focus(window, cx);
        });
        self.apply_search(cx);
    }

    pub(crate) fn set_unread_only(&mut self, on: bool, cx: &mut Context<Self>) {
        self.scroll.set_offset(Point::default());
        self.workspace.update(cx, |workspace, cx| match workspace.route {
            Route::Unified => workspace.set_unified_unread_only(on, cx),
            Route::Provider(provider) => {
                workspace.session(provider).clone().update(cx, |session, cx| session.set_unread_only(on, cx));
            }
        });
    }

    fn load_more(&mut self, cx: &mut Context<Self>) {
        self.workspace.update(cx, |workspace, cx| match workspace.route {
            Route::Unified => {
                if rows::can_page_unified(workspace, cx) {
                    workspace.load_more_unified(cx);
                }
            }
            Route::Provider(provider) => workspace.session(provider).clone().update(cx, |session, cx| {
                if session.has_more_threads && !session.is_loading_more_threads && !session.is_loading_threads {
                    session.load_more_threads(cx);
                }
            }),
        });
    }

    /// Requests the next page once per list length when the end comes into reach.
    fn page_if_near_end(&mut self, last_visible: usize, cx: &mut Context<Self>) {
        let count = self.rows.len();
        if last_visible + LOAD_AHEAD_ROWS < count {
            self.requested_at = None;
        } else if self.requested_at != Some(count) {
            self.requested_at = Some(count);
            let this = cx.weak_entity();
            // Runs after the frame: rendering must not change the store.
            cx.defer(move |cx| {
                this.update(cx, |this, cx| this.load_more(cx)).ok();
            });
        }
    }

    // Selecting several conversations

    pub(crate) fn is_selecting(&self) -> bool {
        self.selection.is_some()
    }

    pub(crate) fn selected_count(&self) -> usize {
        self.selection.as_ref().map_or(0, HashSet::len)
    }

    pub(crate) fn finish_selection(&mut self, cx: &mut Context<Self>) {
        self.selection = None;
        cx.notify();
    }

    pub(crate) fn pin_selected(&mut self, on: bool, cx: &mut Context<Self>) {
        let Some(selection) = self.selection.take() else { return };
        let threads: Vec<_> = self
            .rows
            .iter()
            .filter_map(|row| match row {
                Row::Thread(row) if selection.contains(&row.id.value) && row.is_pinned != on => {
                    Some((row.provider(), row.id.value.clone()))
                }
                _ => None,
            })
            .collect();
        for (provider, id) in threads {
            let session = self.workspace.read(cx).session(provider).clone();
            session.update(cx, |session, cx| session.thread_action(ThreadAction::Pin(on), id, cx));
        }
        cx.notify();
    }

    fn activate(&mut self, row: &ThreadRow, cx: &mut Context<Self>) {
        if let Some(selection) = &mut self.selection {
            if !selection.remove(&row.id.value) {
                selection.insert(row.id.value.clone());
            }
            cx.notify();
            return;
        }
        self.workspace.update(cx, |workspace, cx| {
            if row.is_unified {
                workspace.select(&row.item(), cx);
            } else {
                let id = row.id.value.clone();
                workspace.session(row.provider()).clone().update(cx, |session, cx| session.select_thread(id, cx));
            }
        });
    }

    fn run(&mut self, command: Command, row: &ThreadRow, window: &mut Window, cx: &mut Context<Self>) {
        if command.needs_confirmation() {
            return self.confirm(command, row, window, cx);
        }
        match command {
            Command::Thread(action) => self.perform(action, row, cx),
            Command::Select => {
                self.selection = Some(HashSet::from([row.id.value.clone()]));
                cx.notify();
            }
            Command::CopyLink(url) => cx.write_to_clipboard(ClipboardItem::new_string(url)),
        }
    }

    fn perform(&mut self, action: ThreadAction, row: &ThreadRow, cx: &mut Context<Self>) {
        self.workspace.update(cx, |workspace, cx| {
            if let (true, ThreadAction::Pin(on)) = (row.is_unified, action) {
                return workspace.set_pinned(&row.item(), on, cx);
            }
            let id = row.id.value.clone();
            workspace.session(row.provider()).clone().update(cx, |session, cx| {
                // The unified inbox shows the main folder, whichever folder the session has open.
                if row.is_unified && session.selected_folder != InboxFolder::Chats {
                    session.switch_folder(InboxFolder::Chats, cx);
                }
                session.thread_action(action, id, cx);
            });
        });
    }

    fn confirm(&mut self, command: Command, row: &ThreadRow, window: &mut Window, cx: &mut Context<Self>) {
        let Command::Thread(action) = command else { return };
        let lang = lang(cx);
        let name = &row.conversation.title;
        let (title, ok) = if action == ThreadAction::Delete {
            (lang.pick(format!("Xóa “{name}”?"), format!("Delete “{name}”?")), Key::Delete.text(lang))
        } else {
            (lang.pick(format!("Chặn “{name}”?"), format!("Block “{name}”?")), lang.pick("Chặn", "Block"))
        };
        let leaves_group = action == ThreadAction::Delete
            && row.provider() == ProviderId::Instagram
            && self.workspace.read(cx).session(row.provider()).read(cx).is_group(&row.id.value);
        let warning = leaves_group.then(|| {
            lang.pick(
                "Xóa nhóm Instagram cũng sẽ đưa bạn ra khỏi nhóm.",
                "Deleting an Instagram group also leaves the group.",
            )
        });
        let (this, row) = (cx.weak_entity(), Rc::new(row.clone()));
        window.open_alert_dialog(cx, move |dialog, _, _| {
            let (this, row) = (this.clone(), row.clone());
            dialog
                .title(title.clone())
                .when_some(warning, |dialog, warning| dialog.description(warning))
                .show_cancel(true)
                .cancel_text(Key::Cancel.text(lang))
                .ok_text(ok)
                .ok_variant(ButtonVariant::Danger)
                .on_ok(move |_, _, cx| {
                    this.update(cx, |this, cx| this.perform(action, &row, cx)).ok();
                    true
                })
        });
    }

    // Rendering

    fn render_row(&self, row: &Row, p: &Palette, lang: Language, cx: &mut Context<Self>) -> AnyElement {
        let compact = rows::is_compact(cx);
        let slot = slot(row.height(compact));
        match row {
            Row::Thread(row) => slot.child(self.render_thread(row, compact, p, lang, cx)).into_any_element(),
            Row::RemoteHeader => slot
                .pl(px(20.))
                .text_size(px(10.5))
                .font_weight(FontWeight::SEMIBOLD)
                .text_color(p.text_muted)
                .child(match self.workspace.read(cx).route {
                    Route::Provider(provider) if provider != ProviderId::Messenger => {
                        let title = provider.title().to_uppercase();
                        lang.pick(format!("KẾT QUẢ {title}"), format!("{title} RESULTS"))
                    }
                    _ => Key::RemoteResultsHeader.text(lang).to_owned(),
                })
                .into_any_element(),
            Row::RemoteSkeleton(ix) => slot.child(person_skeleton([132., 164., 118.][ix % 3], 34.)).into_any_element(),
            Row::Remote(result) => {
                let session = self.workspace.read(cx).active_session().clone();
                let fetcher = session.read(cx).media_fetcher();
                let picked = result.clone();
                slot.child(person_row(result, 34., fetcher, p).child(open_arrow(p)).on_click(move |_, _, cx| {
                    session.update(cx, |session, cx| session.open_chat_with(picked.clone(), cx));
                }))
                .into_any_element()
            }
            Row::LoadingMore(ix) => slot.child(thread_skeleton(*ix, compact)).into_any_element(),
            Row::LoadMore => slot
                .flex()
                .items_center()
                .justify_center()
                .child(self.render_load_more(p, lang, cx))
                .into_any_element(),
        }
    }

    fn render_load_more(&self, p: &Palette, lang: Language, cx: &mut Context<Self>) -> impl IntoElement {
        pill("inbox-load-more", Key::LoadMoreConversations.text(lang), true, p, cx)
            .on_click(cx.listener(|this, _, _, cx| this.load_more(cx)))
    }

    fn render_thread(
        &self,
        row: &ThreadRow,
        compact: bool,
        p: &Palette,
        lang: Language,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let session = self.workspace.read(cx).session(row.provider()).read(cx);
        let checked = self.selection.as_ref().map(|selection| selection.contains(&row.id.value));
        let commands = Rc::new(entries(
            &Target {
                thread: &row.conversation,
                capabilities: session.capabilities,
                is_direct: !session.is_group(&row.id.value),
                is_pinned: row.is_pinned,
                is_blocked: session.blocked_ids.contains(&row.id.value),
                is_unified: row.is_unified,
            },
            lang,
        ));
        let row = Rc::new(row.clone());
        let group = row_group(&row);
        let item = thread_row(&row, compact, checked, session.media_fetcher(), p, lang);
        let clicked = row.clone();
        let container = div()
            .id(ElementId::Name(group.clone()))
            .group(group.clone())
            .relative()
            .size_full()
            .child(item.on_click(cx.listener(move |this, _, _, cx| this.activate(&clicked, cx))));
        if checked.is_some() {
            return container.into_any_element();
        }

        let is_open = self.menu_row.as_ref() == Some(&row.key);
        let surface = hover_surface(&row, p);
        let this = cx.weak_entity();
        let menu = {
            let (this, row, commands) = (this.clone(), row.clone(), commands);
            move |menu: PopupMenu| fill_menu(menu, &commands, &row, &this)
        };
        let button = round_button(
            ElementId::Name(format!("actions:{}", row.key).into()),
            lang.pick("Thao tác với đoạn chat", "Chat actions"),
            glyph(Glyph::MenuDots, px(16.)),
            30.,
            (mix(p.overlay, p.text, 0.14), p.text),
            p,
            cx,
        )
        // The context menu offers the same commands from the keyboard.
        .tab_stop(false)
        .dropdown_menu_with_anchor(Anchor::TopRight, {
            let menu = menu.clone();
            move |popup, _, _| menu(popup)
        })
        .on_open_change({
            let key = row.key.clone();
            move |open, _, cx| {
                this.update(cx, |this, cx| {
                    if *open {
                        this.menu_row = Some(key.clone());
                    } else if this.menu_row.as_ref() == Some(&key) {
                        this.menu_row = None;
                    }
                    cx.notify();
                })
                .ok();
            }
        });
        container
            .child(
                h_flex()
                    .absolute()
                    .right(px(1.))
                    .top(px(1.))
                    .bottom(px(1.))
                    .w(px(90.))
                    .pr(px(7.))
                    .justify_end()
                    .rounded_r(px(ROW_RADIUS - 1.))
                    .bg(linear_gradient(
                        90.,
                        linear_color_stop(surface.opacity(0.), 0.),
                        linear_color_stop(surface, 0.6),
                    ))
                    .when(!is_open, |el| el.invisible().group_hover(group, |s| s.visible()))
                    // A press on the button must not open the conversation below it.
                    .child(div().on_mouse_down(MouseButton::Left, |_, _, cx| cx.stop_propagation()).child(button)),
            )
            .context_menu(move |popup, _, _| menu(popup))
            .into_any_element()
    }

    fn render_list(&self, p: &Palette, lang: Language, cx: &mut Context<Self>) -> AnyElement {
        let p = *p;
        div()
            .relative()
            .flex_1()
            .min_h_0()
            .pt(px(4.))
            .child(
                v_virtual_list(
                    cx.entity(),
                    ElementId::Name(format!("inbox-list:{}", self.list_key).into()),
                    self.sizes.clone(),
                    move |this, range, _, cx| {
                        this.page_if_near_end(range.end, cx);
                        let rows = this.rows.clone();
                        rows[range].iter().map(|row| this.render_row(row, &p, lang, cx)).collect()
                    },
                )
                .track_scroll(&self.scroll),
            )
            .vertical_scrollbar(&self.scroll)
            .into_any_element()
    }

    fn render_placeholder(&self, content: Content, p: &Palette, lang: Language, cx: &mut Context<Self>) -> AnyElement {
        let workspace = self.workspace.read(cx);
        let area = div().flex_1().min_h_0().overflow_hidden();
        let action = |id, title: &'static str, cx: &App| pill(id, title, true, p, cx);
        match content {
            Content::List | Content::Loading => {
                let compact = rows::is_compact(cx);
                area.px(px(10.))
                    .py(px(8.))
                    .child(v_flex().gap(px(4.)).children((0..9).map(|ix| thread_skeleton(ix, compact))))
            }
            Content::SignIn => {
                let provider = workspace.active;
                area.child(notice(
                    Glyph::UserCircle,
                    lang.pick(format!("Chưa đăng nhập {}", provider.title()), format!("Not signed in to {}", provider.title())),
                    None,
                    vec![
                        action("inbox-sign-in", lang.pick("Đăng nhập…", "Sign in…"), cx)
                            .on_click(cx.listener(move |this, _, _, cx| {
                                this.workspace.update(cx, |w, cx| w.open_overlay(Overlay::Connect(provider), cx));
                            }))
                            .into_any_element(),
                    ],
                    p,
                ))
            }
            Content::Unreachable => area.child(notice(
                Glyph::DangerTriangle,
                lang.pick("Không tải được đoạn chat", "Couldn’t load conversations"),
                Some(lang.pick("Kiểm tra kết nối mạng rồi thử lại.", "Check your connection and try again.").into()),
                vec![
                    action("inbox-retry", Key::Retry.text(lang), cx)
                        .on_click(cx.listener(|this, _, _, cx| this.sync(cx)))
                        .into_any_element(),
                ],
                p,
            )),
            Content::Empty => {
                let mut actions = Vec::new();
                let mut hint = Some(Key::TryAnotherFilter.text(lang).into());
                if let Route::Provider(provider) = workspace.route {
                    let session = workspace.session(provider).read(cx);
                    let is_filtered = !session.search_query.is_empty() || session.unread_only;
                    if !is_filtered {
                        hint = None;
                    }
                    if provider == ProviderId::Zalo && !is_filtered {
                        actions.push(
                            action("inbox-phone-sync", lang.pick("Đồng bộ từ điện thoại…", "Sync from phone…"), cx)
                                .on_click(cx.listener(|this, _, _, cx| {
                                    this.workspace.update(cx, |w, cx| w.open_overlay(Overlay::Restore, cx));
                                }))
                                .into_any_element(),
                        );
                    }
                    if session.has_more_threads && !session.is_loading_more_threads {
                        actions.push(self.render_load_more(p, lang, cx).into_any_element());
                    }
                } else if workspace.unified_search.is_empty() && !workspace.unified_unread_only {
                    hint = None;
                }
                area.child(notice(Glyph::ChatRoundDots, Key::NoConversations.text(lang), hint, actions, p))
            }
        }
        .into_any_element()
    }

    fn render_errors(&self, p: &Palette, lang: Language, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let workspace = self.workspace.read(cx);
        let providers = match workspace.route {
            Route::Unified => ProviderId::ALL.to_vec(),
            Route::Provider(provider) => vec![provider],
        };
        providers
            .into_iter()
            .filter_map(|provider| {
                let session = workspace.session(provider).clone();
                let message = session.read(cx).thread_action_error.clone()?;
                let dismiss = round_button(
                    ElementId::Name(format!("inbox-error-close:{provider}").into()),
                    Key::Close.text(lang),
                    glyph(Glyph::Close, px(11.)),
                    22.,
                    (transparent_black(), p.text_muted),
                    p,
                    cx,
                )
                .on_click(move |_, _, cx| {
                    session.update(cx, |session, cx| {
                        session.thread_action_error = None;
                        cx.notify();
                    });
                });
                Some(
                    h_flex()
                        .id(ElementId::Name(format!("inbox-error:{provider}").into()))
                        .role(Role::Alert)
                        .aria_label(message.clone())
                        .flex_none()
                        .mx(px(10.))
                        .mt(px(6.))
                        .px(px(10.))
                        .py(px(6.))
                        .gap(px(8.))
                        .rounded(px(10.))
                        .bg(p.danger.opacity(0.12))
                        .text_size(px(12.))
                        .text_color(p.text)
                        .child(glyph(Glyph::DangerTriangle, px(13.)).flex_none().text_color(p.danger))
                        .child(div().flex_1().min_w_0().child(message))
                        .child(dismiss)
                        .into_any_element(),
                )
            })
            .collect()
    }
}

fn search_placeholder(lang: Language) -> &'static str {
    lang.pick("Tìm hội thoại", "Search conversations")
}

fn fill_menu(menu: PopupMenu, entries: &[Entry], row: &Rc<ThreadRow>, this: &WeakEntity<InboxPane>) -> PopupMenu {
    entries.iter().enumerate().fold(menu.min_w(px(200.)), |menu, (ix, entry)| {
        let (this, row, command) = (this.clone(), row.clone(), entry.command.clone());
        let item = PopupMenuItem::new(entry.label).when(entry.danger, PopupMenuItem::danger).on_click(
            move |_, window, cx| {
                this.update(cx, |this, cx| this.run(command.clone(), &row, window, cx)).ok();
            },
        );
        menu.when(entry.starts_section && ix > 0, PopupMenu::separator).item(item)
    })
}

impl Render for InboxPane {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        let lang = lang(cx);
        let content = rows::content(self.workspace.read(cx), &self.rows, cx);
        v_flex()
            .size_full()
            .text_color(p.text)
            .child(self.render_header(&p, window, cx))
            .child(div().flex_none().h(px(1.)).mx(px(14.)).bg(p.text.opacity(0.08)))
            .children(self.render_errors(&p, lang, cx))
            .child(match content {
                Content::List => self.render_list(&p, lang, cx),
                other => self.render_placeholder(other, &p, lang, cx),
            })
    }
}
