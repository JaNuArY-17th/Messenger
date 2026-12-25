//! Left rail: inbox routes with unread badges, adding a platform, profile and collapse.
use std::time::Duration;

use gpui_kit::component::button::Button;
use gpui_kit::component::menu::{DropdownMenu, PopupMenuItem};
use gpui_kit::component::tooltip::Tooltip;
use gpui_kit::component::{h_flex, v_flex};
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use messenger_core::l10n::{Key, Language};
use messenger_core::model::{AuthState, ProviderId};
use messenger_store::{Overlay, Route, Settings, Workspace};
use messenger_ui::{Avatar, Glyph, Palette, glyph, palette, provider_logo};

use crate::style::*;

const ITEM: f32 = 46.;
const PITCH: f32 = ITEM + 8.;
const RADIUS: f32 = 14.;
const PROFILE_TIMEOUT: Duration = Duration::from_secs(5);

pub struct NavRail {
    workspace: Entity<Workspace>,
    /// Rows the selection travels between; `moves` restarts the animation.
    from: usize,
    to: usize,
    moves: usize,
    /// Runs while the profile skeleton is shown.
    profile_timer: Option<Task<()>>,
    profile_timed_out: bool,
    _subscriptions: [Subscription; 2],
}

impl NavRail {
    pub fn new(workspace: Entity<Workspace>, _window: &mut Window, cx: &mut Context<Self>) -> Self {
        let subscriptions =
            [cx.observe(&workspace, |_, _, cx| cx.notify()), cx.observe_global::<Settings>(|_, cx| cx.notify())];
        Self {
            workspace,
            from: 0,
            to: 0,
            moves: 0,
            profile_timer: None,
            profile_timed_out: false,
            _subscriptions: subscriptions,
        }
    }

    fn route_item(&self, route: Route, expanded: bool, p: &Palette, lang: Language, cx: &mut Context<Self>) -> Div {
        let workspace = self.workspace.read(cx);
        let selected = workspace.route == route;
        let (id, title, count): (SharedString, SharedString, usize) = match route {
            Route::Unified => {
                let title = lang.pick("Tất cả hộp thư", "All inbox");
                ("rail-unified".into(), title.into(), workspace.unread_total(cx))
            }
            Route::Provider(provider) => {
                let count = workspace.session(provider).read(cx).unread_total;
                (format!("rail-{provider}").into(), provider.title().into(), count)
            }
        };
        let color = if selected { white() } else { p.text.opacity(0.72) };
        let icon = match route {
            Route::Unified => glyph(Glyph::InboxIn, px(20.)).text_color(color).into_any_element(),
            Route::Provider(ProviderId::Messenger) => provider_logo(ProviderId::Messenger, px(23.)),
            Route::Provider(provider) => provider_logo(provider, px(28.)),
        };
        let label: SharedString = if count > 0 {
            format!("{title}, {count} {}", lang.pick("chưa đọc", "unread")).into()
        } else {
            title.clone()
        };
        let tooltip = title.clone();

        let item = h_flex()
            .id(ElementId::Name(id))
            .role(Role::Button)
            .aria_label(label)
            .aria_selected(selected)
            .tab_index(0)
            .h(px(ITEM))
            .w_full()
            .gap(px(12.))
            .rounded(px(RADIUS))
            .border_1()
            .border_color(transparent_black())
            .focus_visible(|s| s.border_color(p.accent))
            .map(|el| if expanded { el.px(px(8.)) } else { el.justify_center() })
            .when(!selected, |el| el.hover(|s| s.bg(p.text.opacity(if p.is_dark { 0.10 } else { 0.07 }))))
            .tooltip(move |window, cx| Tooltip::new(tooltip.clone()).build(window, cx))
            .on_click(cx.listener(move |this, _, _, cx| {
                this.workspace.update(cx, |workspace, cx| workspace.navigate(route, cx));
            }))
            .child(div().flex_none().size(px(28.)).flex().items_center().justify_center().child(icon))
            .when(expanded, |el| {
                el.child(
                    div()
                        .min_w_0()
                        .truncate()
                        .text_size(px(14.))
                        .font_weight(if selected { FontWeight::SEMIBOLD } else { FontWeight::MEDIUM })
                        .text_color(color)
                        .child(title),
                )
            });

        div().relative().w_full().child(item).when(count > 0, |el| el.child(badge(count)))
    }

    fn routes(&mut self, expanded: bool, p: &Palette, lang: Language, cx: &mut Context<Self>) -> Div {
        let workspace = self.workspace.read(cx);
        let mut routes = vec![Route::Unified];
        routes.extend(workspace.connected(cx).into_iter().map(Route::Provider));
        let index = routes.iter().position(|route| *route == workspace.route).unwrap_or(0);
        let tint = match workspace.route {
            Route::Unified => provider_tint(ProviderId::Messenger),
            Route::Provider(provider) => provider_tint(provider),
        };
        let base = if p.is_dark { rgb(0x1f1f1f) } else { rgb(0xffffff) };
        let fill = mix(tint, base.into(), 0.27);
        if index != self.to {
            self.from = self.to.min(routes.len() - 1);
            self.to = index;
            self.moves += 1;
        }
        let (from, to) = (self.from as f32, self.to as f32);

        let idle = (0..routes.len()).map(|ix| {
            let slot = div().absolute().left_0().right_0().top(px(ix as f32 * PITCH)).h(px(ITEM));
            slot.rounded(px(RADIUS)).bg(p.text.opacity(0.045))
        });
        let selection = div().absolute().left_0().right_0().rounded(px(RADIUS)).bg(fill).with_animation(
            ("rail-selection", self.moves),
            Animation::new(Duration::from_millis(340)).with_easing(ease_in_out),
            move |el, t| {
                // Stretches while travelling.
                let stretch = if from == to { 0. } else { (t * std::f32::consts::PI).sin() * 18. };
                let top = (from + (to - from) * t) * PITCH - stretch / 2.;
                el.top(px(top)).h(px(ITEM + stretch))
            },
        );
        let items: Vec<_> = routes.into_iter().map(|route| self.route_item(route, expanded, p, lang, cx)).collect();
        div()
            .relative()
            .w_full()
            .flex_none()
            .children(idle)
            .child(selection)
            .child(v_flex().relative().gap(px(PITCH - ITEM)).children(items))
    }

    fn add_platform(&self, p: &Palette, lang: Language, cx: &mut Context<Self>) -> Option<AnyElement> {
        let connected = self.workspace.read(cx).connected(cx);
        let missing: Vec<ProviderId> =
            ProviderId::ALL.into_iter().filter(|provider| !connected.contains(provider)).collect();
        if missing.is_empty() {
            return None;
        }
        let button: Button = round_button(
            "rail-add-platform",
            lang.pick("Thêm nền tảng", "Add platform"),
            glyph(Glyph::AddCircle, px(18.)),
            36.,
            (button_fill(p), p.text.opacity(0.72)),
            p,
            cx,
        );
        let handle = self.workspace.clone();
        let connect = move |provider: ProviderId, cx: &mut App| {
            handle.update(cx, |workspace, cx| workspace.open_overlay(Overlay::Connect(provider), cx));
        };
        Some(match missing[..] {
            [provider] => button.on_click(move |_, _, cx| connect(provider, cx)).into_any_element(),
            _ => button
                .dropdown_menu_with_anchor(Anchor::TopLeft, move |menu, _, _| {
                    missing.iter().fold(menu, |menu, provider| {
                        let (connect, provider) = (connect.clone(), *provider);
                        let item = PopupMenuItem::new(provider.title());
                        menu.item(item.on_click(move |_, _, cx| connect(provider, cx)))
                    })
                })
                .into_any_element(),
        })
    }

    fn footer(&mut self, expanded: bool, p: &Palette, lang: Language, cx: &mut Context<Self>) -> Div {
        let session = self.workspace.read(cx).active_session().read(cx);
        let profile = session.profile.clone();
        let fetcher = session.media_fetcher();
        let loading = profile.is_none() && session.auth == AuthState::Ready;
        if !loading {
            self.profile_timer = None;
            self.profile_timed_out = false;
        } else if self.profile_timer.is_none() {
            self.profile_timer = Some(cx.spawn(async move |this, cx| {
                cx.background_executor().timer(PROFILE_TIMEOUT).await;
                this.update(cx, |this, cx| {
                    this.profile_timed_out = true;
                    cx.notify();
                })
                .ok();
            }));
        }

        let toggle_label = if expanded {
            lang.pick("Thu gọn thanh điều hướng", "Collapse navigation")
        } else {
            lang.pick("Mở rộng thanh điều hướng", "Expand navigation")
        };
        let toggle_icon = if expanded { Glyph::PanelLeftClose } else { Glyph::PanelLeftOpen };
        let colors = (button_fill(p), p.text_muted);
        let toggle = round_button("rail-toggle", toggle_label, glyph(toggle_icon, px(14.)), 36., colors, p, cx)
            .on_click(move |_, window, cx| {
                Settings::update(cx, |settings| settings.nav_rail_expanded = !expanded);
                // The shell sets the rail's width from the setting.
                window.refresh();
            });

        let footer = if expanded { h_flex().px(px(4.)).gap(px(10.)) } else { v_flex().items_center().gap(px(12.)) };
        let footer = footer.w_full().flex_none();
        if loading && !self.profile_timed_out {
            return footer
                .child(bone(34., 34.).rounded_full())
                .when(expanded, |el| el.child(v_flex().flex_1().gap(px(5.)).child(bone(82., 11.)).child(bone(58., 9.))))
                .child(toggle);
        }

        let filled = |value: &Option<String>| value.clone().filter(|value| !value.is_empty());
        let name: SharedString = profile
            .as_ref()
            .map(|profile| profile.name.clone())
            .filter(|name| !name.is_empty())
            .unwrap_or_else(|| "Messenger".into())
            .into();
        let secondary = profile.as_ref().and_then(|profile| filled(&profile.nickname).or(filled(&profile.username)));
        let picture = match profile.filter(|profile| !profile.name.is_empty() || profile.avatar_url.is_some()) {
            Some(profile) => {
                Avatar::new(name.clone(), px(34.)).url(filled(&profile.avatar_url)).fetcher(fetcher).into_any_element()
            }
            None => glyph(Glyph::UserCircle, px(34.)).text_color(p.text_muted).into_any_element(),
        };
        let account = lang.pick("Menu tài khoản", "Account menu");
        let workspace = self.workspace.clone();
        let title = name.clone();
        let menu = fill_button("rail-account", transparent_black(), p.text, p, cx)
            .rounded(px(17.))
            .size(px(34.))
            .p_0()
            .tooltip(account)
            .accessibility_label(account)
            .child(picture)
            .dropdown_menu_with_anchor(Anchor::BottomLeft, move |menu, _, _| {
                let (settings, sign_out) = (workspace.clone(), workspace.clone());
                menu.item(PopupMenuItem::label(title.clone()))
                    .item(PopupMenuItem::new(Key::Settings.text(lang)).on_click(move |_, _, cx| {
                        settings.update(cx, |workspace, cx| workspace.open_overlay(Overlay::Settings, cx));
                    }))
                    .separator()
                    .item(PopupMenuItem::new(Key::SignOut.text(lang)).on_click(move |_, _, cx| {
                        let session = sign_out.read(cx).active_session().clone();
                        session.update(cx, |session, cx| session.sign_out(cx));
                    }))
            });

        footer
            .child(div().flex_none().child(menu))
            .when(expanded, |el| {
                el.child(
                    v_flex()
                        .flex_1()
                        .min_w_0()
                        .gap(px(2.))
                        .child(div().truncate().text_size(px(12.5)).font_weight(FontWeight::SEMIBOLD).child(name))
                        .when_some(secondary, |el, line| {
                            el.child(div().truncate().text_size(px(11.)).text_color(p.text_muted).child(line))
                        }),
                )
            })
            .child(toggle)
    }
}

fn badge(count: usize) -> Div {
    let (label, size) = badge_text(count);
    div()
        .absolute()
        .top(px(-5.))
        .right(px(-2.))
        .size(px(size))
        .rounded_full()
        .flex()
        .items_center()
        .justify_center()
        .bg(rgb(0xff3b30))
        .text_color(white())
        .text_size(px(9.))
        .font_weight(FontWeight::BOLD)
        .child(label)
}

/// Text and diameter of an unread badge.
fn badge_text(count: usize) -> (SharedString, f32) {
    match count {
        0..=9 => (count.to_string().into(), 18.),
        10..=99 => (count.to_string().into(), 21.),
        _ => ("99+".into(), 25.),
    }
}

impl Render for NavRail {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        let lang = lang(cx);
        let expanded = Settings::get(cx).nav_rail_expanded;
        v_flex()
            .size_full()
            .items_center()
            .gap(px(8.))
            .px(px(if expanded { 4. } else { 2. }))
            .py(px(10.))
            .text_color(p.text)
            .child(self.routes(expanded, &p, lang, cx))
            .children(self.add_platform(&p, lang, cx))
            .child(div().flex_1().min_h(px(12.)))
            .child(self.footer(expanded, &p, lang, cx))
    }
}

#[cfg(test)]
mod tests {
    use super::badge_text;

    #[test]
    fn badges_cap_at_99() {
        assert_eq!(badge_text(7), ("7".into(), 18.));
        assert_eq!(badge_text(99), ("99".into(), 21.));
        assert_eq!(badge_text(100), ("99+".into(), 25.));
    }
}
