//! Left rail: inbox routes with unread badges, adding a platform, profile and collapse.
use std::time::Duration;

use gpui_kit::component::button::Button;
use gpui_kit::component::menu::{DropdownMenu, PopupMenuItem};
use gpui_kit::component::tooltip::Tooltip;
use gpui_kit::component::{h_flex, v_flex, Icon, IconName};
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use messenger_core::l10n::{Key, Language};
use messenger_core::model::{AuthState, ProviderId};
use messenger_store::{HeaderTabAlignment, NavigationPosition, NavigationTabStyle, Overlay, Route, Settings, Workspace};
use messenger_ui::{Avatar, Glyph, Palette, glyph, palette, provider_logo};

use crate::style::*;

const ITEM: f32 = 46.;
const PITCH: f32 = ITEM + 8.;
const RADIUS: f32 = 14.;
const PROFILE_TIMEOUT: Duration = Duration::from_secs(5);

struct ProviderPress {
    provider: ProviderId,
    start_index: usize,
    origin: f32,
    current: f32,
    horizontal: bool,
    pitch: f32,
    active: bool,
}

pub struct NavRail {
    workspace: Entity<Workspace>,
    /// Rows the selection travels between; `moves` restarts the animation.
    from: usize,
    to: usize,
    moves: usize,
    press: Option<ProviderPress>,
    press_timer: Option<Task<()>>,
    suppress_click: Option<ProviderId>,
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
            press: None,
            press_timer: None,
            suppress_click: None,
            profile_timer: None,
            profile_timed_out: false,
            _subscriptions: subscriptions,
        }
    }

    fn begin_press(&mut self, provider: ProviderId, position: Point<Pixels>, horizontal: bool, pitch: f32, cx: &mut Context<Self>) {
        self.finish_press();
        self.suppress_click = None;
        let connected = self.workspace.read(cx).connected(cx);
        if connected.len() < 2 { return; }
        let Some(start_index) = connected.iter().position(|item| *item == provider) else { return };
        let origin = f32::from(if horizontal { position.x } else { position.y });
        self.press = Some(ProviderPress { provider, start_index, origin, current: origin, horizontal, pitch, active: false });
        self.press_timer = Some(cx.spawn(async move |this, cx| {
            cx.background_executor().timer(Duration::from_millis(250)).await;
            this.update(cx, |this, cx| {
                if let Some(press) = this.press.as_mut() {
                    press.active = true;
                    this.suppress_click = Some(press.provider);
                    cx.notify();
                }
            }).ok();
        }));
    }

    fn move_press(&mut self, position: Point<Pixels>, cx: &mut Context<Self>) {
        let Some(press) = self.press.as_mut() else { return };
        press.current = f32::from(if press.horizontal { position.x } else { position.y });
        let delta = press.current - press.origin;
        if !press.active {
            if delta.abs() > 6. { self.finish_press(); }
            return;
        }
        let provider = press.provider;
        let start = press.start_index as isize;
        let pitch = press.pitch;
        let connected = self.workspace.read(cx).connected(cx);
        if connected.is_empty() { self.finish_press(); return; }
        let target = (start + (delta / pitch).round() as isize).clamp(0, connected.len() as isize - 1) as usize;
        if connected.iter().position(|item| *item == provider) != Some(target) {
            self.workspace.update(cx, |workspace, cx| workspace.move_connected_provider(provider, target, cx));
        }
        cx.notify();
    }

    fn finish_press(&mut self) {
        self.press_timer = None;
        self.press = None;
    }

    fn drag_offset(&self, provider: ProviderId, cx: &App) -> f32 {
        let Some(press) = self.press.as_ref().filter(|press| press.active && press.provider == provider) else { return 0. };
        let connected = self.workspace.read(cx).connected(cx);
        let Some(index) = connected.iter().position(|item| *item == provider) else { return 0. };
        let offset = press.current - press.origin - (index as f32 - press.start_index as f32) * press.pitch;
        offset.clamp(-(index as f32) * press.pitch, (connected.len() - 1 - index) as f32 * press.pitch)
    }

    fn dragging(&self, route: Route) -> bool {
        matches!(route, Route::Provider(provider) if self.press.as_ref().is_some_and(|press| press.active && press.provider == provider))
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
            .on_mouse_down(MouseButton::Left, cx.listener(move |this, event: &MouseDownEvent, _, cx| {
                if let Route::Provider(provider) = route {
                    this.begin_press(provider, event.position, false, PITCH, cx);
                } else { this.suppress_click = None; }
            }))
            .on_click(cx.listener(move |this, _, _, cx| {
                if matches!(route, Route::Provider(provider) if this.suppress_click == Some(provider)) {
                    this.suppress_click = None;
                    return;
                }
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

        let offset = match route { Route::Provider(provider) => self.drag_offset(provider, cx), Route::Unified => 0. };
        div().relative().w_full().top(px(offset))
            .when(self.dragging(route), |el| el.rounded(px(8.)).bg(if selected {
                match route {
                    Route::Unified => provider_tint(ProviderId::Messenger),
                    Route::Provider(provider) => provider_tint(provider),
                }
            } else if p.is_dark { rgb(0x303030).into() } else { rgb(0xffffff).into() }).shadow_md())
            .child(item).when(count > 0, |el| el.child(badge(count)))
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

    fn footer(&mut self, expanded: bool, header: bool, p: &Palette, lang: Language, cx: &mut Context<Self>) -> Div {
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
        let footer = footer.flex_none().when(!header, |el| el.w_full());
        if loading && !self.profile_timed_out {
            return footer
                .child(bone(34., 34.).rounded_full())
                .when(expanded, |el| el.child(v_flex().flex_1().gap(px(5.)).child(bone(82., 11.)).child(bone(58., 9.))))
                .when(!header, |el| el.child(toggle));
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
            .dropdown_menu_with_anchor(if header { Anchor::TopRight } else { Anchor::BottomLeft }, move |menu, _, _| {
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
            .when(!header, |el| el.child(toggle))
    }

    fn header_tab(&self, route: Route, names: bool, width: f32, p: &Palette, lang: Language, cx: &mut Context<Self>) -> AnyElement {
        let workspace = self.workspace.read(cx);
        let selected = workspace.route == route;
        let (id, title, count, icon) = match route {
            Route::Unified => (
                "header-unified".to_string(),
                lang.pick("Tất cả hộp thư", "All inbox"),
                workspace.unread_total(cx),
                glyph(Glyph::InboxIn, px(18.)).text_color(if selected { white() } else { p.text }).into_any_element(),
            ),
            Route::Provider(provider) => (
                format!("header-{provider}"),
                provider.title(),
                workspace.session(provider).read(cx).unread_total,
                provider_logo(provider, px(22.)),
            ),
        };
        let label: SharedString = if count > 0 {
            format!("{title}, {count} {}", lang.pick("chưa đọc", "unread")).into()
        } else { title.into() };
        let item = h_flex()
            .id(ElementId::Name(id.into()))
            .flex_none()
            .w(px(width))
            .h(px(28.))
            .when(names, |el| el.px(px(8.)).gap(px(5.)))
            .when(!names, |el| el.justify_center())
            .rounded(px(8.))
            .border_1()
            .border_color(transparent_black())
            .focus_visible(|style| style.border_color(p.accent))
            .when(!selected, |el| el.hover(|style| style.bg(p.text.opacity(if p.is_dark { 0.10 } else { 0.07 }))))
            .bg(if selected { transparent_black() } else { p.text.opacity(0.045) })
            .text_color(if selected { white() } else { p.text.opacity(0.72) })
            .role(Role::Button)
            .aria_label(label)
            .aria_selected(selected)
            .tab_index(0)
            .tooltip(move |window, cx| Tooltip::new(title).build(window, cx))
            .on_mouse_down(MouseButton::Left, cx.listener(move |this, event: &MouseDownEvent, _, cx| {
                if let Route::Provider(provider) = route {
                    this.begin_press(provider, event.position, true, width + 4., cx);
                } else { this.suppress_click = None; }
            }))
            .on_click(cx.listener(move |this, _, _, cx| {
                if matches!(route, Route::Provider(provider) if this.suppress_click == Some(provider)) {
                    this.suppress_click = None;
                    return;
                }
                this.workspace.update(cx, |workspace, cx| workspace.navigate(route, cx));
            }))
            .child(
                div().relative().flex_none().size(px(22.)).flex().items_center().justify_center()
                    .child(icon)
                    .when(!names && count > 0, |el| el.child(
                        div().absolute().top(px(-2.)).right(px(-3.)).size(px(8.))
                            .rounded_full().bg(rgb(0xff3b30)).border_1().border_color(rgb(0x77201c))
                    ))
            )
            .when(names, |el| el
                .child(div().flex_1().min_w_0().truncate().text_size(px(13.)).child(title))
                .child(div().flex_none().size(px(25.)).flex().items_center().justify_center()
                    .when(count > 0, |el| {
                        let (label, size) = badge_text(count);
                        el.child(div().size(px(size)).rounded_full().bg(rgb(0xff3b30))
                            .flex().items_center().justify_center().text_color(white())
                            .text_size(px(9.)).font_weight(FontWeight::BOLD).child(label))
                    })
                )
            )
            ;
        let offset = match route { Route::Provider(provider) => self.drag_offset(provider, cx), Route::Unified => 0. };
        div().relative().flex_none().left(px(offset))
            .when(self.dragging(route), |el| el.rounded(px(8.)).bg(if selected {
                let tint = match route {
                    Route::Unified => provider_tint(ProviderId::Messenger),
                    Route::Provider(provider) => provider_tint(provider),
                };
                let base = if p.is_dark { rgb(0x1f1f1f) } else { rgb(0xffffff) };
                mix(tint, base.into(), 0.27)
            } else if p.is_dark { rgb(0x303030).into() } else { rgb(0xffffff).into() }).shadow_md())
            .child(item).into_any_element()
    }

    fn header(&mut self, p: &Palette, lang: Language, window: &Window, cx: &mut Context<Self>) -> Div {
        let workspace = self.workspace.read(cx);
        let mut routes = vec![Route::Unified];
        routes.extend(workspace.connected(cx).into_iter().map(Route::Provider));
        let names = Settings::get(cx).navigation_tab_style == NavigationTabStyle::IconAndName;
        let style = window.text_style();
        let text_width = routes.iter().map(|route| {
            let title = match route {
                Route::Unified => lang.pick("Tất cả hộp thư", "All inbox"),
                Route::Provider(provider) => provider.title(),
            };
            let run = TextRun { len: title.len(), font: style.font(), color: transparent_black(),
                background_color: None, underline: None, strikethrough: None };
            f32::from(window.text_system().shape_line(title.into(), px(13.), &[run], None).width)
        }).fold(0_f32, f32::max);
        let width = if names { text_width.ceil() + 22. + 10. + 16. + 25. } else { 28. };
        let index = routes.iter().position(|route| *route == workspace.route).unwrap_or(0);
        let tint = match workspace.route {
            Route::Unified => provider_tint(ProviderId::Messenger),
            Route::Provider(provider) => provider_tint(provider),
        };
        if index != self.to {
            self.from = self.to.min(routes.len() - 1);
            self.to = index;
            self.moves += 1;
        }
        let (from, to) = (self.from as f32, self.to as f32);
        let base = if p.is_dark { rgb(0x1f1f1f) } else { rgb(0xffffff) };
        let fill = mix(tint, base.into(), 0.27);
        let selection = div().absolute().top_0().rounded(px(8.)).bg(fill).with_animation(
            ("header-selection", self.moves),
            Animation::new(Duration::from_millis(340)).with_easing(ease_in_out),
            move |el, t| {
                let stretch = if from == to { 0. } else { (t * std::f32::consts::PI).sin() * 12. };
                let left = (from + (to - from) * t) * (width + 4.) - stretch / 2.;
                el.left(px(left)).w(px(width + stretch)).h(px(28.))
            },
        );
        let tabs: Vec<_> = routes.iter().map(|&route| self.header_tab(route, names, width, p, lang, cx)).collect();
        let total_width = routes.len() as f32 * width + routes.len().saturating_sub(1) as f32 * 4.;
        let tab_strip = div().relative().flex_none().w(px(total_width)).h(px(28.))
            .child(selection).child(h_flex().relative().gap(px(4.)).children(tabs));
        let workspace = self.workspace.clone();
        let settings = round_button(
            "header-settings", lang.pick("Cài đặt", "Settings"), Icon::new(IconName::Settings).size(px(16.)),
            28., (button_fill(p), p.text_muted), p, cx,
        ).on_click(move |_, _, cx| {
            workspace.update(cx, |workspace, cx| workspace.open_overlay(Overlay::Settings, cx));
        });
        let tab_area = if Settings::get(cx).header_tab_alignment == HeaderTabAlignment::Center {
            div().flex_1().min_w_0().flex().justify_center()
                .child(div().id("header-navigation-tabs").w(px(total_width)).min_w_0()
                    .overflow_x_scroll().child(tab_strip)).into_any_element()
        } else {
            div().id("header-navigation-tabs").flex_1().min_w_0()
                .overflow_x_scroll().child(tab_strip).into_any_element()
        };
        h_flex()
            .w_full()
            .min_w_0()
            .gap(px(6.))
            .px(px(8.))
            .items_center()
            .child(tab_area)
            .children(self.add_platform(p, lang, cx))
            .child(settings)
            .child(self.footer(false, true, p, lang, cx))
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
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        let lang = lang(cx);
        let content = if Settings::get(cx).navigation_position == NavigationPosition::Header {
            self.header(&p, lang, window, cx).into_any_element()
        } else {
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
                .child(self.footer(expanded, false, &p, lang, cx))
                .into_any_element()
        };
        div().size_full()
            .on_mouse_move(cx.listener(|this, event: &MouseMoveEvent, _, cx| this.move_press(event.position, cx)))
            .on_mouse_up(MouseButton::Left, cx.listener(|this, _, _, cx| {
                this.finish_press();
                cx.notify();
            }))
            .on_mouse_up_out(MouseButton::Left, cx.listener(|this, _, _, cx| {
                this.finish_press();
                cx.notify();
            }))
            .child(content)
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
