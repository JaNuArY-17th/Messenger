//! Recent stickers, packs and pack search.
use gpui_kit::component::{
    Icon, IconName, Sizable as _,
    input::{InputEvent, InputState},
};
use messenger_core::model::StickerPack;
use messenger_store::Workspace;
use messenger_ui::{Glyph, glyph};

use super::*;
use crate::composer::widgets::search_field;
use super::custom_studio::CustomStickerStudio;
use messenger_core::custom_stickers::CustomStickerStore;

enum Row {
    Header(&'static str),
    CustomHeader,
    Note(&'static str),
    CreateCustom,
    Pack(StickerPack),
    Tiles(Vec<Tile>),
}

impl Row {
    fn height(&self) -> Pixels {
        match self {
            Self::Header(_) | Self::CustomHeader | Self::Note(_) => px(26.),
            Self::CreateCustom => px(40.),
            Self::Pack(_) => px(48.),
            Self::Tiles(_) => TILE + GAP,
        }
    }
}

pub(crate) struct StickerPicker {
    session: Entity<Session>,
    on_close: OnClose,
    search: Entity<InputState>,
    query: Query,
    pack: Option<StickerPack>,
    showing_all_custom: bool,
    studio: Option<Entity<CustomStickerStudio>>,
    hovered: Option<SharedString>,
    scroll: VirtualListScrollHandle,
    /// Pending search; loading shows until it has run.
    debounce: Option<Task<()>>,
    _subscriptions: Vec<Subscription>,
}

impl StickerPicker {
    pub(crate) fn new(
        workspace: Entity<Workspace>,
        on_close: impl Fn(&mut Window, &mut App) + 'static,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let session = workspace.read(cx).active_session().clone();
        let search = cx.new(|cx| InputState::new(window, cx).placeholder(tr(Key::StickerSearchPlaceholder)));
        let subscriptions = vec![
            cx.observe(&session, |_, _, cx| cx.notify()),
            cx.subscribe(&search, |this, search, event, cx| {
                if matches!(event, InputEvent::Change) {
                    this.query = Query::parse(&search.read(cx).value());
                    this.reload(cx);
                }
            }),
        ];
        search.update(cx, |search, cx| search.focus(window, cx));
        session.update(cx, |session, cx| session.load_stickers(cx));
        Self {
            session,
            on_close: Rc::new(on_close),
            search,
            query: Query::Blank,
            pack: None,
            showing_all_custom: false,
            studio: None,
            hovered: None,
            scroll: VirtualListScrollHandle::new(),
            debounce: None,
            _subscriptions: subscriptions,
        }
    }

    /// Fetches what the current query and pack need.
    fn reload(&mut self, cx: &mut Context<Self>) {
        self.debounce = None;
        self.scroll = VirtualListScrollHandle::new();
        match (&self.query, &self.pack) {
            (Query::Search(term), _) => {
                let term = term.clone();
                self.debounce = Some(cx.spawn(async move |this, cx| {
                    cx.background_executor().timer(SEARCH_DELAY).await;
                    this.update(cx, |this, cx| {
                        this.session.update(cx, |session, cx| session.search_stickers(term, cx));
                        this.debounce = None;
                        cx.notify();
                    })
                    .ok();
                }));
            }
            (Query::Blank, Some(pack)) => {
                let id = pack.id.clone();
                self.session.update(cx, |session, cx| session.load_sticker_pack(id, cx));
            }
            (Query::Blank, None) => self.session.update(cx, |session, cx| session.load_stickers(cx)),
            (Query::TooShort, _) => {}
        }
        cx.notify();
    }

    fn show_pack(&mut self, pack: Option<StickerPack>, cx: &mut Context<Self>) {
        self.pack = pack;
        self.reload(cx);
    }

    fn rows(&self, cx: &App) -> Vec<Row> {
        let session = self.session.read(cx);
        let mut rows = Vec::new();
        if self.showing_all_custom {
            rows.push(Row::CreateCustom);
            let search_term = match &self.query {
                Query::Search(term) => Some(term.to_lowercase()),
                _ => None,
            };
            let custom_tiles: Vec<Tile> = CustomStickerStore::default_location()
                .load_all()
                .into_iter()
                .filter(|sticker| {
                    let Some(term) = &search_term else { return true };
                    sticker.name.to_lowercase().contains(term)
                        || sticker.tags.iter().any(|tag| tag.to_lowercase().contains(term))
                })
                .map(|sticker| Tile {
                    id: format!("custom/{}", sticker.id).into(),
                    url: SharedString::default(),
                    label: sticker.name.clone().into(),
                    fit: Fit::Contain,
                    pick: MediaPick::CustomSticker(sticker),
                })
                .collect();
            rows.extend(tile_rows(custom_tiles).into_iter().map(Row::Tiles));
            return rows;
        }
        if self.query != Query::Blank || self.pack.is_some() {
            if session.media_partial {
                rows.push(Row::Note(tr(Key::StickerSearchPartial)));
            }
            let tiles = session.pack_stickers.iter().map(|sticker| Tile {
                id: format!("pack/{}/{}", sticker.pack_id, sticker.sticker_id).into(),
                url: sticker.url.clone().into(),
                label: if sticker.label.is_empty() {
                    tr(Key::SendSticker).into()
                } else {
                    sticker.label.clone().into()
                },
                fit: Fit::Contain,
                pick: MediaPick::PackSticker(sticker.clone()),
            });
            rows.extend(tile_rows(tiles.collect()).into_iter().map(Row::Tiles));
            return rows;
        }
        rows.push(Row::CustomHeader);
        rows.push(Row::CreateCustom);
        let custom_tiles: Vec<Tile> = CustomStickerStore::default_location()
            .load_all()
            .into_iter()
            .take(3)
            .map(|sticker| Tile {
                id: format!("custom/{}", sticker.id).into(),
                url: SharedString::default(),
                label: sticker.name.clone().into(),
                fit: Fit::Contain,
                pick: MediaPick::CustomSticker(sticker),
            })
            .collect();
        rows.extend(tile_rows(custom_tiles).into_iter().map(Row::Tiles));
        if !session.sticker_packs.is_empty() {
            rows.push(Row::Header(tr(Key::StickerPacksTitle)));
            rows.extend(session.sticker_packs.iter().cloned().map(Row::Pack));
        }
        let recent = session.stickers.iter().filter_map(|sticker| {
            Some(Tile {
                id: format!("recent/{}", sticker.attachment_id).into(),
                url: session.media_url(&sticker.attachment_id)?.into(),
                label: tr(Key::SendSticker).into(),
                fit: Fit::Contain,
                pick: MediaPick::Sticker(sticker.clone()),
            })
        });
        let recent = tile_rows(recent.collect());
        if !recent.is_empty() {
            rows.push(Row::Header(tr(Key::RecentStickersTitle)));
            rows.extend(recent.into_iter().map(Row::Tiles));
        }
        rows
    }

    fn content(&self, cx: &mut Context<Self>) -> AnyElement {
        if self.query == Query::TooShort {
            return message(tr(Key::StickerSearchHint), cx);
        }
        let session = self.session.read(cx);
        let landing = self.query == Query::Blank && self.pack.is_none();
        let has_content = landing && !(session.stickers.is_empty() && session.sticker_packs.is_empty());
        if self.debounce.is_some() || (session.is_loading_media && !has_content) {
            return loading();
        }
        if let Some(error) = session.media_error.clone().filter(|_| !has_content) {
            return failure(error.into(), cx.listener(|this, _, _, cx| this.reload(cx)), cx);
        }
        let rows = self.rows(cx);
        if !rows.iter().any(|row| matches!(row, Row::Pack(_) | Row::Tiles(_))) {
            return message(tr(Key::NoStickersYet), cx);
        }
        let fetcher = self.session.read(cx).media_fetcher();
        row_list(
            "sticker-rows",
            rows,
            Row::height,
            &self.scroll,
            move |this: &mut Self, row, cx| this.render_row(row, &fetcher, cx),
            cx,
        )
    }

    fn render_row(&mut self, row: &Row, fetcher: &MediaFetcher, cx: &mut Context<Self>) -> AnyElement {
        let colors = palette(cx);
        match row {
            Row::Header(text) => {
                note(*text, false, cx).h(row.height()).font_weight(FontWeight::SEMIBOLD).into_any_element()
            }
            Row::CustomHeader => div()
                .w_full()
                .h(row.height())
                .flex()
                .items_center()
                .justify_between()
                .child(note("Nhãn dán của tôi", false, cx).font_weight(FontWeight::SEMIBOLD))
                .child(
                    Button::new("custom-stickers-see-all")
                        .ghost()
                        .label("Xem thêm ›")
                        .on_click(cx.listener(|this, _, _, cx| {
                            this.showing_all_custom = true;
                            this.scroll = VirtualListScrollHandle::new();
                            cx.notify();
                        })),
                )
                .into_any_element(),
            Row::Note(text) => note(*text, false, cx).h(row.height()).into_any_element(),
            Row::CreateCustom => Button::new("open-custom-sticker-studio")
                .ghost()
                .rounded(px(8.))
                .w_full()
                .h(px(36.))
                .label("+ Tạo sticker mới")
                .on_click(cx.listener(|this, _, window, cx| {
                    let picker = cx.entity().downgrade();
                    let session = this.session.clone();
                    let studio = cx.new(|cx| {
                        CustomStickerStudio::new(
                            session,
                            None,
                            move |_, cx| {
                                picker
                                    .update(cx, |this, cx| {
                                        this.studio = None;
                                        cx.notify();
                                    })
                                    .ok();
                            },
                            window,
                            cx,
                        )
                    });
                    this.studio = Some(studio);
                    cx.notify();
                }))
                .into_any_element(),
            Row::Tiles(tiles) => tile_row(self, tiles, fetcher, true, cx).into_any_element(),
            Row::Pack(pack) => {
                let target = pack.clone();
                Button::new(SharedString::from(format!("sticker-pack/{}", pack.id)))
                    .ghost()
                    .rounded(px(8.))
                    .w_full()
                    .h(px(44.))
                    .px_1p5()
                    .accessibility_label(pack.name.clone())
                    .child(
                        div()
                            .w_full()
                            .flex()
                            .items_center()
                            .gap_2p5()
                            .child(
                                div()
                                    .size_8()
                                    .flex_shrink_0()
                                    .flex()
                                    .items_center()
                                    .justify_center()
                                    .rounded(px(8.))
                                    .bg(colors.field)
                                    .child(glyph(Glyph::Sticker, px(18.)).text_color(colors.text_muted)),
                            )
                            .child(div().flex_1().min_w_0().truncate().text_size(px(13.)).child(pack.name.clone()))
                            .child(Icon::from(IconName::ChevronRight).small().text_color(colors.text_muted)),
                    )
                    .on_click(cx.listener(move |this, _, _, cx| this.show_pack(Some(target.clone()), cx)))
                    .into_any_element()
            }
        }
    }
}

impl MediaPicker for StickerPicker {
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

impl Focusable for StickerPicker {
    fn focus_handle(&self, cx: &App) -> FocusHandle {
        self.search.focus_handle(cx)
    }
}

impl Render for StickerPicker {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        if let Some(studio) = &self.studio {
            return studio.clone().into_any_element();
        }
        let heading = if self.showing_all_custom {
            Button::new("custom-stickers-back")
                .ghost()
                .icon(IconName::ChevronLeft)
                .label("Nhãn dán của tôi")
                .on_click(cx.listener(|this, _, _, cx| {
                    this.showing_all_custom = false;
                    this.scroll = VirtualListScrollHandle::new();
                    cx.notify();
                }))
                .into_any_element()
        } else {
            match &self.pack {
                Some(pack) if self.query == Query::Blank => Button::new("sticker-back")
                    .ghost()
                    .icon(IconName::ChevronLeft)
                    .label(pack.name.clone())
                    .tooltip(tr(Key::StickerPacksTitle))
                    .on_click(cx.listener(|this, _, _, cx| this.show_pack(None, cx)))
                    .into_any_element(),
                _ => title(tr(Key::StickersPickerTitle)),
            }
        };
        let search = search_field("sticker-search", &self.search, cx).into_any_element();
        let content = self.content(cx);
        panel("sticker-picker", heading, vec![search], content, &self.on_close, cx).into_any_element()
    }
}
