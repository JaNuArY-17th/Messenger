//! `/` quick-reply suggestions for Zalo (counterpart of `ZaloSlashCommandPickerView.swift`).
use std::ops::Range;

use gpui_kit::component::{h_flex, scroll::ScrollableElement as _, v_flex};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::api::zalo::{ZaloLocalQuickReply, ZaloQuickMessage};
use messenger_core::l10n::{Key, tr};
use messenger_ui::{Glyph, glyph, palette};

const ROW_HEIGHT: f32 = 46.;
const VISIBLE_ROWS: usize = 5;
const PADDING: f32 = 6.;
const PANEL_WIDTH: f32 = 320.;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SlashCommandItem {
    Local(ZaloLocalQuickReply),
    Remote(ZaloQuickMessage),
}

impl SlashCommandItem {
    pub fn id(&self) -> String {
        match self {
            Self::Local(item) => format!("local-{}", item.id),
            Self::Remote(item) => format!("remote-{}", item.id),
        }
    }

    pub fn formatted_command(&self) -> String {
        match self {
            Self::Local(item) => display_command(&item.shortcut, ""),
            Self::Remote(item) => display_command(&item.keyword, &item.message.title),
        }
    }

    pub fn preview_text(&self) -> &str {
        match self {
            Self::Local(item) => &item.text,
            Self::Remote(item) => &item.message.title,
        }
    }

    pub fn insertion_text(&self) -> &str {
        self.preview_text()
    }

    pub fn icon(&self) -> Glyph {
        match self {
            Self::Local(_) => Glyph::Reply,
            Self::Remote(item) if item.message_type == 1 => Glyph::Gallery,
            Self::Remote(_) => Glyph::Send,
        }
    }
}

/// Renders the floating slash command picker card above the Zalo composer.
pub fn render<F: Fn(usize, &mut Window, &mut App) + 'static + Clone>(
    items: &[SlashCommandItem],
    selected: usize,
    scroll: &ScrollHandle,
    accent: Hsla,
    cx: &App,
    on_select: F,
) -> impl IntoElement + use<F> {
    let colors = palette(cx);
    let body_height = if items.is_empty() {
        64.
    } else {
        items.len().min(VISIBLE_ROWS) as f32 * ROW_HEIGHT + 2. * PADDING
    };
    let rows = items.iter().enumerate().map(|(index, item)| {
        let command = SharedString::from(item.formatted_command());
        let preview = SharedString::from(item.preview_text().to_owned());
        let icon = item.icon();
        let on_select = on_select.clone();
        h_flex()
            .id(SharedString::from(item.id()))
            .role(Role::ListBoxOption)
            .aria_label(command.clone())
            .flex_none()
            .h(px(ROW_HEIGHT))
            .px_2()
            .gap(px(10.))
            .rounded(px(8.))
            .border_1()
            .border_color(transparent_black())
            .when(index == selected, |row| row.bg(colors.selected).border_color(accent))
            .child(
                h_flex()
                    .flex_none()
                    .size(px(28.))
                    .justify_center()
                    .rounded(px(8.))
                    .bg(colors.field)
                    .child(glyph(icon, px(14.)).text_color(colors.accent_text)),
            )
            .child(
                v_flex()
                    .flex_1()
                    .min_w_0()
                    .child(div().truncate().text_size(px(13.)).font_weight(FontWeight::SEMIBOLD).child(command))
                    .child(div().truncate().text_size(px(11.5)).text_color(colors.text_muted).child(preview)),
            )
            .on_mouse_down(MouseButton::Left, move |_, window, cx| {
                window.prevent_default();
                cx.stop_propagation();
                on_select(index, window, cx);
            })
    });
    div()
        .absolute()
        .left_0()
        .bottom(relative(1.))
        .mb_2()
        .w(px(PANEL_WIDTH))
        .h(px(body_height))
        .rounded(px(12.))
        .border_1()
        .border_color(colors.panel_border)
        .bg(colors.overlay)
        .shadow_lg()
        .occlude()
        .child(if items.is_empty() {
            h_flex()
                .size_full()
                .justify_center()
                .text_size(px(12.5))
                .text_color(colors.text_muted)
                .child(tr(Key::SlashCommandsEmpty))
                .into_any_element()
        } else {
            v_flex()
                .id("zalo-slash-list")
                .role(Role::ListBox)
                .size_full()
                .p(px(PADDING))
                .overflow_y_scroll()
                .track_scroll(scroll)
                .children(rows)
                .into_any_element()
        })
}

pub fn display_command(raw: &str, fallback: &str) -> String {
    let trimmed = raw.trim();
    let source = if trimmed.is_empty() { fallback.trim() } else { trimmed };
    let without_slashes = source.trim_start_matches('/');
    if without_slashes.is_empty() {
        "/".into()
    } else {
        format!("/{without_slashes}")
    }
}

/// Returns the byte range of a leading `/query` ending at `cursor` on the current line.
pub fn query_at(text: &str, cursor: usize) -> Option<Range<usize>> {
    let before = text.get(..cursor)?;
    let line_start = before.rfind(['\n', '\r']).map_or(0, |index| index + 1);
    let line = &before[line_start..];
    let trimmed = line.trim_start();
    if !trimmed.starts_with('/') {
        return None;
    }
    let slash_offset = line_start + (line.len() - trimmed.len());
    let query = &text[slash_offset + 1..cursor];
    if query.contains(char::is_whitespace) || query.chars().count() > 40 {
        return None;
    }
    Some(slash_offset..cursor)
}

/// Filters and ranks local & remote quick replies against `query` (without leading `/`).
pub fn filter_items(
    local: &[ZaloLocalQuickReply],
    remote: &[ZaloQuickMessage],
    query: &str,
) -> Vec<SlashCommandItem> {
    let needle = query.trim().trim_start_matches('/').to_lowercase();
    let mut items = Vec::new();
    for item in local {
        let cmd = display_command(&item.shortcut, "").to_lowercase();
        let body = item.text.to_lowercase();
        if needle.is_empty() || cmd.contains(&needle) || body.contains(&needle) {
            items.push(SlashCommandItem::Local(item.clone()));
        }
    }
    for item in remote {
        let cmd = display_command(&item.keyword, &item.message.title).to_lowercase();
        let body = item.message.title.to_lowercase();
        if needle.is_empty() || cmd.contains(&needle) || body.contains(&needle) {
            items.push(SlashCommandItem::Remote(item.clone()));
        }
    }
    items
}

#[cfg(test)]
mod tests {
    use core::prelude::v1::test;

    use super::*;
    use messenger_core::api::zalo::ZaloQuickMessageContent;

    #[test]
    fn parses_leading_slash_query() {
        assert_eq!(query_at("/hi", 3), Some(0..3));
        assert_eq!(query_at("hello\n/bye", 10), Some(6..10));
        assert_eq!(query_at("hello /bye", 10), None);
        assert_eq!(query_at("/hi there", 9), None);
    }

    #[test]
    fn normalizes_and_filters_commands() {
        let local = vec![ZaloLocalQuickReply {
            id: "1".into(),
            shortcut: "//chao".into(),
            text: "Xin chào anh/chị".into(),
        }];
        let remote = vec![ZaloQuickMessage {
            id: 2,
            keyword: "diachi".into(),
            message_type: 0,
            message: ZaloQuickMessageContent { title: "123 Nguyễn Huệ".into(), params: None },
        }];
        let all = filter_items(&local, &remote, "");
        assert_eq!(all.len(), 2);
        assert_eq!(all[0].formatted_command(), "/chao");
        assert_eq!(filter_items(&local, &remote, "dia").len(), 1);
    }
}
