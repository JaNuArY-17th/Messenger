//! Text with inline emoji artwork, optionally selectable and with clickable ranges.
//!
//! GPUI lays out text only, so each emoji becomes a run of invisible characters as wide as the
//! artwork, which is painted over it. All public offsets refer to the original text.
use std::cell::{Cell, RefCell};
use std::ops::Range;
use std::rc::Rc;

use gpui_kit::base::{TextSelectionHandle, TextSelectionRegistration, TextSelectionRun};
use gpui_kit::component::ActiveTheme as _;
use gpui_kit::*;
use unicode_segmentation::UnicodeSegmentation as _;

use super::sheet;
use crate::raster::{self, RasterKey};

/// A line break opportunity, then a thin space (0.2 em) and an em space, which Google Sans has.
const PLACEHOLDER: &str = "\u{200B}\u{2009}\u{2003}";
const PLACEHOLDER_EM: f32 = 1.2;
const EMOJI_EM: f32 = 1.15;
/// Pointer travel beyond which a press is a selection rather than a click.
const CLICK_SLOP: f32 = 4.;

type ClickHandler = Rc<dyn Fn(usize, &mut Window, &mut App)>;

/// Text whose emoji are drawn with Meta artwork; everything else is normal text. Inherits the text
/// style of its parent, including colour and line clamping.
#[derive(IntoElement)]
pub struct EmojiText {
    text: SharedString,
    highlights: Vec<(Range<usize>, HighlightStyle)>,
    selection_id: Option<ElementId>,
    clickable: Vec<Range<usize>>,
    on_click: Option<ClickHandler>,
}

impl EmojiText {
    pub fn new(text: impl Into<SharedString>) -> Self {
        Self {
            text: text.into(),
            highlights: Vec::new(),
            selection_id: None,
            clickable: Vec::new(),
            on_click: None,
        }
    }
    /// Byte ranges styled as links or mentions.
    pub fn highlights(mut self, highlights: Vec<(Range<usize>, HighlightStyle)>) -> Self {
        self.highlights = highlights;
        self
    }
    /// Joins the window's text selection; copying gives the original characters. The window needs a
    /// `gpui_kit::base::TextSelectionLayer` above its content.
    pub fn selectable(mut self, id: impl Into<ElementId>) -> Self {
        self.selection_id = Some(id.into());
        self
    }
    /// Calls `handler` with the index of the clicked byte range. Dragging to select is not a click.
    /// Texts that repeat within one parent need distinct ids from [`Self::selectable`].
    pub fn on_click(
        mut self,
        ranges: Vec<Range<usize>>,
        handler: impl Fn(usize, &mut Window, &mut App) + 'static,
    ) -> Self {
        self.clickable = ranges;
        self.on_click = Some(Rc::new(handler));
        self
    }
}

impl RenderOnce for EmojiText {
    fn render(self, _window: &mut Window, _cx: &mut App) -> impl IntoElement {
        let layout = Rc::new(InlineText::new(self.text));
        let mut highlights: Vec<_> =
            self.highlights.into_iter().map(|(range, style)| (layout.to_display(&range), style)).collect();
        highlights.retain(|(range, _)| !range.is_empty());
        highlights.sort_by_key(|(range, _)| range.start);
        let selectable = self.selection_id.is_some();
        let id = self.selection_id.or_else(|| self.on_click.is_some().then(|| ElementId::Name(layout.source.clone())));
        TextElement {
            id,
            styled: StyledText::new(layout.display.clone()).with_highlights(highlights),
            text: layout,
            selectable,
            clickable: self.clickable,
            on_click: self.on_click,
        }
    }
}

/// The original text beside the text that is laid out.
struct InlineText {
    source: SharedString,
    display: SharedString,
    emoji: Vec<InlineEmoji>,
}

struct InlineEmoji {
    source: Range<usize>,
    display: Range<usize>,
    sprite: u16,
}

impl InlineText {
    fn new(source: SharedString) -> Self {
        // Plain ASCII cannot contain emoji.
        if source.is_ascii() {
            return Self { display: source.clone(), source, emoji: Vec::new() };
        }
        let mut display = String::with_capacity(source.len());
        let mut emoji = Vec::new();
        for (start, grapheme) in source.grapheme_indices(true) {
            let Some(sprite) = sheet::find(grapheme) else {
                display.push_str(grapheme);
                continue;
            };
            let display_start = display.len();
            display.push_str(PLACEHOLDER);
            emoji.push(InlineEmoji {
                source: start..start + grapheme.len(),
                display: display_start..display.len(),
                sprite,
            });
        }
        let display = if emoji.is_empty() { source.clone() } else { display.into() };
        Self { source, display, emoji }
    }

    /// Widens a range that cuts through an emoji to all of it.
    fn to_display(&self, range: &Range<usize>) -> Range<usize> {
        self.map(range, self.source.len(), |emoji| (&emoji.source, &emoji.display))
    }

    fn to_source(&self, range: &Range<usize>) -> Range<usize> {
        self.map(range, self.display.len(), |emoji| (&emoji.display, &emoji.source))
    }

    fn map(
        &self,
        range: &Range<usize>,
        len: usize,
        sides: impl Fn(&InlineEmoji) -> (&Range<usize>, &Range<usize>),
    ) -> Range<usize> {
        let point = |offset: usize, end: bool| {
            let offset = offset.min(len);
            let after = self.emoji.partition_point(|emoji| sides(emoji).0.start < offset);
            let Some((from, to)) = after.checked_sub(1).map(|ix| sides(&self.emoji[ix])) else { return offset };
            if offset < from.end {
                return if end { to.end } else { to.start };
            }
            to.end + (offset - from.end)
        };
        let start = point(range.start, false);
        start..point(range.end, true).max(start)
    }
}

struct TextElement {
    id: Option<ElementId>,
    text: Rc<InlineText>,
    styled: StyledText,
    selectable: bool,
    clickable: Vec<Range<usize>>,
    on_click: Option<ClickHandler>,
}

/// What an interactive text keeps between frames.
#[derive(Default)]
struct TextState {
    selection: Option<Selection>,
    pressed: Rc<Cell<Option<Point<Pixels>>>>,
    hovered: Rc<Cell<Option<usize>>>,
}

struct Selection {
    handle: TextSelectionHandle,
    copied: Rc<RefCell<Copied>>,
    _refresh: Subscription,
}

struct Copied {
    text: Rc<InlineText>,
    /// Selected part of the original text, as last painted.
    range: Option<Range<usize>>,
}

impl Selection {
    fn new(text: Rc<InlineText>, window: &mut Window, cx: &mut App) -> Self {
        let handle = TextSelectionHandle::new(text.source.to_string(), cx);
        let copied = Rc::new(RefCell::new(Copied { text, range: None }));
        let source = copied.clone();
        handle.copy_with(
            move |_| {
                let copied = source.borrow();
                copied.range.clone().map_or_else(String::new, |range| copied.text.source[range].to_string())
            },
            cx,
        );
        let _refresh = handle.refresh_window_on_change(window, cx);
        Self { handle, copied, _refresh }
    }
}

impl Element for TextElement {
    type RequestLayoutState = ();
    type PrepaintState = Option<Hitbox>;

    fn id(&self) -> Option<ElementId> {
        self.id.clone()
    }

    fn source_location(&self) -> Option<&'static std::panic::Location<'static>> {
        None
    }

    fn a11y_role(&self) -> Option<Role> {
        Some(Role::Label)
    }

    fn write_a11y_info(&self, node: &mut accesskit::Node) {
        node.set_value(self.text.source.to_string());
    }

    fn request_layout(
        &mut self,
        _id: Option<&GlobalElementId>,
        inspector_id: Option<&InspectorElementId>,
        window: &mut Window,
        cx: &mut App,
    ) -> (LayoutId, ()) {
        self.styled.request_layout(None, inspector_id, window, cx)
    }

    fn prepaint(
        &mut self,
        id: Option<&GlobalElementId>,
        inspector_id: Option<&InspectorElementId>,
        bounds: Bounds<Pixels>,
        _: &mut (),
        window: &mut Window,
        cx: &mut App,
    ) -> Option<Hitbox> {
        self.styled.prepaint(None, inspector_id, bounds, &mut (), window, cx);
        id.map(|_| window.insert_hitbox(bounds, HitboxBehavior::Normal))
    }

    fn paint(
        &mut self,
        id: Option<&GlobalElementId>,
        inspector_id: Option<&InspectorElementId>,
        bounds: Bounds<Pixels>,
        _: &mut (),
        hitbox: &mut Option<Hitbox>,
        window: &mut Window,
        cx: &mut App,
    ) {
        if let (Some(id), Some(hitbox)) = (id, hitbox.as_ref()) {
            window.with_element_state(id, |state: Option<TextState>, window| {
                let mut state = state.unwrap_or_default();
                if self.selectable {
                    self.paint_selection(&mut state, hitbox, bounds, window, cx);
                }
                if let Some(handler) = self.on_click.clone() {
                    self.listen_for_clicks(&state, hitbox, handler, window);
                }
                ((), state)
            });
        }
        self.styled.paint(None, inspector_id, bounds, &mut (), &mut (), window, cx);
        self.paint_emoji(bounds, window, cx);
    }
}

impl TextElement {
    fn paint_selection(
        &self,
        state: &mut TextState,
        hitbox: &Hitbox,
        bounds: Bounds<Pixels>,
        window: &mut Window,
        cx: &mut App,
    ) {
        let selection = state.selection.get_or_insert_with(|| Selection::new(self.text.clone(), window, cx));
        let handle = &selection.handle;
        let registration = TextSelectionRegistration::new(hitbox.clone(), bounds)
            .with_text_bounds(vec![bounds])
            .with_rendered_element(handle, window, cx)
            .in_paint_order();
        handle.register(registration, window, cx);
        let layout = self.styled.layout();
        let run = TextSelectionRun::new(self.text.display.clone(), layout.clone(), bounds);
        let projection = handle.update_runs(&[run], cx);
        let selected = projection.ranges().iter().flatten().next().cloned();

        let range = selected.as_ref().map(|range| self.text.to_source(range));
        let mut copied = selection.copied.borrow_mut();
        if copied.range != range || copied.text.source != self.text.source {
            *copied = Copied { text: self.text.clone(), range };
            // Whatever shows the window's selected text has to follow.
            window.refresh();
        }
        drop(copied);

        window.set_cursor_style(CursorStyle::IBeam, hitbox);
        let Some(selected) = selected else { return };
        let ends = (layout.position_for_index(selected.start), layout.position_for_index(selected.end));
        let (Some(start), Some(end)) = ends else { return };
        let color = cx.theme().selection;
        for quad in selection_quads(start, end, bounds, layout.line_height()) {
            window.paint_quad(fill(quad, color));
        }
    }

    fn listen_for_clicks(&self, state: &TextState, hitbox: &Hitbox, handler: ClickHandler, window: &mut Window) {
        let layout = self.styled.layout().clone();
        let ranges: Rc<[_]> = self.clickable.iter().map(|range| self.text.to_display(range)).collect();
        let range_at = Rc::new(move |position: Point<Pixels>| {
            let index = layout.index_for_position(position).ok()?;
            ranges.iter().position(|range| range.contains(&index))
        });
        if hitbox.is_hovered(window) && range_at(window.mouse_position()).is_some() {
            window.set_cursor_style(CursorStyle::PointingHand, hitbox);
        }

        let view = window.current_view();
        window.on_mouse_event({
            let (hitbox, range_at, hovered) = (hitbox.clone(), range_at.clone(), state.hovered.clone());
            move |event: &MouseMoveEvent, phase, window, cx| {
                if phase != DispatchPhase::Bubble {
                    return;
                }
                let range = if hitbox.is_hovered(window) { range_at(event.position) } else { None };
                if hovered.replace(range) != range {
                    cx.notify(view);
                }
            }
        });
        window.on_mouse_event({
            let (hitbox, pressed) = (hitbox.clone(), state.pressed.clone());
            move |event: &MouseDownEvent, phase, window, _| {
                if phase == DispatchPhase::Capture {
                    let ours = event.button == MouseButton::Left && hitbox.is_hovered(window);
                    pressed.set(ours.then_some(event.position));
                }
            }
        });
        window.on_mouse_event({
            let (hitbox, pressed) = (hitbox.clone(), state.pressed.clone());
            move |event: &MouseUpEvent, phase, window, cx| {
                if phase != DispatchPhase::Bubble || event.button != MouseButton::Left {
                    return;
                }
                let Some(start) = pressed.take().filter(|_| hitbox.is_hovered(window)) else { return };
                let travel = (event.position - start).magnitude();
                if travel <= CLICK_SLOP as f64
                    && let Some(range) = range_at(start)
                {
                    handler(range, window, cx);
                }
            }
        });
    }

    fn paint_emoji(&self, bounds: Bounds<Pixels>, window: &mut Window, cx: &mut App) {
        if self.text.emoji.is_empty() {
            return;
        }
        let layout = self.styled.layout().clone();
        // Truncation replaces the end of the text, and with it perhaps some placeholders.
        let shown = window.text_style().text_overflow.is_some().then(|| layout.text());
        for emoji in &self.text.emoji {
            if shown.as_ref().is_some_and(|text| text.get(emoji.display.clone()) != Some(PLACEHOLDER)) {
                break;
            }
            // The position before a placeholder is on the previous line if it starts a new one.
            let Some(right) = layout.position_for_index(emoji.display.end) else { break };
            let Some(line) = layout.line_layout_for_index(emoji.display.end) else { break };
            if right.y + layout.line_height() / 2. > bounds.bottom() {
                break;
            }
            let line = &line.unwrapped_layout;
            let side = (line.font_size * EMOJI_EM).round();
            let baseline = right.y + (layout.line_height() - line.ascent - line.descent) / 2. + line.ascent;
            // Centred on the capitals, but never more than 2 px below the baseline.
            let below = ((side - line.font_size * 0.72) / 2.).round().min(px(2.));
            let left = right.x - (line.font_size * PLACEHOLDER_EM + side) / 2.;
            let origin = point(left.max(bounds.left()), baseline + below - side);
            raster::paint(Bounds::new(origin, size(side, side)), |px| RasterKey::Emoji(emoji.sprite, px), window, cx);
        }
    }
}

fn selection_quads(
    start: Point<Pixels>,
    end: Point<Pixels>,
    bounds: Bounds<Pixels>,
    line_height: Pixels,
) -> Vec<Bounds<Pixels>> {
    let quad = |left, top, right, bottom| Bounds::from_corners(point(left, top), point(right, bottom));
    if start.y == end.y {
        return vec![quad(start.x, start.y, end.x, end.y + line_height)];
    }
    let mut quads = vec![quad(start.x, start.y, bounds.right(), start.y + line_height)];
    if end.y > start.y + line_height {
        quads.push(quad(bounds.left(), start.y + line_height, bounds.right(), end.y));
    }
    quads.push(quad(bounds.left(), end.y, end.x, end.y + line_height));
    quads
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;

    #[test]
    fn offsets_map_across_emoji() {
        let text = InlineText::new("a😀b👍🏽".into());
        assert_eq!(text.display, format!("a{PLACEHOLDER}b{PLACEHOLDER}"));
        let whole = 0..text.source.len();
        assert_eq!(text.to_display(&whole), 0..text.display.len());
        assert_eq!(text.to_source(&(0..text.display.len())), whole);
        // "b" sits after a 4-byte emoji in one text and a 9-byte placeholder in the other.
        assert_eq!(text.to_display(&(5..6)), 10..11);
        assert_eq!(text.to_source(&(10..11)), 5..6);
        // Half of a placeholder still copies a whole emoji.
        assert_eq!(text.to_source(&(4..10)), 1..5);
        assert_eq!(text.to_source(&(1..4)), 1..5);
    }

    #[test]
    fn ordinary_text_is_left_alone() {
        for source in ["plain", "Tiếng Việt có dấu, số 123 #1", "漢字かな", "e\u{302}\u{301}"] {
            let text = InlineText::new(source.into());
            assert!(text.emoji.is_empty());
            assert_eq!(text.display, source);
        }
    }
}
