//! Bubble geometry and the colours of the open chat.
use gpui_kit::*;
use messenger_core::model::ConversationTheme;
use messenger_core::usecase::grouping::BubbleGroupPosition;
use messenger_store::{Session, Settings};
use messenger_ui::{Palette, palette};

use crate::composer::widgets::{chat_theme, theme_color};

/// Radius of the corners between grouped bubbles.
const TIGHT: Pixels = px(4.);

pub(super) fn bubble_corners(outgoing: bool, position: BubbleGroupPosition, radius: Pixels) -> Corners<Pixels> {
    use BubbleGroupPosition::*;
    let full = radius.max(px(18.));
    let top = if matches!(position, Middle | Bottom) { TIGHT } else { full };
    let bottom = if matches!(position, Top | Middle) { TIGHT } else { full };
    if outgoing {
        Corners { top_left: full, bottom_left: full, top_right: top, bottom_right: bottom }
    } else {
        Corners { top_left: top, bottom_left: bottom, top_right: full, bottom_right: full }
    }
}

pub(super) fn rounded_by<E: Styled>(element: E, corners: Corners<Pixels>) -> E {
    element
        .rounded_tl(corners.top_left)
        .rounded_tr(corners.top_right)
        .rounded_br(corners.bottom_right)
        .rounded_bl(corners.bottom_left)
}

/// Resolved once per frame for all visible rows.
#[derive(Clone)]
pub(super) struct ChatStyle {
    pub colors: Palette,
    pub outgoing: Background,
    pub outgoing_text: Hsla,
    pub incoming: Hsla,
    pub incoming_text: Hsla,
    pub accent: Hsla,
    pub radius: Pixels,
    pub font_size: Pixels,
    pub compact: bool,
}

impl ChatStyle {
    pub fn new(session: &Session, cx: &App) -> Self {
        let colors = palette(cx);
        let settings = Settings::get(cx);
        let theme = chat_theme(session);
        let color = |pick: fn(&ConversationTheme) -> &Option<String>| {
            theme.and_then(|theme| theme_color(pick(theme).as_deref()))
        };
        let gradient: Vec<Hsla> = theme
            .and_then(|theme| theme.gradient.as_ref())
            .map(|stops| stops.iter().filter_map(|stop| theme_color(Some(stop))).collect())
            .unwrap_or_default();
        let solid = color(|t| &t.outgoing);
        // GPUI gradients have two stops; the ends carry the look of the longer Meta gradients.
        let (outgoing, fills) = match (gradient.as_slice(), solid) {
            ([first, .., last], _) => (
                linear_gradient(90., linear_color_stop(*first, 0.), linear_color_stop(*last, 1.)),
                gradient.clone(),
            ),
            (_, Some(solid)) => (solid.into(), vec![solid]),
            _ => (colors.bubble_out.into(), Vec::new()),
        };
        Self {
            outgoing,
            outgoing_text: color(|t| &t.outgoing_text)
                .or_else(|| contrasting_text(&fills))
                .unwrap_or(colors.bubble_out_text),
            incoming: color(|t| &t.incoming).unwrap_or(colors.bubble_in),
            incoming_text: color(|t| &t.incoming_text).unwrap_or(colors.bubble_in_text),
            accent: solid.unwrap_or(colors.accent),
            radius: px(settings.bubble_corner_radius.max(14.)),
            font_size: px(settings.message_font_size),
            compact: settings.bubble_density == "compact",
            colors,
        }
    }

    pub fn action_size(&self) -> Pixels {
        if self.compact { px(30.) } else { px(34.) }
    }
}

/// Black or white, whichever reads better on the average of `fills` (WCAG relative luminance).
fn contrasting_text(fills: &[Hsla]) -> Option<Hsla> {
    if fills.is_empty() {
        return None;
    }
    let linear = |s: f32| if s <= 0.04045 { s / 12.92 } else { ((s + 0.055) / 1.055).powf(2.4) };
    let total: f32 = fills
        .iter()
        .map(|fill| {
            let c = fill.to_rgb();
            0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
        })
        .sum();
    Some(if total / fills.len() as f32 > 0.179 { black() } else { white() })
}

#[cfg(test)]
mod tests {
    use gpui_kit::{black, px, rgb, white};
    use messenger_core::usecase::grouping::BubbleGroupPosition;

    use super::{TIGHT, bubble_corners, contrasting_text};

    #[test]
    fn grouped_corners_are_tight_on_the_sender_side() {
        use BubbleGroupPosition::*;
        let full = px(20.);
        // (top, bottom) on the sender's side; the other side is always round.
        for (position, top, bottom) in
            [(Single, full, full), (Top, full, TIGHT), (Middle, TIGHT, TIGHT), (Bottom, TIGHT, full)]
        {
            let out = bubble_corners(true, position, full);
            assert_eq!((out.top_right, out.bottom_right), (top, bottom), "{position:?}");
            assert_eq!((out.top_left, out.bottom_left), (full, full));
            let incoming = bubble_corners(false, position, full);
            assert_eq!((incoming.top_left, incoming.bottom_left), (top, bottom), "{position:?}");
            assert_eq!((incoming.top_right, incoming.bottom_right), (full, full));
        }
        assert_eq!(bubble_corners(true, Single, px(14.)).top_left, px(18.), "never tighter than 18");
    }

    #[test]
    fn text_contrasts_with_theme_fills() {
        assert_eq!(contrasting_text(&[]), None);
        assert_eq!(contrasting_text(&[rgb(0xffe066).into()]), Some(black()));
        assert_eq!(contrasting_text(&[rgb(0x101060).into(), rgb(0x400040).into()]), Some(white()));
    }
}
