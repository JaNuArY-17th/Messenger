//! Header of the inbox pane: title, folder menu, sync, new chat, search and filters.
use std::time::Duration;

use gpui_kit::component::button::Button;
use gpui_kit::component::menu::{DropdownMenu, PopupMenuItem};
use gpui_kit::component::{Disableable, h_flex, v_flex};
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use messenger_core::l10n::{Key, Language, filter_unread, folder_title};
use messenger_core::model::ProviderId;
use messenger_store::{ConnectionState, Overlay, Route};
use messenger_ui::{Glyph, Palette, glyph};

use crate::inbox_pane::{InboxEvent, InboxPane};
use crate::rows::folders;
use crate::style::*;

const BUTTON_SIZE: f32 = 34.;

impl InboxPane {
    pub(crate) fn render_header(&self, p: &Palette, window: &Window, cx: &mut Context<Self>) -> Div {
        let lang = lang(cx);
        let workspace = self.workspace.read(cx);
        let has_open_chat = {
            let session = workspace.active_session().read(cx);
            session.selected_thread_id.is_some() || session.header.is_some()
        };
        let title = match workspace.route {
            Route::Unified => div()
                .truncate()
                .text_size(px(20.))
                .font_weight(FontWeight::BOLD)
                .child(lang.pick("Tất cả hộp thư", "All inbox"))
                .into_any_element(),
            Route::Provider(provider) => self.render_folder_menu(provider, p, lang, cx),
        };

        v_flex()
            .flex_none()
            .px(px(14.))
            .pt(px(8.))
            .pb(px(6.))
            .gap(px(10.))
            .text_color(p.text)
            .child(
                h_flex()
                    .h(px(BUTTON_SIZE))
                    .gap(px(8.))
                    .child(div().flex_1().min_w_0().child(title))
                    .child(
                        h_flex()
                            .flex_none()
                            .gap(px(6.))
                            .child(self.render_sync(p, lang, cx))
                            .child(self.render_new_chat(p, lang, cx))
                            .when(has_open_chat, |el| {
                                el.child(
                                    round_button(
                                        "inbox-collapse",
                                        lang.pick("Ẩn danh sách chat", "Hide chat list"),
                                        glyph(Glyph::PanelLeftClose, px(15.)),
                                        BUTTON_SIZE,
                                        (button_fill(p), p.text),
                                        p,
                                        cx,
                                    )
                                    .on_click(cx.listener(|_, _, _, cx| cx.emit(InboxEvent::Collapse))),
                                )
                            }),
                    ),
            )
            .map(|el| {
                if self.is_selecting() {
                    el.child(self.render_selection_bar(p, lang, cx))
                } else {
                    el.child(self.render_search(p, lang, window, cx)).child(self.render_filters(p, lang, cx))
                }
            })
    }

    fn render_folder_menu(&self, provider: ProviderId, p: &Palette, lang: Language, cx: &App) -> AnyElement {
        let session = self.workspace.read(cx).session(provider).clone();
        let (current, options) = {
            let session = session.read(cx);
            (session.selected_folder, folders(session.capabilities))
        };
        let title = folder_title(current, lang);
        let label = div().truncate().text_size(px(20.)).font_weight(FontWeight::BOLD).child(title);
        if options.len() < 2 {
            return label.into_any_element();
        }
        fill_button("inbox-folder", transparent_black(), p.text, p, cx)
            .rounded(px(8.))
            .h(px(30.))
            .px(px(6.))
            // Keeps the text on the same left edge as the search field.
            .ml(px(-6.))
            .accessibility_label(format!("{}: {title}", lang.pick("Thư mục", "Folder")))
            .child(
                h_flex()
                    .gap(px(5.))
                    .child(label)
                    .child(glyph(Glyph::AltArrowDown, px(12.)).text_color(p.text_muted)),
            )
            .dropdown_menu(move |menu, _, _| {
                options.iter().fold(menu.min_w(px(180.)), |menu, folder| {
                    let (session, folder) = (session.clone(), *folder);
                    menu.item(
                        PopupMenuItem::new(folder_title(folder, lang)).checked(folder == current).on_click(
                            move |_, _, cx| session.update(cx, |session, cx| session.switch_folder(folder, cx)),
                        ),
                    )
                })
            })
            .into_any_element()
    }

    fn render_sync(&self, p: &Palette, lang: Language, cx: &mut Context<Self>) -> impl IntoElement {
        let workspace = self.workspace.read(cx);
        let state = match workspace.route {
            Route::Unified => workspace.connection(cx),
            Route::Provider(provider) => workspace.session(provider).read(cx).connection,
        };
        let label = match state {
            ConnectionState::Online => lang.pick("Đồng bộ tin nhắn", "Synchronize messages").to_owned(),
            ConnectionState::Failed | ConnectionState::Offline => {
                format!("{} — {}", status_text(state, lang), lang.pick("Nhấn để thử lại", "Click to retry"))
            }
            ConnectionState::Expired => {
                format!("{} — {}", status_text(state, lang), lang.pick("Nhấn để đăng nhập lại", "Click to sign in again"))
            }
            _ => status_text(state, lang).to_owned(),
        };
        let flag = status_color(state, p);
        let color = flag.unwrap_or(p.text);
        let fill = flag.map_or(button_fill(p), |flag| flag.opacity(if p.is_dark { 0.22 } else { 0.14 }));
        let icon = match state {
            ConnectionState::Expired | ConnectionState::Offline => Glyph::DangerTriangle,
            _ => Glyph::Refresh,
        };
        let icon = glyph(icon, px(15.)).text_color(color);
        let is_busy = matches!(state, ConnectionState::Syncing | ConnectionState::Reconnecting);
        let icon = if is_busy && !cx.reduce_motion() {
            icon.with_animation("inbox-sync-spin", Animation::new(Duration::from_millis(1100)).repeat(), |icon, t| {
                icon.with_transformation(Transformation::rotate(percentage(t)))
            })
            .into_any_element()
        } else {
            icon.into_any_element()
        };
        div()
            .relative()
            .child(
                round_button("inbox-sync", label, icon, BUTTON_SIZE, (fill, color), p, cx)
                    .on_click(cx.listener(|this, _, _, cx| this.sync(cx))),
            )
            .when_some(flag, |el, flag| {
                el.child(div().absolute().top(px(2.)).right(px(2.)).size(px(8.)).rounded_full().bg(flag))
            })
    }

    /// Syncs the shown accounts, or opens sign-in when one of them expired.
    pub(crate) fn sync(&mut self, cx: &mut Context<Self>) {
        self.workspace.update(cx, |workspace, cx| {
            let shown = match workspace.route {
                Route::Unified => workspace.connected(cx),
                Route::Provider(provider) => vec![provider],
            };
            let expired = shown
                .into_iter()
                .find(|provider| workspace.session(*provider).read(cx).connection == ConnectionState::Expired);
            match (expired, workspace.route) {
                (Some(provider), _) => workspace.open_overlay(Overlay::Connect(provider), cx),
                (None, Route::Unified) => workspace.sync_all(cx),
                (None, Route::Provider(provider)) => {
                    workspace.session(provider).clone().update(cx, |session, cx| session.force_sync(cx));
                }
            }
        });
    }

    fn render_new_chat(&self, p: &Palette, lang: Language, cx: &mut Context<Self>) -> AnyElement {
        let workspace = self.workspace.read(cx);
        let providers = match workspace.route {
            Route::Unified => workspace.connected(cx),
            Route::Provider(provider) => vec![provider],
        };
        let button: Button = round_button(
            "inbox-new-chat",
            Key::NewChat.text(lang),
            glyph(Glyph::PenNewSquare, px(15.)),
            BUTTON_SIZE,
            (button_fill(p), p.text),
            p,
            cx,
        );
        let handle = self.workspace.clone();
        let open = move |provider: ProviderId, cx: &mut App| {
            handle.update(cx, |workspace, cx| {
                // The dialog searches people of the active account.
                workspace.active = provider;
                workspace.open_overlay(Overlay::NewChat, cx);
            });
        };
        match providers[..] {
            [] => button.disabled(true).into_any_element(),
            [provider] => button.on_click(move |_, _, cx| open(provider, cx)).into_any_element(),
            _ => button
                .dropdown_menu_with_anchor(Anchor::TopRight, move |menu, _, _| {
                    providers.iter().fold(menu, |menu, provider| {
                        let (open, provider) = (open.clone(), *provider);
                        menu.item(PopupMenuItem::new(provider.title()).on_click(move |_, _, cx| open(provider, cx)))
                    })
                })
                .into_any_element(),
        }
    }

    fn render_search(&self, p: &Palette, lang: Language, window: &Window, cx: &mut Context<Self>) -> Div {
        let label = lang.pick("Tìm hội thoại", "Search conversations");
        let trailing = if self.search.read(cx).value().is_empty() {
            let tooltip = lang.pick("Chuyển nhanh (Ctrl+K)", "Quick switcher (Ctrl+K)");
            fill_button("inbox-quick-switch", p.text.opacity(0.07), p.text_muted, p, cx)
                .rounded(px(6.))
                .h(px(18.))
                .px(px(6.))
                .tooltip(tooltip)
                .accessibility_label(tooltip)
                .child(div().text_size(px(10.5)).font_weight(FontWeight::SEMIBOLD).child("Ctrl K"))
                .on_click(cx.listener(|this, _, _, cx| {
                    this.workspace.update(cx, |workspace, cx| workspace.open_overlay(Overlay::QuickSwitcher, cx));
                }))
        } else {
            round_button(
                "inbox-search-clear",
                lang.pick("Xóa tìm kiếm", "Clear search"),
                glyph(Glyph::CloseCircle, px(13.)),
                20.,
                (transparent_black(), p.text_muted),
                p,
                cx,
            )
            .on_click(cx.listener(|this, _, window, cx| this.clear_search(window, cx)))
        };
        search_field("inbox-search", &self.search, label, trailing, p, window, cx)
    }

    fn render_filters(&self, p: &Palette, lang: Language, cx: &mut Context<Self>) -> Div {
        let workspace = self.workspace.read(cx);
        let (unread_only, unread) = match workspace.route {
            Route::Unified => (workspace.unified_unread_only, workspace.unread_total(cx)),
            Route::Provider(provider) => {
                let session = workspace.session(provider).read(cx);
                (session.unread_only, session.unread_total)
            }
        };
        h_flex()
            .gap(px(7.))
            .child(
                pill("inbox-filter-all", Key::FilterAll.text(lang), !unread_only, p, cx)
                    .on_click(cx.listener(|this, _, _, cx| this.set_unread_only(false, cx))),
            )
            .child(
                pill("inbox-filter-unread", filter_unread(unread as i64, lang), unread_only, p, cx)
                    .on_click(cx.listener(|this, _, _, cx| this.set_unread_only(true, cx))),
            )
    }

    fn render_selection_bar(&self, p: &Palette, lang: Language, cx: &mut Context<Self>) -> Div {
        let count = self.selected_count();
        h_flex()
            .h(px(32.))
            .gap(px(6.))
            .child(
                div()
                    .flex_1()
                    .text_size(px(12.))
                    .font_weight(FontWeight::SEMIBOLD)
                    .child(format!("{} {count}", lang.pick("Đã chọn", "Selected"))),
            )
            .child(
                pill("inbox-select-pin", lang.pick("Ghim", "Pin"), false, p, cx)
                    .disabled(count == 0)
                    .on_click(cx.listener(|this, _, _, cx| this.pin_selected(true, cx))),
            )
            .child(
                pill("inbox-select-unpin", lang.pick("Bỏ ghim", "Unpin"), false, p, cx)
                    .disabled(count == 0)
                    .on_click(cx.listener(|this, _, _, cx| this.pin_selected(false, cx))),
            )
            .child(
                pill("inbox-select-cancel", Key::Cancel.text(lang), false, p, cx)
                    .on_click(cx.listener(|this, _, _, cx| this.finish_selection(cx))),
            )
    }
}
