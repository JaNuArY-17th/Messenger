//! Translucent blue highlights behind `@mentions` in the composer.
use std::ops::Range;

use gpui_kit::component::input::TextareaState;
use gpui_kit::*;
use messenger_core::usecase::mentions::utf16_to_byte;

use super::Composer;

/// Must match the composer `Textarea`'s text size.
const TEXT_SIZE: Pixels = px(13.5);
const RADIUS: Pixels = px(4.);
const ALPHA: f32 = 0.32;

/// Byte ranges of the composer's mentions in the current text.
pub(super) fn ranges(composer: &Composer) -> Vec<Range<usize>> {
    composer
        .mentions
        .iter()
        .filter_map(|mention| {
            let start = utf16_to_byte(&composer.text, mention.utf16_range.start)?;
            let end = utf16_to_byte(&composer.text, mention.utf16_range.end)?;
            (start < end).then_some(start..end)
        })
        .collect()
}

/// Highlight rectangles for `ranges`, split at visual rows and clipped to the input.
pub(super) fn bounds(input: &TextareaState, ranges: &[Range<usize>], window: &Window) -> Vec<Bounds<Pixels>> {
    let clip = input.input_bounds();
    let text = input.text();
    let text_len = text.len();
    let max_column = text_len.saturating_add(1);
    let display_map = input.display_map();
    let mut rects = Vec::new();
    for range in ranges {
        let start = range.start.min(text_len);
        let end = range.end.min(text_len);
        if start >= end {
            continue;
        }
        let first_row = display_map.offset_to_display_row(start, false);
        let last_row = display_map.offset_to_display_row(end, true);
        for row in first_row..=last_row {
            if display_map.display_row_to_wrap_row(row).is_none() {
                continue;
            }
            let row_start = display_map.display_row_column_to_offset(row, 0);
            let row_end = display_map.display_row_column_to_offset(row, max_column);
            let seg_start = start.max(row_start);
            let seg_end = end.min(row_end);
            if seg_start >= seg_end {
                continue;
            }
            let Some(start_point) = input.range_to_bounds(&(seg_start..seg_start)) else {
                continue;
            };
            let top = start_point.origin.y;
            let left = start_point.origin.x;
            let height = start_point.size.height;
            let right = match input.range_to_bounds(&(seg_end..seg_end)).map(|bounds| bounds.origin) {
                Some(point) if point.y == top => point.x,
                _ => {
                    let Some(row_origin) = input.range_to_bounds(&(row_start..row_start)) else {
                        continue;
                    };
                    let row_text = text.slice(row_start..seg_end).to_string();
                    row_origin.origin.x + shaped_width(window, &row_text)
                }
            };
            if right <= left {
                continue;
            }
            let rect = Bounds::new(point(left, top), size(right - left, height)).intersect(&clip);
            if !rect.is_empty() {
                rects.push(rect);
            }
        }
    }
    rects
}

fn shaped_width(window: &Window, text: &str) -> Pixels {
    if text.is_empty() {
        return px(0.);
    }
    let style = window.text_style();
    let run = TextRun {
        len: text.len(),
        font: style.font(),
        color: transparent_black(),
        background_color: None,
        underline: None,
        strikethrough: None,
    };
    window
        .text_system()
        .shape_line(SharedString::from(text.to_owned()), TEXT_SIZE, &[run], None)
        .width
}

/// Canvas painted behind the composer's textarea.
pub(super) fn render(input: Entity<TextareaState>, ranges: Vec<Range<usize>>) -> impl IntoElement + use<> {
    canvas(
        |_, _, _| (),
        move |_, _, window, cx| {
            let state = input.read(cx);
            let rects = bounds(&state, &ranges, window);
            if rects.is_empty() {
                return;
            }
            let clip = state.input_bounds();
            window.with_content_mask(Some(ContentMask { bounds: clip }), |window| {
                for rect in rects {
                    let quad = fill(rect, rgb(0x0085ff).opacity(ALPHA)).corner_radii(Corners::all(RADIUS));
                    window.paint_quad(quad);
                }
            });
        },
    )
    .absolute()
    .inset_0()
    .text_size(TEXT_SIZE)
}
