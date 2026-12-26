//! Drawing of single inbox rows. No behaviour: the pane attaches clicks and menus.
use gpui_kit::component::tooltip::Tooltip;
use gpui_kit::component::{h_flex, v_flex};
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use messenger_core::l10n::{Key, Language};
use messenger_core::model::RemoteSearchResult;
use messenger_store::media::MediaFetcher;
use messenger_ui::{Avatar, EmojiText, Glyph, GlyphIcon, Palette, glyph};

use crate::rows::{ThreadRow, result_key};
use crate::style::{mix, provider_tint};

pub const ROW_RADIUS: f32 = 14.;
/// Room for the scrollbar on the right.
const ROW_INSET_RIGHT: f32 = 17.;
const ROW_INSET_LEFT: f32 = 10.;

/// Full-width slot of a virtual row; `child` fills it inside the list margins.
pub fn slot(height: f32) -> Div {
    div().w_full().h(px(height)).pl(px(ROW_INSET_LEFT)).pr(px(ROW_INSET_RIGHT)).py(px(2.))
}

pub fn row_group(row: &ThreadRow) -> SharedString {
    format!("row:{}", row.key).into()
}

fn selection_amount(p: &Palette) -> f32 {
    if p.is_dark { 0.20 } else { 0.13 }
}

fn hover_amount(p: &Palette) -> f32 {
    if p.is_dark { 0.07 } else { 0.045 }
}

/// Opaque colour of the row surface, used to fade text out below the hover button.
pub fn hover_surface(row: &ThreadRow, p: &Palette) -> Hsla {
    if row.is_selected {
        mix(p.overlay, provider_tint(row.provider()), selection_amount(p))
    } else {
        mix(p.overlay, p.text, hover_amount(p))
    }
}

pub fn thread_row(
    row: &ThreadRow,
    compact: bool,
    checked: Option<bool>,
    fetcher: MediaFetcher,
    p: &Palette,
    lang: Language,
) -> Stateful<Div> {
    let thread = &row.conversation;
    let tint = provider_tint(row.provider());
    let avatar_size = if compact { 36. } else { 44. };
    let muted = if row.is_selected { p.text.opacity(0.84) } else { p.text_muted };
    let (snippet_icon, snippet) = resolve_snippet(thread, lang);

    let mut avatar = Avatar::new(thread.title.clone(), px(avatar_size))
        .url(thread.avatar_url.clone().filter(|url| !url.is_empty()))
        .members(thread.avatar_members.clone())
        .fetcher(fetcher);
    if row.is_unified {
        avatar = avatar.provider_mark(row.provider());
    }

    let title_line = h_flex()
        .gap(px(4.))
        .child(
            div()
                .min_w_0()
                .truncate()
                .text_size(px(if compact { 13. } else { 13.5 }))
                .font_weight(if thread.is_unread { FontWeight::BOLD } else { FontWeight::SEMIBOLD })
                .text_color(p.text)
                .child(EmojiText::new(thread.title.clone())),
        )
        .when(row.is_pinned, |el| {
            el.child(mark(&row.key, "pinned", Glyph::ArrowUp, 9., p.text_muted, lang.pick("Đã ghim", "Pinned")))
        })
        .when(row.has_uncertain_send, |el| {
            let label = Key::UncertainSendBadge.text(lang);
            el.child(mark(&row.key, "uncertain", Glyph::DangerTriangle, 11., p.warning, label))
        })
        .child(div().flex_1())
        .when(!thread.timestamp_text.is_empty(), |el| {
            el.child(
                div()
                    .flex_none()
                    .text_size(px(11.))
                    .font_weight(if thread.is_unread { FontWeight::SEMIBOLD } else { FontWeight::NORMAL })
                    .text_color(if thread.is_unread && !row.is_selected { p.accent } else { muted })
                    .child(thread.timestamp_text.clone()),
            )
        });

    let snippet_color = if thread.is_unread { p.text } else { muted };
    let snippet_line = h_flex()
        .gap(px(5.))
        .child(
            h_flex()
                .flex_1()
                .min_w_0()
                .gap(px(4.))
                .items_center()
                .when_some(snippet_icon, |el, icon| {
                    el.child(glyph(icon, px(12.)).flex_none().text_color(snippet_color))
                })
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .truncate()
                        .text_size(px(12.))
                        .font_weight(if thread.is_unread { FontWeight::MEDIUM } else { FontWeight::NORMAL })
                        .text_color(snippet_color)
                        .child(EmojiText::new(snippet)),
                ),
        )
        .when(thread.is_muted, |el| {
            let color = p.text_muted.opacity(0.7);
            el.child(mark(&row.key, "muted", Glyph::BellOff, 11., color, Key::MutedBadge.text(lang)))
        })
        .when(thread.is_unread, |el| el.child(div().flex_none().size(px(9.)).rounded_full().bg(p.accent)));

    h_flex()
        .id(ElementId::Name(format!("thread:{}", row.key).into()))
        .role(Role::Button)
        .aria_label(thread.title.clone())
        .aria_selected(row.is_selected)
        .tab_index(0)
        .relative()
        .size_full()
        .px(px(10.))
        .gap(px(11.))
        .rounded(px(ROW_RADIUS))
        .border_1()
        .border_color(transparent_black())
        .focus_visible(|s| s.border_color(p.accent))
        .map(|el| {
            if row.is_selected {
                el.bg(tint.opacity(selection_amount(p)))
            } else {
                el.hover(|s| s.bg(p.text.opacity(hover_amount(p))))
            }
        })
        .when(row.is_unified, |el| {
            el.child(
                div()
                    .absolute()
                    .left_0()
                    .top_0()
                    .bottom_0()
                    .w(px(avatar_size * 2.4))
                    .rounded_l(px(ROW_RADIUS - 1.))
                    .bg(linear_gradient(
                        90.,
                        linear_color_stop(tint.opacity(0.62), 0.),
                        linear_color_stop(tint.opacity(0.), 1.),
                    )),
            )
        })
        .child(div().flex_none().child(avatar))
        .child(v_flex().flex_1().min_w_0().gap(px(3.)).child(title_line).child(snippet_line))
        .when_some(checked, |el, checked| el.child(check_mark(checked, p)))
}

/// Resolve snippet icon and display text from conversation metadata.
fn resolve_snippet(thread: &messenger_core::model::Conversation, lang: Language) -> (Option<Glyph>, SharedString) {
    let raw = thread.snippet.trim();
    let explicit = thread.last_message_kind.as_deref().map(str::trim).unwrap_or("");
    let kind = if !explicit.is_empty() {
        explicit
    } else if raw == "[Sticker]" || raw == "[Nhãn dán]" {
        "sticker"
    } else if raw == "[Photo]" || raw == "[Ảnh]" || raw == "[Hình ảnh]" {
        "image"
    } else if raw == "[Link]" || is_standalone_url(raw) {
        "link"
    } else if raw == "[File]" {
        "file"
    } else {
        ""
    };
    match kind {
        "image" => (Some(Glyph::Gallery), Key::InboxMediaPhoto.text(lang).into()),
        "file" => {
            let name = thread.last_attachment_name.as_deref().map(str::trim).unwrap_or("");
            let label = if !name.is_empty() {
                name
            } else if !raw.is_empty() && raw != "[File]" && raw != "Attachment" && raw != "[Attachment]" {
                raw
            } else {
                Key::InboxMediaFile.text(lang)
            };
            (Some(Glyph::Paperclip), one_line(label))
        }
        "sticker" => (None, "[Sticker]".into()),
        "link" => (None, "[Link]".into()),
        "call" => {
            let name = thread.last_attachment_name.as_deref().map(str::trim).unwrap_or("");
            let label = if !name.is_empty() {
                name
            } else if !raw.is_empty() && raw != "Attachment" && raw != "[Attachment]" {
                raw
            } else {
                "[Call]"
            };
            (None, strip_call_duration(label).into())
        }
        _ => {
            if raw.is_empty() {
                (None, Key::TapToOpen.text(lang).into())
            } else {
                (None, one_line(raw))
            }
        }
    }
}

fn strip_call_duration(value: &str) -> &str {
    let trimmed = value.trim();
    if let Some((head, suffix)) = trimmed.rsplit_once(" · ") {
        let suffix = suffix.trim();
        if suffix.contains(':') && suffix.split(':').all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit())) {
            return head.trim();
        }
    }
    trimmed
}

fn is_standalone_url(value: &str) -> bool {
    let trimmed = value.trim();
    if trimmed.is_empty() || trimmed.chars().any(char::is_whitespace) {
        return false;
    }
    let rest = trimmed.strip_prefix("https://").or_else(|| trimmed.strip_prefix("http://"));
    match rest {
        Some(after) => after.contains('.') && !after.starts_with('.'),
        None => false,
    }
}

/// Snippets may hold line breaks, which would grow the fixed-height row.
fn one_line(text: &str) -> SharedString {
    if text.contains(['\n', '\r']) {
        text.split_whitespace().collect::<Vec<_>>().join(" ").into()
    } else {
        text.to_owned().into()
    }
}

fn mark(key: &SharedString, kind: &str, icon: Glyph, size: f32, color: Hsla, label: &'static str) -> Stateful<Div> {
    div()
        .id(ElementId::Name(format!("{kind}:{key}").into()))
        .flex_none()
        .aria_label(label)
        .tooltip(move |window, cx| Tooltip::new(label).build(window, cx))
        .child(glyph(icon, px(size)).text_color(color))
}

pub fn check_mark(checked: bool, p: &Palette) -> Div {
    div()
        .flex_none()
        .size(px(20.))
        .rounded_full()
        .flex()
        .items_center()
        .justify_center()
        .border_2()
        .border_color(if checked { p.accent } else { p.text_muted })
        .when(checked, |el| {
            el.bg(p.accent).text_color(p.on_accent).text_size(px(11.)).font_weight(FontWeight::BOLD).child("✓")
        })
}

/// A person or conversation found on the provider's servers.
pub fn person_row(result: &RemoteSearchResult, avatar: f32, fetcher: MediaFetcher, p: &Palette) -> Stateful<Div> {
    h_flex()
        .id(ElementId::Name(format!("result:{}", result_key(result)).into()))
        .role(Role::Button)
        .aria_label(result.title.clone())
        .tab_index(0)
        .w_full()
        .px(px(10.))
        .py(px(5.))
        .gap(px(10.))
        .rounded(px(ROW_RADIUS))
        .border_1()
        .border_color(transparent_black())
        .focus_visible(|s| s.border_color(p.accent))
        .hover(|s| s.bg(p.text.opacity(0.06)))
        .child(
            div().flex_none().child(
                Avatar::new(result.title.clone(), px(avatar))
                    .url(result.avatar_url.clone().filter(|url| !url.is_empty()))
                    .fetcher(fetcher),
            ),
        )
        .child(
            div()
                .flex_1()
                .min_w_0()
                .truncate()
                .text_size(px(13.))
                .font_weight(FontWeight::MEDIUM)
                .text_color(p.text)
                .child(EmojiText::new(result.title.clone())),
        )
}

pub fn open_arrow(p: &Palette) -> GlyphIcon {
    glyph(Glyph::ArrowToTopRight, px(11.)).flex_none().text_color(p.text_muted.opacity(0.7))
}

#[cfg(test)]
mod tests {
    #[test]
    fn snippets_stay_on_one_line() {
        assert_eq!(super::one_line("a\n\n b\r\nc"), "a b c");
        assert_eq!(super::one_line("a  b"), "a  b");
    }
}
