//! Sticker and GIF pickers shown above the composer.
pub(crate) mod custom_render;
mod custom_studio;
mod gif;
mod sticker;

pub(crate) use gif::GifPicker;
pub(crate) use sticker::StickerPicker;

use std::{rc::Rc, time::Duration};

use gpui_kit::base::{VirtualListScrollHandle, v_virtual_list};
use gpui_kit::component::{
    button::{Button, ButtonVariants as _},
    scroll::ScrollableElement as _,
    spinner::Spinner,
};
use gpui_kit::*;
use messenger_core::l10n::{Key, tr};
use messenger_store::{MediaPick, Session, media::MediaFetcher};
use messenger_ui::{MediaImage, palette};

use super::widgets::{close_button, note};

const WIDTH: Pixels = px(332.);
const CONTENT_HEIGHT: Pixels = px(280.);
const TILE: Pixels = px(72.);
const GAP: Pixels = px(8.);
const COLUMNS: usize = 4;
const MIN_QUERY: usize = 2;
const SEARCH_DELAY: Duration = Duration::from_millis(500);

type OnClose = Rc<dyn Fn(&mut Window, &mut App)>;

/// How a tile image fits its square.
#[derive(Clone, Copy)]
enum Fit {
    Contain,
    Cover,
}

impl Fit {
    fn object(self) -> ObjectFit {
        match self {
            Self::Contain => ObjectFit::Contain,
            Self::Cover => ObjectFit::Cover,
        }
    }
}

/// A sticker or GIF in the grid.
#[derive(Clone)]
struct Tile {
    id: SharedString,
    url: SharedString,
    label: SharedString,
    fit: Fit,
    pick: MediaPick,
}

/// What a search box asks for.
#[derive(Debug, PartialEq)]
enum Query {
    Blank,
    TooShort,
    Search(String),
}

impl Query {
    fn parse(text: &str) -> Self {
        let text = text.trim();
        match text.chars().count() {
            0 => Self::Blank,
            count if count < MIN_QUERY => Self::TooShort,
            _ => Self::Search(text.chars().take(50).collect()),
        }
    }
}

/// What the shared grid needs from a picker.
trait MediaPicker: Render {
    fn session(&self) -> &Entity<Session>;
    fn on_close(&self) -> &OnClose;
    fn hovered(&mut self) -> &mut Option<SharedString>;
}

/// One grid row. Stickers play only under the pointer; GIFs always play.
fn tile_row<P: MediaPicker>(
    picker: &mut P,
    tiles: &[Tile],
    fetcher: &MediaFetcher,
    play_on_hover: bool,
    cx: &mut Context<P>,
) -> Div {
    div().w_full().h(TILE + GAP).pb(GAP).grid().grid_cols(COLUMNS as u16).gap(GAP).children(tiles.iter().map(|tile| {
        let id = tile.id.clone();
        let pick = tile.pick.clone();
        Button::new(tile.id.clone())
            .ghost()
            .rounded(px(12.))
            .p_0()
            .w_full()
            .h(TILE)
            .accessibility_label(tile.label.clone())
            .child(
                MediaImage::new(tile.url.clone(), fetcher.clone())
                    .fit(tile.fit.object())
                    .animate(!play_on_hover || picker.hovered().as_ref() == Some(&tile.id))
                    .size_full()
                    .rounded(px(12.)),
            )
            .on_hover(cx.listener(move |this, hovered: &bool, _, cx| {
                let current = this.hovered();
                if *hovered {
                    *current = Some(id.clone());
                } else if current.as_ref() == Some(&id) {
                    *current = None;
                }
                cx.notify();
            }))
            .on_click(cx.listener(move |this, _, window, cx| {
                this.session().update(cx, |session, cx| session.send_media(pick.clone(), cx));
                let on_close = this.on_close().clone();
                // Deferred so the callback may drop this picker.
                window.defer(cx, move |window, cx| on_close(window, cx));
            }))
    }))
}

/// Virtualised rows with a scrollbar, filling the content area.
fn row_list<P: Render, R: 'static>(
    id: &'static str,
    rows: Vec<R>,
    height: impl Fn(&R) -> Pixels,
    scroll: &VirtualListScrollHandle,
    render: impl Fn(&mut P, &R, &mut Context<P>) -> AnyElement + 'static,
    cx: &mut Context<P>,
) -> AnyElement {
    let sizes = Rc::new(rows.iter().map(|row| size(px(0.), height(row))).collect::<Vec<_>>());
    div()
        .relative()
        .size_full()
        .child(
            v_virtual_list(cx.entity(), id, sizes, move |this, range, _, cx| {
                rows[range].iter().map(|row| div().w_full().pr_2().child(render(this, row, cx))).collect()
            })
            .track_scroll(scroll),
        )
        .vertical_scrollbar(scroll)
        .into_any_element()
}

fn loading() -> AnyElement {
    div().size_full().flex().items_center().justify_center().child(Spinner::new()).into_any_element()
}

fn message(text: impl Into<SharedString>, cx: &App) -> AnyElement {
    note(text, false, cx).into_any_element()
}

fn failure(
    error: SharedString,
    retry: impl Fn(&ClickEvent, &mut Window, &mut App) + 'static,
    cx: &App,
) -> AnyElement {
    div()
        .flex()
        .flex_col()
        .items_start()
        .gap_2()
        .child(note(error, false, cx))
        .child(Button::new("media-retry").outline().label(tr(Key::Retry)).on_click(retry))
        .into_any_element()
}

/// Picker frame: heading row, controls, fixed-height content.
fn panel(
    id: &'static str,
    heading: AnyElement,
    controls: Vec<AnyElement>,
    content: AnyElement,
    on_close: &OnClose,
    cx: &App,
) -> Stateful<Div> {
    let on_close = on_close.clone();
    div()
        .id(id)
        .w(WIDTH)
        .p_3p5()
        .flex()
        .flex_col()
        .gap_2p5()
        .text_color(palette(cx).text)
        .child(
            div()
                .flex()
                .items_center()
                .justify_between()
                .child(heading)
                .child(close_button("media-close", cx).on_click(move |_, window, cx| on_close(window, cx))),
        )
        .children(controls)
        .child(div().h(CONTENT_HEIGHT).child(content))
}

fn title(text: &'static str) -> AnyElement {
    div().text_size(px(15.)).font_weight(FontWeight::SEMIBOLD).child(text).into_any_element()
}

/// Splits tiles into grid rows.
fn tile_rows(tiles: Vec<Tile>) -> Vec<Vec<Tile>> {
    tiles.chunks(COLUMNS).map(<[Tile]>::to_vec).collect()
}

#[cfg(test)]
mod tests {
    use super::Query;

    #[test]
    fn searches_need_two_characters() {
        assert_eq!(Query::parse("  "), Query::Blank);
        assert_eq!(Query::parse(" ê "), Query::TooShort);
        assert_eq!(Query::parse(" mè "), Query::Search("mè".into()));
        assert_eq!(Query::parse(&"a".repeat(80)), Query::Search("a".repeat(50)));
    }
}
