//! Emoji browser with search, groups, recents and skin tones.
mod catalog;

use std::{cell::Cell, ops::Range, rc::Rc, time::Duration};

use gpui_kit::base::{ElementExt as _, VirtualListScrollHandle, v_virtual_list};
use gpui_kit::component::{
    Selectable as _,
    button::{Button, ButtonVariants as _},
    input::{Escape, InputEvent, InputState},
    scroll::ScrollableElement as _,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::language;
use messenger_store::Settings;
use messenger_ui::{emoji_image, palette};

use super::widgets::{note, search_field};
use catalog::{Row, categories, remember, rows};

const WIDTH: Pixels = px(322.);
const GRID_HEIGHT: Pixels = px(330.);
const CELL_HEIGHT: Pixels = px(36.);
const CELL_GAP: Pixels = px(3.);
const LONG_PRESS: Duration = Duration::from_millis(320);
const TONE_CELL: f32 = 38.;
const TONE_PADDING: f32 = 6.;

type OnPick = Rc<dyn Fn(&str, &mut Window, &mut App)>;

struct TonePanel {
    options: Vec<&'static str>,
    /// Top-left corner inside the grid.
    origin: Point<Pixels>,
}

/// Content of an emoji popover. The owner decides where it floats and when it closes.
pub struct EmojiPicker {
    on_pick: OnPick,
    search: Entity<InputState>,
    category: &'static str,
    rows: Rc<Vec<Row>>,
    sizes: Rc<Vec<Size<Pixels>>>,
    scroll: VirtualListScrollHandle,
    grid: Rc<Cell<Bounds<Pixels>>>,
    tones: Option<TonePanel>,
    /// Waits for a held mouse button; dropping it cancels the long press.
    press: Option<Task<()>>,
    _subscriptions: Vec<Subscription>,
}

impl EmojiPicker {
    /// `on_pick` receives the emoji with the chosen skin tone applied.
    pub fn new(
        on_pick: impl Fn(&str, &mut Window, &mut App) + 'static,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let search = cx.new(|cx| {
            InputState::new(window, cx).placeholder(language().pick("Tìm kiếm biểu tượng cảm xúc", "Search emoji"))
        });
        let subscriptions = vec![
            cx.subscribe_in(&search, window, |this, _, event, window, cx| match event {
                InputEvent::Change => {
                    this.tones = None;
                    this.reload(cx);
                    this.scroll.scroll_to_item(0, ScrollStrategy::Top);
                }
                InputEvent::PressEnter { .. } => {
                    if !this.search.read(cx).value().trim().is_empty()
                        && let Some(cell) = this.rows.iter().find_map(Row::first)
                    {
                        this.pick(cell.emoji.clone(), window, cx);
                    }
                }
                _ => {}
            }),
            cx.observe_global::<Settings>(|this, cx| this.reload(cx)),
        ];
        let mut this = Self {
            on_pick: Rc::new(on_pick),
            search,
            category: categories()[0].name,
            rows: Rc::default(),
            sizes: Rc::default(),
            scroll: VirtualListScrollHandle::new(),
            grid: Rc::default(),
            tones: None,
            press: None,
            _subscriptions: subscriptions,
        };
        this.reload(cx);
        this
    }

    pub(crate) fn focus_search(&self, window: &mut Window, cx: &mut Context<Self>) {
        self.search.update(cx, |search, cx| search.focus(window, cx));
    }

    fn reload(&mut self, cx: &mut Context<Self>) {
        let rows = rows(&self.search.read(cx).value(), &Settings::get(cx).recent_emoji);
        self.sizes = Rc::new(rows.iter().map(|row| size(px(0.), row_height(row))).collect());
        self.rows = Rc::new(rows);
        cx.notify();
    }

    fn pick(&mut self, emoji: SharedString, window: &mut Window, cx: &mut Context<Self>) {
        self.tones = None;
        cx.notify();
        let on_pick = self.on_pick.clone();
        // Deferred so the callback may close or update this picker.
        window.defer(cx, move |window, cx| {
            Settings::update(cx, |settings| remember(&mut settings.recent_emoji, &emoji));
            on_pick(&emoji, window, cx);
        });
    }

    fn open_tones(&mut self, options: Vec<&'static str>, at: Point<Pixels>, cx: &mut Context<Self>) {
        self.press = None;
        let grid = self.grid.get();
        let width = px(options.len() as f32 * TONE_CELL + 2. * TONE_PADDING);
        let height = px(TONE_CELL + 2. * TONE_PADDING);
        let clamp = |center: Pixels, length: Pixels, available: Pixels| {
            (center - length / 2.).min(available - length - px(8.)).max(px(8.))
        };
        let at = at - grid.origin;
        self.tones = Some(TonePanel {
            options,
            origin: point(clamp(at.x, width, grid.size.width), clamp(at.y, height, grid.size.height)),
        });
        cx.notify();
    }

    fn render_rows(&mut self, range: Range<usize>, cx: &mut Context<Self>) -> Vec<Div> {
        let colors = palette(cx);
        let rows = self.rows.clone();
        rows[range]
            .iter()
            .map(|row| match row {
                Row::Header { title, .. } => div()
                    .w_full()
                    .h(row_height(row))
                    .px_3p5()
                    .flex()
                    .items_end()
                    .pb_1p5()
                    .text_size(px(12.5))
                    .font_weight(FontWeight::MEDIUM)
                    .text_color(colors.text_muted)
                    .child(*title),
                Row::Cells { section, cells } => div()
                    .w_full()
                    .h(row_height(row))
                    .px_3()
                    .grid()
                    .grid_cols(catalog::COLUMNS as u16)
                    .gap(CELL_GAP)
                    .children(cells.iter().map(|cell| self.render_cell(section, cell, cx))),
            })
            .collect()
    }

    fn render_cell(&self, section: &'static str, cell: &catalog::Cell, cx: &mut Context<Self>) -> Button {
        let emoji = cell.emoji.clone();
        let button = Button::new(SharedString::from(format!("{section}/{emoji}")))
            .ghost()
            .rounded(px(8.))
            .p_0()
            .w_full()
            .h(CELL_HEIGHT)
            .tooltip(cell.name)
            .child(emoji_image(&cell.emoji, px(25.)))
            .on_click(cx.listener(move |this, _, window, cx| {
                // The release that ends a long press is not a pick.
                if this.tones.is_none() {
                    this.press = None;
                    this.pick(emoji.clone(), window, cx);
                }
            }));
        if cell.tones.is_empty() {
            return button;
        }
        let held = cell.tone_options();
        let clicked = held.clone();
        button
            .on_mouse_down(
                MouseButton::Left,
                cx.listener(move |this, event: &MouseDownEvent, _, cx| {
                    let (options, at) = (held.clone(), event.position);
                    this.press = Some(cx.spawn(async move |this, cx| {
                        cx.background_executor().timer(LONG_PRESS).await;
                        this.update(cx, |this, cx| this.open_tones(options, at, cx)).ok();
                    }));
                }),
            )
            .on_mouse_down(
                MouseButton::Right,
                cx.listener(move |this, event: &MouseDownEvent, _, cx| {
                    this.open_tones(clicked.clone(), event.position, cx);
                }),
            )
    }

    fn render_tones(&self, panel: &TonePanel, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        div()
            .id("tone-scrim")
            .absolute()
            .inset_0()
            .occlude()
            .bg(colors.scrim)
            .on_click(cx.listener(|this, _, _, cx| {
                this.tones = None;
                cx.notify();
            }))
            .child(
                div()
                    .id("tones")
                    .absolute()
                    .left(panel.origin.x)
                    .top(panel.origin.y)
                    .occlude()
                    .flex()
                    .p(px(TONE_PADDING))
                    .rounded(px(10.))
                    .bg(colors.overlay)
                    .border_1()
                    .border_color(colors.panel_border)
                    .shadow_lg()
                    .children(panel.options.iter().map(|&emoji| {
                        Button::new(SharedString::from(format!("tone/{emoji}")))
                            .ghost()
                            .rounded(px(8.))
                            .p_0()
                            .size(px(TONE_CELL))
                            .accessibility_label(emoji)
                            .child(emoji_image(emoji, px(28.)))
                            .on_click(cx.listener(move |this, _, window, cx| this.pick(emoji.into(), window, cx)))
                    })),
            )
    }

    fn render_categories(&self, cx: &mut Context<Self>) -> impl IntoElement {
        div().flex().h(px(38.)).px_1().items_center().border_t_1().border_color(palette(cx).panel_border).children(
            categories().iter().map(|category| {
                let name = category.name;
                Button::new(name)
                    .ghost()
                    .rounded(px(8.))
                    .p_0()
                    .flex_1()
                    .h(px(30.))
                    .selected(self.category == name)
                    .tooltip(category.title())
                    .child(emoji_image(category.icon, px(18.)))
                    .on_click(cx.listener(move |this, _, window, cx| {
                        this.category = name;
                        this.tones = None;
                        if !this.search.read(cx).value().is_empty() {
                            this.search.update(cx, |search, cx| search.set_value("", window, cx));
                            this.reload(cx);
                        }
                        if let Some(ix) = this.rows.iter().position(|row| row.is_header_of(name)) {
                            this.scroll.scroll_to_item(ix, ScrollStrategy::Top);
                        }
                        cx.notify();
                    }))
            }),
        )
    }
}

fn row_height(row: &Row) -> Pixels {
    match row {
        Row::Header { .. } => px(30.),
        Row::Cells { .. } => CELL_HEIGHT + CELL_GAP,
    }
}

impl Focusable for EmojiPicker {
    fn focus_handle(&self, cx: &App) -> FocusHandle {
        self.search.focus_handle(cx)
    }
}

impl Render for EmojiPicker {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let grid = self.grid.clone();
        div()
            .id("emoji-picker")
            .w(WIDTH)
            .flex()
            .flex_col()
            .text_color(palette(cx).text)
            .capture_action(cx.listener(|this, _: &Escape, _, cx| {
                if this.tones.take().is_some() {
                    cx.stop_propagation();
                    cx.notify();
                }
            }))
            .on_mouse_up(MouseButton::Left, cx.listener(|this, _, _, _| this.press = None))
            .on_mouse_up_out(MouseButton::Left, cx.listener(|this, _, _, _| this.press = None))
            .child(div().p_3().pb_2().child(search_field("emoji-search", &self.search, cx)))
            .child(
                div()
                    .relative()
                    .h(GRID_HEIGHT)
                    .on_prepaint(move |bounds, _, _| grid.set(bounds))
                    .map(|this| {
                        if self.rows.is_empty() {
                            let text = language().pick("Không tìm thấy biểu tượng nào", "No emoji found");
                            return this.child(note(text, false, cx).px_3p5().py_2());
                        }
                        this.child(
                            v_virtual_list(cx.entity(), "emoji-grid", self.sizes.clone(), |this, range, _, cx| {
                                this.render_rows(range, cx)
                            })
                            .track_scroll(&self.scroll),
                        )
                        .vertical_scrollbar(&self.scroll)
                    })
                    .when_some(self.tones.as_ref(), |this, panel| this.child(self.render_tones(panel, cx))),
            )
            .child(self.render_categories(cx))
    }
}

#[cfg(test)]
mod tests {
    use std::{cell::RefCell, rc::Rc};

    use gpui_kit::test::TestWindowExt;
    use gpui_kit::{AppContext, TestAppContext, WindowOptions};
    use messenger_store::Settings;

    use super::EmojiPicker;

    #[gpui_kit::test]
    async fn enter_picks_the_first_match_and_remembers_it(cx: &mut TestAppContext) {
        let picked = Rc::new(RefCell::new(Vec::<String>::new()));
        let log = picked.clone();
        cx.update(|cx| {
            gpui_kit::init(cx);
            cx.set_global(Settings::default());
            messenger_ui::init(cx);
            Settings::update(cx, |settings| settings.recent_emoji.clear());
        });
        let (handle, picker) = cx
            .update(|cx| {
                gpui_kit::open_window(WindowOptions::default(), cx, |window, cx| {
                    cx.new(|cx| EmojiPicker::new(move |e, _, _| log.borrow_mut().push(e.into()), window, cx))
                })
            })
            .await
            .unwrap();
        cx.update_window(handle.into(), |_, window, cx| {
            picker.update(cx, |picker, cx| picker.focus_search(window, cx));
            window.render_frame(cx);
            window.input("grinning face", cx);
        })
        .unwrap();
        cx.run_until_parked();
        cx.update_window(handle.into(), |_, window, cx| window.press("enter", cx)).unwrap();
        cx.run_until_parked();
        assert_eq!(*picked.borrow(), ["😀"]);
        cx.update(|cx| assert_eq!(Settings::get(cx).recent_emoji, ["😀"]));
    }
}
