//! GIFs from the user's conversations and, when enabled, GIPHY search.
use gpui_kit::component::{
    input::{InputEvent, InputState},
    link::Link,
    tab::{Tab, TabBar},
};
use messenger_core::usecase::mentions::fold;
use messenger_store::Workspace;

use super::*;
use crate::composer::widgets::search_field;

pub(crate) struct GifPicker {
    session: Entity<Session>,
    on_close: OnClose,
    search: Entity<InputState>,
    giphy: bool,
    hovered: Option<SharedString>,
    scroll: VirtualListScrollHandle,
    /// Pending GIPHY search; loading shows until it has run.
    debounce: Option<Task<()>>,
    _subscriptions: Vec<Subscription>,
}

impl GifPicker {
    pub(crate) fn new(
        workspace: Entity<Workspace>,
        on_close: impl Fn(&mut Window, &mut App) + 'static,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let session = workspace.read(cx).active_session().clone();
        let search = cx.new(|cx| InputState::new(window, cx).placeholder(tr(Key::GifSearchPlaceholder)));
        let subscriptions = vec![
            cx.observe(&session, |_, _, cx| cx.notify()),
            cx.subscribe(&search, |this, _, event, cx| {
                if matches!(event, InputEvent::Change) {
                    this.search_changed(cx);
                }
            }),
        ];
        search.update(cx, |search, cx| search.focus(window, cx));
        session.update(cx, |session, cx| session.load_gifs(cx));
        Self {
            session,
            on_close: Rc::new(on_close),
            search,
            giphy: false,
            hovered: None,
            scroll: VirtualListScrollHandle::new(),
            debounce: None,
            _subscriptions: subscriptions,
        }
    }

    fn search_changed(&mut self, cx: &mut Context<Self>) {
        self.debounce = None;
        self.scroll = VirtualListScrollHandle::new();
        if self.giphy
            && let Query::Search(term) = Query::parse(&self.search.read(cx).value())
        {
            self.debounce = Some(cx.spawn(async move |this, cx| {
                cx.background_executor().timer(SEARCH_DELAY).await;
                this.update(cx, |this, cx| {
                    this.session.update(cx, |session, cx| session.search_gifs(term, cx));
                    this.debounce = None;
                    cx.notify();
                })
                .ok();
            }));
        }
        cx.notify();
    }

    fn show_giphy(&mut self, giphy: bool, window: &mut Window, cx: &mut Context<Self>) {
        self.giphy = giphy;
        let placeholder = tr(if giphy { Key::GifSearchTitle } else { Key::GifSearchPlaceholder });
        self.search.update(cx, |search, cx| {
            search.set_value("", window, cx);
            search.set_placeholder(placeholder, window, cx);
            search.focus(window, cx);
        });
        self.search_changed(cx);
    }

    fn retry(&mut self, cx: &mut Context<Self>) {
        if self.giphy {
            self.search_changed(cx);
        } else {
            self.session.update(cx, |session, cx| session.load_gifs(cx));
        }
    }

    fn tiles(&self, cx: &App) -> Vec<Tile> {
        let session = self.session.read(cx);
        if self.giphy {
            let gifs = session.remote_gifs.iter().map(|gif| Tile {
                id: format!("giphy/{}", gif.id).into(),
                url: gif.preview_url().into(),
                label: if gif.title.is_empty() { tr(Key::SendGif).into() } else { gif.title.clone().into() },
                fit: Fit::Cover,
                pick: MediaPick::RemoteGif(gif.clone()),
            });
            return gifs.collect();
        }
        let query = fold(&self.search.read(cx).value());
        let gifs = session.recent_gifs.iter().filter(|gif| name_matches(gif.filename.as_deref(), &query));
        gifs.filter_map(|gif| {
            Some(Tile {
                id: format!("gif/{}", gif.attachment_id).into(),
                url: session.media_url(&gif.attachment_id)?.into(),
                label: tr(Key::SendGif).into(),
                fit: Fit::Cover,
                pick: MediaPick::RecentGif(gif.clone()),
            })
        })
        .collect()
    }

    fn content(&self, cx: &mut Context<Self>) -> AnyElement {
        if self.giphy && !matches!(Query::parse(&self.search.read(cx).value()), Query::Search(_)) {
            return message(tr(Key::StickerSearchHint), cx);
        }
        let session = self.session.read(cx);
        let has_recent = !self.giphy && !session.recent_gifs.is_empty();
        if self.debounce.is_some() || (session.is_loading_media && !has_recent) {
            return loading();
        }
        if let Some(error) = session.media_error.clone().filter(|_| !has_recent) {
            return failure(error.into(), cx.listener(|this, _, _, cx| this.retry(cx)), cx);
        }
        let tiles = self.tiles(cx);
        if tiles.is_empty() {
            return message(tr(Key::NoGifsYet), cx);
        }
        let fetcher = self.session.read(cx).media_fetcher();
        row_list(
            "gif-rows",
            tile_rows(tiles),
            |_| TILE + GAP,
            &self.scroll,
            move |this: &mut Self, tiles, cx| tile_row(this, tiles, &fetcher, false, cx).into_any_element(),
            cx,
        )
    }
}

fn name_matches(name: Option<&str>, folded_query: &str) -> bool {
    folded_query.is_empty() || name.is_some_and(|name| fold(name).contains(folded_query))
}

impl MediaPicker for GifPicker {
    fn session(&self) -> &Entity<Session> {
        &self.session
    }
    fn on_close(&self) -> &OnClose {
        &self.on_close
    }
    fn hovered(&mut self) -> &mut Option<SharedString> {
        &mut self.hovered
    }
}

impl Focusable for GifPicker {
    fn focus_handle(&self, cx: &App) -> FocusHandle {
        self.search.focus_handle(cx)
    }
}

impl Render for GifPicker {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let mut controls = Vec::new();
        if self.session.read(cx).giphy_enabled {
            controls.push(
                TabBar::new("gif-source")
                    .segmented()
                    .w_full()
                    .selected_index(usize::from(self.giphy))
                    .child(Tab::new().flex_1().label(tr(Key::RecentGifsTitle)))
                    .child(Tab::new().flex_1().label("GIPHY"))
                    .on_click(cx.listener(|this, ix: &usize, window, cx| this.show_giphy(*ix == 1, window, cx)))
                    .into_any_element(),
            );
        }
        controls.push(search_field("gif-search", &self.search, cx).into_any_element());
        let content = self.content(cx);
        panel("gif-picker", title(tr(Key::GifsPickerTitle)), controls, content, &self.on_close, cx).children(
            self.giphy
                .then(|| Link::new("giphy-link").href("https://giphy.com").text_size(px(11.)).child("Powered by GIPHY")),
        )
    }
}

#[cfg(test)]
mod tests {
    use super::name_matches;

    #[test]
    fn recent_gifs_filter_by_file_name() {
        assert!(name_matches(None, ""));
        assert!(name_matches(Some("Mèo-NGỦ.gif"), "meo-ngu"));
        assert!(!name_matches(Some("dog.gif"), "meo"));
        assert!(!name_matches(None, "meo"));
    }
}
