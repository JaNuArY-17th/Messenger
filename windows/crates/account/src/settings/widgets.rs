//! Cards, rows and segmented pills of the settings screen.
use gpui_kit::component::button::{Button, ButtonVariants as _};
use gpui_kit::component::{Selectable as _, Sizable as _, h_flex, v_flex};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_ui::palette;

/// A titled group of rows with a divider between each two.
pub(super) fn card(title: impl Into<SharedString>, rows: Vec<AnyElement>, cx: &App) -> AnyElement {
    let colors = palette(cx);
    let rows = rows.into_iter().enumerate().map(|(index, row)| {
        div().when(index > 0, |line| line.border_t_1().border_color(colors.text.opacity(0.07))).child(row)
    });
    v_flex()
        .flex_none()
        .gap(px(8.))
        .child(
            div()
                .px(px(4.))
                .text_size(px(12.5))
                .font_weight(FontWeight::SEMIBOLD)
                .text_color(colors.text_muted)
                .child(title.into()),
        )
        .child(v_flex().rounded(px(14.)).bg(colors.text.opacity(0.04)).children(rows))
        .into_any_element()
}

/// Title and explanation on the left, the control on the right.
pub(super) fn row(
    title: impl Into<SharedString>,
    subtitle: Option<SharedString>,
    control: impl IntoElement,
    cx: &App,
) -> AnyElement {
    let colors = palette(cx);
    h_flex()
        .gap(px(14.))
        .px(px(14.))
        .py(px(11.))
        .child(
            v_flex()
                .flex_1()
                .min_w_0()
                .gap(px(2.))
                .child(div().font_weight(FontWeight::MEDIUM).child(title.into()))
                .children(subtitle.map(|line| div().text_size(px(11.5)).text_color(colors.text_muted).child(line))),
        )
        .child(div().flex_none().child(control))
        .into_any_element()
}

/// A full-width line of error text inside a card.
pub(super) fn error_row(message: impl Into<SharedString>, cx: &App) -> AnyElement {
    div()
        .px(px(14.))
        .py(px(8.))
        .text_size(px(11.5))
        .text_color(palette(cx).danger)
        .child(message.into())
        .into_any_element()
}

/// One choice out of a few; `pick` runs with the clicked value.
pub(super) fn segments<T: Copy + PartialEq + 'static>(
    id: &'static str,
    options: &[(T, &'static str)],
    selected: T,
    pick: impl Fn(T, &mut App) + Clone + 'static,
    cx: &App,
) -> Div {
    h_flex().gap(px(4.)).p(px(3.)).rounded(px(10.)).bg(palette(cx).text.opacity(0.06)).children(
        options.iter().enumerate().map(|(index, &(value, label))| {
            let pick = pick.clone();
            Button::new((id, index))
                .small()
                .map(|button| if value == selected { button.primary() } else { button.ghost() })
                .selected(value == selected)
                .label(label)
                .on_click(move |_, _, cx| pick(value, cx))
        }),
    )
}
