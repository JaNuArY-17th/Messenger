//! `@` suggestions above the composer.
use std::ops::Range;

use gpui_kit::component::{h_flex, scroll::ScrollableElement as _, v_flex};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::usecase::mentions::{ComposerMention, MentionCandidate, byte_to_utf16};
use messenger_store::media::MediaFetcher;
use messenger_ui::{Avatar, Glyph, glyph, palette};

use super::Composer;

const ROW_HEIGHT: f32 = 46.;
const VISIBLE_ROWS: usize = 5;
const PADDING: f32 = 6.;
const MAX_QUERY: usize = 40;

/// Byte range of the `@query` that ends at `cursor`, on one line and outside existing mentions.
pub(super) fn query_at(text: &str, cursor: usize, mentions: &[ComposerMention]) -> Option<Range<usize>> {
    let line = text.get(..cursor)?.rsplit(['\n', '\r']).next()?;
    let at = cursor - line.len() + line.rfind('@')?;
    let starts_word = text[..at].chars().next_back().is_none_or(char::is_whitespace);
    if !starts_word || text[at + 1..cursor].chars().count() > MAX_QUERY {
        return None;
    }
    let (start, end) = (byte_to_utf16(text, at)?, byte_to_utf16(text, cursor)?);
    let is_free = mentions.iter().all(|m| m.utf16_range.end <= start || m.utf16_range.start >= end);
    is_free.then_some(at..cursor)
}

pub(super) fn render(
    candidates: &[MentionCandidate],
    selected: usize,
    scroll: &ScrollHandle,
    accent: Hsla,
    fetcher: MediaFetcher,
    cx: &mut Context<Composer>,
) -> impl IntoElement + use<> {
    let colors = palette(cx);
    let height = candidates.len().min(VISIBLE_ROWS) as f32 * ROW_HEIGHT + 2. * PADDING;
    let rows = candidates.iter().enumerate().map(|(index, candidate)| {
        let title = SharedString::from(candidate.primary_title().to_owned());
        let avatar = match candidate {
            MentionCandidate::Participant { participant, .. } => Avatar::new(title.clone(), px(30.))
                .url(Some(participant.avatar_url.clone()).filter(|url| !url.is_empty()))
                .fetcher(fetcher.clone())
                .into_any_element(),
            MentionCandidate::Everyone { .. } => h_flex()
                .flex_none()
                .size(px(30.))
                .justify_center()
                .rounded_full()
                .bg(colors.field)
                .child(glyph(Glyph::UsersGroupRounded, px(16.)))
                .into_any_element(),
        };
        h_flex()
            .id(SharedString::from(candidate.id()))
            .role(Role::ListBoxOption)
            .aria_label(title.clone())
            .flex_none()
            .h(px(ROW_HEIGHT))
            .px_2()
            .gap(px(10.))
            .rounded(px(8.))
            .border_1()
            .border_color(transparent_black())
            .when(index == selected, |row| row.bg(colors.selected).border_color(accent))
            .child(avatar)
            .child(
                v_flex()
                    .flex_1()
                    .min_w_0()
                    .child(div().truncate().text_size(px(13.)).font_weight(FontWeight::MEDIUM).child(title))
                    .children(candidate.secondary_subtitle().map(|subtitle| {
                        div()
                            .truncate()
                            .text_size(px(11.5))
                            .text_color(colors.text_muted)
                            .child(subtitle.to_owned())
                    })),
            )
            .on_hover(cx.listener(move |this, hovered: &bool, _, cx| {
                if *hovered {
                    this.select_candidate(index, cx);
                }
            }))
            // On mouse down, so the input keeps its focus and cursor.
            .on_mouse_down(
                MouseButton::Left,
                cx.listener(move |this, _, window, cx| {
                    window.prevent_default();
                    cx.stop_propagation();
                    this.select_candidate(index, cx);
                    this.insert_mention(window, cx);
                }),
            )
    });
    div()
        .absolute()
        .left_0()
        .bottom(relative(1.))
        .mb_2()
        .w(px(300.))
        .h(px(height))
        .rounded(px(12.))
        .border_1()
        .border_color(colors.panel_border)
        .bg(colors.overlay)
        .shadow_lg()
        .occlude()
        .child(
            v_flex()
                .id("mention-list")
                .role(Role::ListBox)
                .size_full()
                .p(px(PADDING))
                .overflow_y_scroll()
                .track_scroll(scroll)
                .children(rows),
        )
        .vertical_scrollbar(scroll)
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use messenger_core::model::MentionKind;

    use super::*;

    #[test]
    fn queries_start_at_a_word_and_stay_on_the_line() {
        let query = |text: &str| query_at(text, text.len(), &[]).map(|range| text[range].to_owned());
        assert_eq!(query("@").as_deref(), Some("@"));
        assert_eq!(query("chào @Hùng Ng").as_deref(), Some("@Hùng Ng"));
        for text in ["", "chào", "me@mail", "@a\nb", &format!("@{}", "x".repeat(41))] {
            assert_eq!(query(text), None, "{text}");
        }
    }

    #[test]
    fn finished_mentions_are_not_queries() {
        let mention = ComposerMention {
            user_id: "1".into(),
            kind: MentionKind::Person,
            inserted_text: "@Tồ".into(),
            utf16_range: 0..3,
        };
        assert_eq!(query_at("@Tồ xin", "@Tồ xin".len(), &[mention]), None);
    }
}
