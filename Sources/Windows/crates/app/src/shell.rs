//! Main window: panel layout, overlays, shortcuts, notifications and tray wiring.
use std::collections::HashMap;
use std::time::{Duration, SystemTime};

use gpui_kit::component::{TitleBar, h_flex, v_flex};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_account::{CallController, CallEvent, ConnectDialog, ConnectView, RestoreView, SettingsView};
use messenger_chat::{
    ChatEvent, ChatPane, ForwardDialog, NicknameEditor, PhotoViewer, ReactionDetails, ThreadEmojiPicker, ThreadInfo,
};
use messenger_core::l10n::{Key, language, tr};
use messenger_core::model::{AccountId, ProviderId, WorkspaceConversation};
use messenger_inbox::{InboxEvent, InboxPane, NavRail, NewChatDialog, QuickSwitcher};
use messenger_store::{NavigationPosition, Overlay, Route, SessionEvent, Settings, Workspace};
use messenger_ui::{Glyph, glass, glyph, palette};

use crate::native::{Instance, NativeWindow};
use crate::tray::{Tray, TrayCommand};

actions!(messenger, [OpenQuickSwitcher, FocusSearch, SyncAll, OpenSettings, NewChat, HideWindow, CloseOverlay]);

/// Ctrl+1 to Ctrl+9.
#[derive(Clone, PartialEq, Action)]
#[action(namespace = messenger, no_json)]
struct SelectConversation(usize);

const CONTEXT: &str = "Shell";
const GAP: f32 = 12.;
const PANEL_RADIUS: f32 = 14.;
const RAIL_EXPANDED: f32 = 190.;
const RAIL_COLLAPSED: f32 = 50.;
const INFO_WIDTH: f32 = 296.;
const SIDEBAR_MIN: f32 = 260.;
const SIDEBAR_MAX: f32 = 420.;
const CHAT_MIN: f32 = 320.;
const WAKE_POLL: Duration = Duration::from_secs(15);
const WAKE_GAP: Duration = Duration::from_secs(60);

pub fn bind_keys(cx: &mut App) {
    let scope = Some(CONTEXT);
    cx.bind_keys([
        KeyBinding::new("ctrl-k", OpenQuickSwitcher, scope),
        KeyBinding::new("ctrl-f", FocusSearch, scope),
        KeyBinding::new("ctrl-r", SyncAll, scope),
        KeyBinding::new("ctrl-n", NewChat, scope),
        KeyBinding::new("ctrl-,", OpenSettings, scope),
        KeyBinding::new("ctrl-w", HideWindow, scope),
        KeyBinding::new("escape", CloseOverlay, scope),
    ]);
    let digits = ["ctrl-1", "ctrl-2", "ctrl-3", "ctrl-4", "ctrl-5", "ctrl-6", "ctrl-7", "ctrl-8", "ctrl-9"];
    cx.bind_keys(digits.into_iter().enumerate().map(|(index, key)| KeyBinding::new(key, SelectConversation(index), scope)));
}

/// What clicking a system notification opens.
#[derive(Clone)]
enum NotificationTarget {
    Thread(AccountId, String),
    Call(AccountId),
}

pub struct Shell {
    workspace: Entity<Workspace>,
    rail: Entity<NavRail>,
    inbox: Entity<InboxPane>,
    chat: Entity<ChatPane>,
    info: Entity<ThreadInfo>,
    connect: Entity<ConnectView>,
    calls: Entity<CallController>,
    overlay: Option<(Overlay, AnyView)>,
    inbox_collapsed: bool,
    /// Pointer x and sidebar width when the current resize drag began.
    resize_start: Option<(Pixels, f32)>,
    sidebar_width: f32,
    focus: FocusHandle,
    native: Option<NativeWindow>,
    tray: Option<Tray>,
    recent: Vec<WorkspaceConversation>,
    badge: Option<usize>,
    notifications: HashMap<SharedString, NotificationTarget>,
    _subscriptions: Vec<Subscription>,
    _tasks: Vec<Task<()>>,
}

impl Shell {
    pub fn new(workspace: Entity<Workspace>, instance: Instance, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let inbox = cx.new(|cx| InboxPane::new(workspace.clone(), window, cx));
        let chat = cx.new(|cx| ChatPane::new(workspace.clone(), window, cx));
        let calls = cx.new(|cx| CallController::new(workspace.clone(), cx));

        let mut subscriptions = vec![
            cx.observe_global::<Settings>(|_, cx| cx.notify()),
            cx.observe_in(&workspace, window, |this, _, window, cx| this.workspace_changed(window, cx)),
            cx.subscribe_in(&inbox, window, |this, _, event, _, cx| match event {
                InboxEvent::Collapse => this.set_inbox_collapsed(true, cx),
            }),
            cx.subscribe_in(&chat, window, |this, _, event, _, cx| match event {
                ChatEvent::ExpandInbox => this.set_inbox_collapsed(false, cx),
                ChatEvent::Call(destination, kind) => {
                    let (destination, kind) = (destination.clone(), *kind);
                    this.calls.update(cx, |calls, cx| calls.start(destination, kind, cx));
                }
            }),
            cx.subscribe_in(&calls, window, |this, _, event, window, cx| match event {
                CallEvent::Incoming(account, title) => {
                    let title = SharedString::from(title.clone());
                    let body = language().pick("Mở cửa sổ gọi để trả lời.", "Open the call window to answer.");
                    this.notify(NotificationTarget::Call(account.clone()), title, body.into(), window, cx);
                }
            }),
            cx.on_app_quit(|this, cx| {
                this.tray = None;
                this.calls.update(cx, |calls, cx| calls.stop(cx));
                this.workspace.update(cx, |workspace, cx| workspace.stop(cx));
                async {}
            }),
        ];
        for provider in ProviderId::ALL {
            let session = workspace.read(cx).session(provider).clone();
            subscriptions.push(cx.subscribe_in(&session, window, |this, session, event, window, cx| {
                let SessionEvent::Incoming { thread_id, title, body } = event else { return };
                let session = session.read(cx);
                let Some(value) = session.account_id.clone() else { return };
                let account = AccountId { provider: session.provider, value };
                let body = if body.is_empty() {
                    language().pick("Đã gửi một tệp đính kèm", "Sent an attachment").into()
                } else {
                    SharedString::from(body.clone())
                };
                let target = NotificationTarget::Thread(account, thread_id.clone());
                this.notify(target, title.clone().into(), body, window, cx);
            }));
        }

        let native = NativeWindow::of(window);
        window.on_window_should_close(cx, move |_, _| {
            // Closing keeps receiving messages from the tray, as the menu bar item does on macOS.
            native.inspect(|native| native.hide()).is_none()
        });

        let (sender, receiver) = async_channel::unbounded();
        let activate = sender.clone();
        instance.listen(move || {
            let _ = activate.try_send(TrayCommand::Open);
        });
        let tray = Tray::new(sender).inspect_err(|error| eprintln!("tray icon unavailable: {error:#}")).ok();

        let handle = window.window_handle();
        let weak = cx.weak_entity();
        cx.on_system_notification_response(move |response, cx| {
            let _ = handle.update(cx, |_, window, cx| {
                let _ = weak.update(cx, |this, cx| this.open_notification(&response.tag, window, cx));
            });
        });

        let tasks = vec![
            cx.spawn_in(window, async move |this, cx| {
                while let Ok(command) = receiver.recv().await {
                    if this.update_in(cx, |this, window, cx| this.tray_command(command, window, cx)).is_err() {
                        break;
                    }
                }
            }),
            cx.spawn(async move |this, cx| {
                // Timers pause during sleep, so a large wall-clock jump means the PC just woke up.
                let mut last = SystemTime::now();
                loop {
                    cx.background_executor().timer(WAKE_POLL).await;
                    let woke = last.elapsed().is_ok_and(|gap| gap > WAKE_GAP);
                    last = SystemTime::now();
                    if woke && this.update(cx, |this, cx| this.sync_all(cx)).is_err() {
                        break;
                    }
                }
            }),
        ];

        workspace.update(cx, |workspace, cx| {
            #[cfg(feature = "driver")]
            if crate::demo::is_enabled() {
                return crate::demo::fill(workspace, cx);
            }
            workspace.start(cx)
        });
        let mut this = Self {
            rail: cx.new(|cx| NavRail::new(workspace.clone(), window, cx)),
            info: cx.new(|cx| ThreadInfo::new(workspace.clone(), window, cx)),
            connect: cx.new(|cx| ConnectView::new(workspace.clone(), window, cx)),
            workspace,
            inbox,
            chat,
            calls,
            overlay: None,
            inbox_collapsed: false,
            resize_start: None,
            sidebar_width: Settings::get(cx).sidebar_width,
            focus: cx.focus_handle(),
            native,
            tray,
            recent: Vec::new(),
            badge: None,
            notifications: HashMap::new(),
            _subscriptions: subscriptions,
            _tasks: tasks,
        };
        this.focus.focus(window, cx);
        this.workspace_changed(window, cx);
        this
    }

    fn workspace_changed(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.sync_overlay(window, cx);
        let workspace = self.workspace.read(cx);
        let unread = workspace.unread_total(cx);
        self.recent = workspace.all_conversations(cx).into_iter().take(6).collect();
        if !self.has_conversation(cx) && self.inbox_collapsed {
            self.set_inbox_collapsed(false, cx);
        }
        let calls = self.call_accounts(cx);
        if let Some(tray) = &mut self.tray
            && let Err(error) = tray.update(unread, &self.recent, &calls)
        {
            eprintln!("tray update failed: {error:#}");
        }
        if self.badge != Some(unread) {
            self.badge = Some(unread);
            if let Some(Err(error)) = self.native.map(|native| native.set_badge(unread)) {
                eprintln!("taskbar badge failed: {error}");
            }
        }
        cx.notify();
    }

    /// Keeps one view per open overlay so its inputs survive workspace updates.
    fn sync_overlay(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let wanted = self.workspace.read(cx).overlay.clone();
        if self.overlay.as_ref().map(|(overlay, _)| overlay) == wanted.as_ref() {
            return;
        }
        let had_overlay = self.overlay.take().is_some();
        let Some(overlay) = wanted else {
            if had_overlay && self.has_conversation(cx) {
                self.chat.update(cx, |chat, cx| chat.focus_composer(window, cx));
            } else if had_overlay {
                self.focus.focus(window, cx);
            }
            return;
        };
        let workspace = self.workspace.clone();
        macro_rules! view {
            ($view:ident) => {
                cx.new(|cx| $view::new(workspace, window, cx)).into()
            };
        }
        let view: AnyView = match &overlay {
            Overlay::Settings => view!(SettingsView),
            Overlay::Connect(_) => view!(ConnectDialog),
            Overlay::QuickSwitcher => view!(QuickSwitcher),
            Overlay::NewChat => view!(NewChatDialog),
            Overlay::Restore => view!(RestoreView),
            Overlay::Forward(_) => view!(ForwardDialog),
            Overlay::ConfirmUnsend(_) => cx.new(|cx| ConfirmUnsend::new(workspace, window, cx)).into(),
            Overlay::Reactions(_) => view!(ReactionDetails),
            Overlay::Photo { .. } => view!(PhotoViewer),
            Overlay::Emoji => view!(ThreadEmojiPicker),
            Overlay::Nicknames(_) => view!(NicknameEditor),
        };
        self.overlay = Some((overlay, view));
    }

    fn has_conversation(&self, cx: &App) -> bool {
        self.workspace.read(cx).active_session().read(cx).selected_thread_id.is_some()
    }

    fn set_inbox_collapsed(&mut self, collapsed: bool, cx: &mut Context<Self>) {
        self.inbox_collapsed = collapsed;
        self.chat.update(cx, |chat, cx| chat.set_inbox_collapsed(collapsed, cx));
        cx.notify();
    }

    fn open_overlay(&mut self, overlay: Overlay, cx: &mut Context<Self>) {
        if !self.workspace.read(cx).connected(cx).is_empty() {
            self.workspace.update(cx, |workspace, cx| workspace.open_overlay(overlay, cx));
        }
    }

    fn sync_all(&mut self, cx: &mut Context<Self>) {
        self.workspace.update(cx, |workspace, cx| workspace.sync_all(cx));
    }

    fn show_window(&self, window: &mut Window) {
        if let Some(native) = self.native {
            native.show();
        }
        window.activate_window();
    }

    fn tray_command(&mut self, command: TrayCommand, window: &mut Window, cx: &mut Context<Self>) {
        match command {
            TrayCommand::Open => self.show_window(window),
            TrayCommand::OpenRecent(index) => {
                self.show_window(window);
                if let Some(item) = self.recent.get(index).cloned() {
                    self.workspace.update(cx, |workspace, cx| workspace.select(&item, cx));
                }
            }
            TrayCommand::Calls(provider) => {
                let account = self.workspace.read(cx).account(provider, cx);
                if let Some(account) = account {
                    self.calls.update(cx, |calls, cx| calls.show(&account, cx));
                }
            }
            TrayCommand::Sync => self.sync_all(cx),
            TrayCommand::Quit => cx.quit(),
        }
    }

    /// Signed-in accounts that can place calls, in provider order.
    fn call_accounts(&self, cx: &App) -> Vec<ProviderId> {
        let workspace = self.workspace.read(cx);
        [ProviderId::Messenger, ProviderId::Instagram]
            .into_iter()
            .filter(|provider| workspace.account(*provider, cx).is_some())
            .collect()
    }

    fn notify(
        &mut self,
        target: NotificationTarget,
        title: SharedString,
        body: SharedString,
        window: &Window,
        cx: &mut Context<Self>,
    ) {
        if !Settings::get(cx).notifications_enabled || window.is_window_active() {
            return;
        }
        // One toast per conversation: a newer message replaces the older toast. Tags are length-limited.
        let tag: SharedString = match &target {
            NotificationTarget::Thread(account, thread) => format!("m{:016x}", hash(&(account, thread))),
            NotificationTarget::Call(account) => format!("c{:016x}", hash(account)),
        }
        .into();
        self.notifications.insert(tag.clone(), target);
        cx.show_system_notification(SystemNotification { tag, title, body, actions: Vec::new() });
    }

    fn open_notification(&mut self, tag: &SharedString, window: &mut Window, cx: &mut Context<Self>) {
        self.show_window(window);
        match self.notifications.remove(tag) {
            Some(NotificationTarget::Thread(account, thread)) => {
                self.workspace.update(cx, |workspace, cx| workspace.open_external(&account, &thread, cx));
            }
            Some(NotificationTarget::Call(account)) => {
                self.calls.update(cx, |calls, cx| calls.show(&account, cx));
            }
            None => {}
        }
    }

    fn render_panels(&self, window: &Window, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        let has_conversation = self.has_conversation(cx);
        let show_info = has_conversation && self.workspace.read(cx).show_info;
        let header_navigation = Settings::get(cx).navigation_position == NavigationPosition::Header;
        let rail = if header_navigation { 0. } else if Settings::get(cx).nav_rail_expanded { RAIL_EXPANDED } else { RAIL_COLLAPSED };
        let sidebar = sidebar_width(self.sidebar_width, window.viewport_size().width.into(), rail, show_info);

        h_flex()
            .flex_1()
            .min_h_0()
            .px(px(GAP))
            .pb(px(GAP))
            .when(!header_navigation, |row| row.child(div().h_full().flex_none().w(px(rail)).child(self.rail.clone())))
            .when(!self.inbox_collapsed, |row| {
                row.child(
                    glass(px(PANEL_RADIUS), cx)
                        .when(!header_navigation, |panel| panel.ml(px(GAP)))
                        .h_full()
                        .flex_none()
                        .w(px(sidebar))
                        .overflow_hidden()
                        .child(self.inbox.clone()),
                )
            })
            .when(!header_navigation || !self.inbox_collapsed, |row| {
                row.child(self.render_resize_handle(sidebar, cx))
            })
            .child(glass(px(PANEL_RADIUS), cx).h_full().flex_1().min_w_0().overflow_hidden().map(|panel| {
                if has_conversation {
                    panel.child(self.chat.clone())
                } else {
                    panel.child(
                        v_flex()
                            .size_full()
                            .items_center()
                            .justify_center()
                            .gap(px(30.))
                            .child(glyph(Glyph::ChatRoundDots, px(84.)).text_color(colors.accent))
                            .child(div().text_xl().font_weight(FontWeight::BOLD).child(tr(Key::NoThreadSelected))),
                    )
                }
            }))
            .when(show_info, |row| {
                row.child(
                    glass(px(PANEL_RADIUS), cx)
                        .ml(px(GAP))
                        .h_full()
                        .flex_none()
                        .w(px(INFO_WIDTH))
                        .overflow_hidden()
                        .child(self.info.clone()),
                )
            })
    }

    /// The gap between inbox and chat, draggable while the inbox is visible.
    fn render_resize_handle(&self, sidebar: f32, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        let active = self.resize_start.is_some();
        div()
            .id("resize-inbox")
            .group("resize-inbox")
            .h_full()
            .w(px(GAP))
            .flex_none()
            .flex()
            .items_center()
            .justify_center()
            .when(!self.inbox_collapsed, |handle| {
                handle
                    .cursor_col_resize()
                    .on_mouse_down(
                        MouseButton::Left,
                        cx.listener(move |this, event: &MouseDownEvent, _, cx| {
                            this.resize_start = Some((event.position.x, sidebar));
                            cx.stop_propagation();
                            cx.notify();
                        }),
                    )
                    .child(
                        div()
                            .w(px(2.5))
                            .h(px(if active { 44. } else { 32. }))
                            .rounded_full()
                            .when(active, |bar| bar.bg(colors.text_muted))
                            .group_hover("resize-inbox", |bar| bar.bg(colors.text_muted.opacity(0.5))),
                    )
            })
    }

    fn render_overlay(&self, cx: &mut Context<Self>) -> Option<impl IntoElement> {
        let (overlay, view) = self.overlay.as_ref()?;
        let fills_window = matches!(overlay, Overlay::Photo { .. });
        Some(
            div()
                .id("overlay")
                .absolute()
                .inset_0()
                .flex()
                .items_center()
                .justify_center()
                .bg(palette(cx).scrim)
                .occlude()
                .on_click(cx.listener(|this, _, _, cx| {
                    this.workspace.update(cx, |workspace, cx| workspace.close_overlay(cx));
                }))
                .child(
                    div()
                        .id("overlay-content")
                        .occlude()
                        .on_click(|_, _, cx| cx.stop_propagation())
                        .when(fills_window, |content| content.size_full())
                        .child(view.clone()),
                ),
        )
    }
}

impl Focusable for Shell {
    fn focus_handle(&self, _: &App) -> FocusHandle {
        self.focus.clone()
    }
}

impl Render for Shell {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        let workspace = self.workspace.read(cx);
        let connected = !workspace.connected(cx).is_empty();
        let title = match workspace.route {
            _ if !connected => "Messenger",
            Route::Unified => language().pick("Tất cả hộp thư", "All inbox"),
            Route::Provider(provider) => provider.title(),
        };

        v_flex()
            .id("shell")
            .key_context(CONTEXT)
            .track_focus(&self.focus)
            .size_full()
            .relative()
            .bg(colors.window)
            .text_color(colors.text)
            .text_size(px(13.))
            .on_action(cx.listener(|this, _: &OpenQuickSwitcher, _, cx| this.open_overlay(Overlay::QuickSwitcher, cx)))
            .on_action(cx.listener(|this, _: &OpenSettings, _, cx| this.open_overlay(Overlay::Settings, cx)))
            .on_action(cx.listener(|this, _: &NewChat, _, cx| this.open_overlay(Overlay::NewChat, cx)))
            .on_action(cx.listener(|this, _: &SyncAll, _, cx| this.sync_all(cx)))
            .on_action(cx.listener(|this, _: &HideWindow, _, _| {
                if let Some(native) = this.native {
                    native.hide();
                }
            }))
            .on_action(cx.listener(|this, _: &FocusSearch, window, cx| {
                this.set_inbox_collapsed(false, cx);
                this.inbox.update(cx, |inbox, cx| inbox.focus_search(window, cx));
            }))
            .on_action(cx.listener(|this, _: &CloseOverlay, _, cx| {
                if this.overlay.is_some() {
                    this.workspace.update(cx, |workspace, cx| workspace.close_overlay(cx));
                } else {
                    cx.propagate();
                }
            }))
            .on_action(cx.listener(|this, action: &SelectConversation, _, cx| {
                this.workspace.update(cx, |workspace, cx| workspace.select_index(action.0, cx));
            }))
            .when(self.resize_start.is_some(), |shell| {
                shell
                    .on_mouse_move(cx.listener(|this, event: &MouseMoveEvent, _, cx| {
                        if let Some((start, width)) = this.resize_start {
                            this.sidebar_width = width + f32::from(event.position.x - start);
                            cx.notify();
                        }
                    }))
                    .on_mouse_up(
                        MouseButton::Left,
                        cx.listener(|this, _, _, cx| {
                            this.resize_start = None;
                            this.sidebar_width = this.sidebar_width.clamp(SIDEBAR_MIN, SIDEBAR_MAX);
                            let width = this.sidebar_width;
                            Settings::update(cx, |settings| settings.sidebar_width = width);
                            cx.notify();
                        }),
                    )
            })
            .child(
                TitleBar::new()
                    .bg(transparent_black())
                    .border_b_0()
                    .map(|bar| {
                        if connected && Settings::get(cx).navigation_position == NavigationPosition::Header {
                            bar.child(div().flex_1().min_w_0().child(self.rail.clone()))
                        } else {
                            bar.child(div().flex_1().text_center().text_xs().text_color(colors.text_muted).child(title))
                        }
                    }),
            )
            .map(|shell| {
                if connected {
                    shell.child(self.render_panels(window, cx))
                } else {
                    shell.child(div().flex_1().min_h_0().child(self.connect.clone()))
                }
            })
            .children(self.render_overlay(cx))
    }
}

/// Fits the saved width to the window, always leaving room for the chat.
fn sidebar_width(saved: f32, window: f32, rail: f32, show_info: bool) -> f32 {
    let info = if show_info { INFO_WIDTH + GAP } else { 0. };
    let available = window - rail - info - CHAT_MIN - GAP * 4.;
    saved.min(available).clamp(SIDEBAR_MIN, SIDEBAR_MAX)
}

fn hash(value: &impl std::hash::Hash) -> u64 {
    use std::hash::{DefaultHasher, Hasher};
    let mut hasher = DefaultHasher::new();
    value.hash(&mut hasher);
    hasher.finish()
}

/// "Unsend for everyone?" prompt.
struct ConfirmUnsend {
    workspace: Entity<Workspace>,
}

impl ConfirmUnsend {
    fn new(workspace: Entity<Workspace>, _: &mut Window, _: &mut Context<Self>) -> Self {
        Self { workspace }
    }
}

impl Render for ConfirmUnsend {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        use gpui_kit::component::button::{Button, ButtonVariants as _};
        let colors = palette(cx);
        v_flex()
            .w(px(340.))
            .p(px(20.))
            .gap(px(14.))
            .rounded(px(PANEL_RADIUS))
            .bg(colors.overlay)
            .border_1()
            .border_color(colors.panel_border)
            .child(div().text_size(px(19.)).font_weight(FontWeight::BOLD).child(tr(Key::UnsendConfirmTitle)))
            .child(div().text_color(colors.text_muted).child(tr(Key::UnsendConfirmBody)))
            .child(
                h_flex()
                    .justify_end()
                    .gap_2()
                    .child(Button::new("cancel").ghost().label(tr(Key::Cancel)).on_click(cx.listener(|this, _, _, cx| {
                        this.workspace.update(cx, |workspace, cx| workspace.close_overlay(cx));
                    })))
                    .child(Button::new("unsend").danger().label(tr(Key::Unsend)).on_click(cx.listener(|this, _, _, cx| {
                        this.workspace.update(cx, |workspace, cx| {
                            if let Some(Overlay::ConfirmUnsend(message)) = workspace.overlay.take() {
                                workspace.active_session().clone().update(cx, |session, cx| session.unsend(message.id, cx));
                            }
                            cx.notify();
                        });
                    }))),
            )
    }
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;

    #[test]
    fn sidebar_leaves_room_for_chat() {
        assert_eq!(sidebar_width(300., 1260., RAIL_EXPANDED, false), 300.);
        assert_eq!(sidebar_width(900., 1920., RAIL_EXPANDED, false), SIDEBAR_MAX);
        assert_eq!(sidebar_width(10., 1920., RAIL_EXPANDED, false), SIDEBAR_MIN);
        let tight = sidebar_width(420., 1160., RAIL_EXPANDED, true);
        assert!(tight >= SIDEBAR_MIN && tight < 420.);
    }
}
