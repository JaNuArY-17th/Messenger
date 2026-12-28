//! The Accounts section: one card per provider, then sync and cache maintenance.
use gpui_kit::component::button::{Button, ButtonVariant, ButtonVariants as _};
use gpui_kit::component::menu::{DropdownMenu as _, PopupMenuItem};
use gpui_kit::component::{Disableable as _, Sizable as _, WindowExt as _, h_flex};
use gpui_kit::*;
use messenger_core::l10n::{Key, tr};
use messenger_core::model::{AuthState, ProviderId};
use messenger_store::{ConnectionState, Overlay, RestoreRequest, Session};
use messenger_ui::{Avatar, clear_media_cache, palette, provider_logo};

use super::SettingsView;
use super::widgets::{card, error_row, row};
use crate::widgets::text;

fn connection_text(state: ConnectionState) -> &'static str {
    match state {
        ConnectionState::Online => text("Đã kết nối", "Connected"),
        ConnectionState::Offline => text("Ngoại tuyến", "Offline"),
        ConnectionState::Reconnecting => text("Đang kết nối lại…", "Reconnecting…"),
        ConnectionState::Syncing => text("Đang đồng bộ…", "Syncing…"),
        ConnectionState::Failed => text("Lỗi kết nối", "Connection failed"),
        ConnectionState::Expired => text("Phiên đăng nhập đã hết hạn", "Session expired"),
    }
}

/// Asks before running `on_ok`.
fn confirm(
    title: String,
    body: &'static str,
    action: &'static str,
    variant: ButtonVariant,
    on_ok: impl Fn(&mut App) + Clone + 'static,
    window: &mut Window,
    cx: &mut App,
) {
    window.open_alert_dialog(cx, move |alert, _, _| {
        let on_ok = on_ok.clone();
        alert
            .confirm()
            .title(title.clone())
            .description(body)
            .cancel_text(tr(Key::Cancel))
            .ok_text(action)
            .ok_variant(variant)
            .on_ok(move |_, _, cx| {
                on_ok(cx);
                true
            })
    });
}

fn sign_out_row(provider: ProviderId, session: Entity<Session>, cx: &App) -> AnyElement {
    let button = Button::new(("sign-out", provider as usize)).small().danger().label(tr(Key::SignOut)).on_click(
        move |_, window, cx| {
            let session = session.clone();
            let name = provider.title();
            let title = text(format!("Đăng xuất khỏi {name}?"), format!("Sign out of {name}?"));
            let body = text(
                "Bạn sẽ cần đăng nhập lại để xem tin nhắn của tài khoản này.",
                "You will have to sign in again to see this account's messages.",
            );
            let on_ok = move |cx: &mut App| session.update(cx, |session, cx| session.sign_out(cx));
            confirm(title, body, tr(Key::SignOut), ButtonVariant::Danger, on_ok, window, cx);
        },
    );
    row(text("Phiên đăng nhập", "Account session"), None, button, cx)
}

fn phone_sync_rows(session: &Entity<Session>, cx: &App) -> Vec<AnyElement> {
    let state = session.read(cx);
    let (restore, online) = (state.restore.clone(), state.connection == ConnectionState::Online);
    let session = session.clone();
    let button = if restore.busy {
        Button::new("phone-sync-cancel").small().label(text("Hủy đồng bộ", "Cancel sync")).on_click(move |_, _, cx| {
            session.update(cx, |session, cx| session.restore_history(RestoreRequest::CancelPhoneSync, cx));
        })
    } else {
        Button::new("phone-sync")
            .small()
            .primary()
            .disabled(!online)
            .label(text("Đồng bộ từ điện thoại…", "Sync from phone…"))
            .on_click(move |_, window, cx| {
                let session = session.clone();
                let title = text("Đồng bộ từ điện thoại?", "Request sync from phone?").to_owned();
                let body = text(
                    "Zalo sẽ yêu cầu bạn xác nhận trên điện thoại. Hãy giữ ứng dụng mở trong lúc chuyển.",
                    "Zalo will ask you to confirm on your phone. Keep this app open during the transfer.",
                );
                let on_ok = move |cx: &mut App| {
                    session.update(cx, |session, cx| session.restore_history(RestoreRequest::StartPhoneSync, cx));
                };
                let action = text("Yêu cầu đồng bộ", "Request sync");
                confirm(title, body, action, ButtonVariant::Primary, on_ok, window, cx);
            })
    };
    let status = restore.status.unwrap_or_else(|| {
        text("Nhập lịch sử tin nhắn cũ từ điện thoại.", "Import older message history from your phone.").into()
    });
    let title = text("Đồng bộ tin nhắn từ điện thoại", "Phone message sync");
    let mut rows = vec![row(title, Some(status.into()), button, cx)];
    rows.extend(restore.error.map(|error| error_row(error, cx)));
    rows
}

/// A dropdown pill showing `selected` among `options`.
fn option_pill(
    id: &'static str,
    options: Vec<(i64, &'static str)>,
    selected: i64,
    disabled: bool,
    pick: impl Fn(i64, &mut App) + Clone + 'static,
) -> impl IntoElement {
    let label = options
        .iter()
        .find(|(value, _)| *value == selected)
        .map_or_else(|| selected.to_string(), |(_, label)| (*label).to_owned());
    Button::new(id)
        .small()
        .label(label)
        .disabled(disabled)
        .dropdown_menu_with_anchor(Anchor::BottomRight, move |menu, _, _| {
            options.iter().fold(menu, |menu, &(value, label)| {
                let pick = pick.clone();
                menu.item(
                    PopupMenuItem::new(label)
                        .checked(value == selected)
                        .on_click(move |_, _, cx| pick(value, cx)),
                )
            })
        })
}

/// Backfill settings and the backend health check of a signed-in Messenger account.
fn engine_rows(session: &Entity<Session>, cx: &App) -> Vec<AnyElement> {
    let engine = session.read(cx).engine.clone();
    let loading = engine.is_busy();
    let available = engine.settings.is_some();
    let batch_count = engine.settings.as_ref().map_or(-1, |settings| settings.batch_count);
    let batch_delay = engine.settings.as_ref().map_or(2000, |settings| settings.batch_delay_ms);

    let batch_session = session.clone();
    let batch_pill = option_pill(
        "thread-backfill-pages",
        vec![
            (-1, text("Không giới hạn (-1)", "Unlimited (-1)")),
            (0, text("Tắt (0)", "Off (0)")),
            (5, text("5 trang", "5 pages")),
            (10, text("10 trang", "10 pages")),
            (25, text("25 trang", "25 pages")),
        ],
        batch_count,
        loading || !available,
        move |count, cx| {
            batch_session.update(cx, |session, cx| session.update_engine_settings(count, batch_delay, cx));
        },
    );
    let delay_session = session.clone();
    let delay_pill = option_pill(
        "thread-backfill-delay",
        vec![
            (1000, text("1 giây", "1s")),
            (2000, text("2 giây (Mặc định)", "2s (Default)")),
            (3000, text("3 giây", "3s")),
            (5000, text("5 giây", "5s")),
        ],
        batch_delay,
        loading || !available,
        move |delay, cx| {
            delay_session.update(cx, |session, cx| session.update_engine_settings(batch_count, delay, cx));
        },
    );
    let checking = engine.is_checking;
    let check_session = session.clone();
    let check = Button::new("check-backend")
        .small()
        .primary()
        .disabled(loading)
        .label(if checking {
            text("Đang kiểm tra…", "Checking…")
        } else {
            text("Kiểm tra backend", "Check Backend")
        })
        .on_click(move |_, _, cx| {
            check_session.update(cx, |session, cx| session.check_backend_health(cx));
        });
    let diag_session = session.clone();
    let diag_btn = Button::new("load-diagnostics")
        .small()
        .disabled(loading)
        .label(text("Tải chẩn đoán", "Load diagnostics"))
        .on_click(move |_, _, cx| {
            diag_session.update(cx, |session, cx| session.load_diagnostics(cx));
        });
    let clear_video_session = session.clone();
    let has_clearable_video = engine.video_storage.as_ref().is_some_and(|s| s.db_video_blob_count > 0);
    let clear_video_btn = Button::new("clear-video-storage")
        .small()
        .disabled(loading || !has_clearable_video)
        .label(tr(Key::VideoStorageClear))
        .on_click(move |_, _, cx| {
            clear_video_session.update(cx, |session, cx| session.clear_video_storage(cx));
        });
    let mut rows = vec![
        row(
            text("Số trang tải lịch sử", "Thread Backfill Pages"),
            Some(engine.backfill_status().into()),
            batch_pill,
            cx,
        ),
        row(
            text("Độ trễ tải lịch sử", "Backfill Delay"),
            Some(
                text(
                    "Khoảng nghỉ giữa các trang để tránh giới hạn tốc độ của Meta",
                    "Pause between pages to avoid Meta rate limits",
                )
                .into(),
            ),
            delay_pill,
            cx,
        ),
        row(
            text("Kết nối", "Connection"),
            Some(engine.health_text().into()),
            check,
            cx,
        ),
        row(
            tr(Key::VideoStorageTitle),
            Some(engine.video_storage_text().into()),
            clear_video_btn,
            cx,
        ),
        row(
            tr(Key::DiagnosticsTitle),
            Some(engine.diagnostics_text().into()),
            diag_btn,
            cx,
        ),
    ];
    rows.extend(engine.error.map(|error| error_row(error, cx)));
    rows
}

impl SettingsView {
    fn account_card(&self, provider: ProviderId, cx: &mut Context<Self>) -> AnyElement {
        let session = self.workspace.read(cx).session(provider).clone();
        let state = session.read(cx);
        let rows = match &state.auth {
            AuthState::Loading => {
                let status = text("Đang kiểm tra phiên đăng nhập…", "Checking the session…");
                vec![row(tr(Key::Account), Some(status.into()), provider_logo(provider, px(28.)), cx)]
            }
            AuthState::NeedsAuth(prompt) => {
                let error = prompt.error_message.clone();
                let workspace = self.workspace.clone();
                let add = Button::new(("add-account", provider as usize))
                    .small()
                    .primary()
                    .label(text("Thêm tài khoản", "Add account"))
                    .on_click(move |_, _, cx| {
                        workspace.update(cx, |workspace, cx| workspace.open_overlay(Overlay::Connect(provider), cx));
                    });
                let status = text("Chưa kết nối", "Not connected");
                let mut rows = vec![row(tr(Key::Account), Some(status.into()), add, cx)];
                rows.extend(error.map(|error| error_row(error, cx)));
                rows
            }
            AuthState::Ready => {
                let profile = state.profile.clone();
                let name: SharedString = profile
                    .as_ref()
                    .map(|profile| profile.name.clone())
                    .or_else(|| state.account_id.clone())
                    .unwrap_or_else(|| provider.title().into())
                    .into();
                let chats = state.threads.len();
                let messages: usize = state.messages.values().map(Vec::len).sum();
                let loaded = text(
                    format!("đã tải {chats} đoạn chat, {messages} tin nhắn"),
                    format!("{chats} chats and {messages} messages loaded"),
                );
                let status = format!("{} · {loaded}", connection_text(state.connection));
                let avatar = Avatar::new(name.clone(), px(34.))
                    .url(profile.and_then(|profile| profile.avatar_url))
                    .fetcher(state.media_fetcher())
                    .provider_mark(provider);
                let mut rows = vec![row(name, Some(status.into()), avatar, cx)];
                match provider {
                    ProviderId::Messenger => {
                        rows.push(self.restore_row(cx));
                        rows.extend(engine_rows(&session, cx));
                    }
                    ProviderId::Zalo => rows.extend(phone_sync_rows(&session, cx)),
                    ProviderId::Instagram | ProviderId::Telegram | ProviderId::WhatsApp => {}
                }
                rows.push(sign_out_row(provider, session.clone(), cx));
                rows
            }
        };
        card(provider.title(), rows, cx)
    }

    fn restore_row(&self, cx: &App) -> AnyElement {
        let workspace = self.workspace.clone();
        let status = workspace.read(cx).messenger.read(cx).restore.status.clone();
        let button = Button::new("restore-history")
            .small()
            .primary()
            .label(tr(Key::RestoreEncryptedMessages))
            .on_click(move |_, _, cx| {
                workspace.update(cx, |workspace, cx| {
                    // The restore dialog works on the account that is in front.
                    workspace.active = ProviderId::Messenger;
                    workspace.open_overlay(Overlay::Restore, cx);
                });
            });
        row(text("Lịch sử mã hóa", "Encrypted history"), status.map(Into::into), button, cx)
    }

    pub(super) fn accounts(&mut self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let mut cards: Vec<_> = ProviderId::ALL.map(|provider| self.account_card(provider, cx)).into();

        let connected = !self.workspace.read(cx).connected(cx).is_empty();
        let workspace = self.workspace.clone();
        let sync = Button::new("sync-all")
            .small()
            .disabled(!connected)
            .label(text("Đồng bộ ngay", "Sync now"))
            .on_click(move |_, _, cx| workspace.update(cx, |workspace, cx| workspace.sync_all(cx)));
        let clear = Button::new("clear-cache").small().label(text("Xóa bộ nhớ đệm", "Clear cache")).on_click(
            cx.listener(|this, _, _, cx| {
                clear_media_cache(cx);
                this.cache_cleared = true;
                cx.notify();
            }),
        );
        let cleared = self.cache_cleared.then(|| {
            div().text_size(px(11.5)).text_color(palette(cx).success).child(text("Đã xóa", "Cleared"))
        });
        let cache_label = text("Ảnh và đa phương tiện trong bộ nhớ đệm", "Cached images and media");
        cards.push(card(
            text("Bảo trì", "Maintenance"),
            vec![
                row(text("Đồng bộ mọi tài khoản", "Sync all accounts"), None, sync, cx),
                row(cache_label, None, h_flex().gap(px(8.)).children(cleared).child(clear), cx),
            ],
            cx,
        ));
        cards
    }
}
