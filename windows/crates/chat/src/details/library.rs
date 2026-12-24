//! Shared photos, videos, links and files of the open conversation, grouped by month.
use std::path::PathBuf;

use gpui_kit::component::{
    Disableable as _, Icon, IconName, Sizable as _,
    button::{Button, ButtonVariants as _},
    h_flex,
    tab::{Tab, TabBar},
    v_flex,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::dates;
use messenger_core::l10n::{Key, language, tr};
use messenger_core::model::MessageAttachment;
use messenger_core::usecase::files::attachment_file_name;
use messenger_store::{Overlay, Session, Workspace};
use messenger_ui::{Glyph, MediaImage, glyph, media_bytes, palette};

use super::history::{MediaFilter, SharedHistory, SharedItem, SharedTab, url_host};
use super::{spinner, text};
use crate::composer::widgets::note;

const TILES_PER_ROW: usize = 3;

impl SharedTab {
    pub fn title(self) -> &'static str {
        match self {
            Self::Media => text("Ảnh và video", "Media"),
            Self::Links => text("Liên kết", "Links"),
            Self::Files => text("Tệp", "Files"),
        }
    }

    pub fn icon(self) -> Glyph {
        match self {
            Self::Media => Glyph::Gallery,
            Self::Links => Glyph::Link,
            Self::Files => Glyph::FileSend,
        }
    }
}

/// Emitted when the user leaves the library.
pub struct Back;

/// A line of the virtual list. Numbers index `SharedHistory::items`.
#[derive(Clone, Debug, PartialEq)]
enum Row {
    Month(String),
    Tiles(Vec<usize>),
    Entry(usize),
    /// Progress, retry or empty message.
    Footer,
}

pub struct SharedLibrary {
    workspace: Entity<Workspace>,
    session: Entity<Session>,
    tab: SharedTab,
    filter: Option<MediaFilter>,
    history: SharedHistory,
    rows: Vec<Row>,
    /// One per tab, so each keeps its scroll position.
    lists: [ListState; 3],
    load: Option<Task<()>>,
    /// Item being saved to disk.
    saving: Option<String>,
    save_error: Option<SharedString>,
    focus: FocusHandle,
}

impl EventEmitter<Back> for SharedLibrary {}

impl SharedLibrary {
    pub fn new(
        workspace: Entity<Workspace>,
        session: Entity<Session>,
        tab: SharedTab,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let focus = cx.focus_handle();
        focus.focus(window, cx);
        let rows = vec![Row::Footer];
        Self {
            workspace,
            session,
            tab,
            filter: None,
            history: SharedHistory::default(),
            lists: std::array::from_fn(|_| ListState::new(rows.len(), ListAlignment::Top, px(200.))),
            rows,
            load: None,
            saving: None,
            save_error: None,
            focus,
        }
    }

    fn list(&self) -> &ListState {
        &self.lists[self.tab as usize]
    }

    fn show(&mut self, tab: SharedTab, filter: Option<MediaFilter>, cx: &mut Context<Self>) {
        let same_tab = tab == self.tab;
        (self.tab, self.filter) = (tab, filter);
        // The running load may be looking for another kind of item.
        self.load = None;
        self.rows = rows(&self.history.items, tab, filter);
        let (list, count) = (self.list(), self.rows.len());
        if same_tab {
            list.reset(count);
        } else {
            // Keeps the position; items may have been added while the tab was hidden.
            let kept = list.item_count().min(count) - 1;
            list.splice(kept..list.item_count(), count - kept);
            list.remeasure();
        }
        cx.notify();
    }

    fn refresh_rows(&mut self, cx: &mut Context<Self>) {
        let rows = rows(&self.history.items, self.tab, self.filter);
        // The footer is always replaced, because its height depends on the load state.
        let kept = self.rows.iter().zip(&rows).take_while(|(old, new)| old == new && **old != Row::Footer).count();
        self.list().splice(kept..self.rows.len(), rows.len() - kept);
        self.rows = rows;
        cx.notify();
    }

    /// Reads older pages until something matches the current tab.
    fn load(&mut self, cx: &mut Context<Self>) {
        if self.load.is_some() {
            return;
        }
        self.history.begin();
        let (tab, filter) = (self.tab, self.filter);
        self.load = Some(cx.spawn(async move |this, cx| {
            loop {
                let next = this.update(cx, |this, cx| {
                    let before = this.history.next_page()?;
                    let page = this.session.read(cx).shared_page(before.clone(), cx);
                    Some((before, page))
                });
                let Ok(Some((before, page))) = next else { break };
                let page = page.await;
                let more = this.update(cx, |this, cx| {
                    let more = match page {
                        Ok(page) => this.history.accept(&before, page, tab, filter),
                        Err(_) => {
                            this.history.failed = true;
                            false
                        }
                    };
                    this.refresh_rows(cx);
                    more
                });
                if !more.unwrap_or(false) {
                    break;
                }
            }
            let _ = this.update(cx, |this, cx| {
                this.load = None;
                this.refresh_rows(cx);
            });
        }));
        cx.notify();
    }

    fn open(&mut self, item: &SharedItem, cx: &mut Context<Self>) {
        let attachment = &item.attachment;
        match attachment.kind.as_str() {
            "link" if url_host(&attachment.url).is_some() => cx.open_url(&attachment.url),
            "image" => {
                let photo = Overlay::Photo { url: attachment.url.clone(), message_id: item.message_id.clone() };
                self.workspace.update(cx, |workspace, cx| workspace.open_overlay(photo, cx));
            }
            "video" | "file" => self.save(item, cx),
            _ => {}
        }
    }

    /// Saves to a path the user picks, then shows the file in Explorer.
    fn save(&mut self, item: &SharedItem, cx: &mut Context<Self>) {
        if self.saving.is_some() {
            return;
        }
        self.saving = Some(item.id.clone());
        self.save_error = None;
        let url: SharedString = item.attachment.url.clone().into();
        let fetcher = self.session.read(cx).media_fetcher();
        let path = cx.prompt_for_new_path(&downloads_dir(), Some(&suggested_name(&item.attachment)));
        cx.spawn(async move |this, cx| {
            let result = async {
                let Some(path) = path.await?? else { return anyhow::Ok(None) };
                let bytes = cx.update(|cx| media_bytes(url, fetcher, cx)).await?;
                let target = path.clone();
                cx.background_spawn(async move { std::fs::write(target, bytes.as_slice()) }).await?;
                Ok(Some(path))
            }
            .await;
            let _ = this.update(cx, |this, cx| {
                this.saving = None;
                match result {
                    Ok(Some(path)) => cx.reveal_path(&path),
                    Ok(None) => {}
                    Err(_) => {
                        this.save_error = Some(
                            text("Không lưu được tệp. Hãy thử lại.", "Couldn’t save the file. Try again.").into(),
                        );
                    }
                }
                cx.notify();
            });
        })
        .detach();
        cx.notify();
    }

    fn row(&mut self, index: usize, cx: &mut Context<Self>) -> AnyElement {
        match self.rows.get(index).cloned() {
            Some(Row::Month(title)) => div()
                .py(px(6.))
                .text_size(px(14.))
                .font_weight(FontWeight::SEMIBOLD)
                .child(title)
                .into_any_element(),
            Some(Row::Tiles(indexes)) => h_flex()
                .gap(px(4.))
                .pb(px(4.))
                .children(indexes.iter().map(|index| self.tile(&self.history.items[*index], cx)))
                // Keeps a short last row aligned with the columns above.
                .children((indexes.len()..TILES_PER_ROW).map(|_| div().flex_1()))
                .into_any_element(),
            Some(Row::Entry(index)) => self.entry(&self.history.items[index], cx),
            Some(Row::Footer) => self.footer(cx),
            None => Empty.into_any_element(),
        }
    }

    fn tile(&self, item: &SharedItem, cx: &mut Context<Self>) -> AnyElement {
        let colors = palette(cx);
        let attachment = &item.attachment;
        let is_video = attachment.kind == "video";
        let preview = if is_video { attachment.preview_url.clone().unwrap_or_default() } else { attachment.url.clone() };
        let unavailable = attachment.url.is_empty();
        let saving = self.saving.as_ref() == Some(&item.id);
        let label = if is_video { text("Lưu video", "Save video") } else { text("Mở ảnh", "Open photo") };
        let clicked = item.clone();
        Button::new(SharedString::from(item.id.clone()))
            .ghost()
            .p_0()
            .flex_1()
            .aspect_square()
            .rounded(px(4.))
            .bg(colors.field)
            .accessibility_label(label)
            .disabled(unavailable)
            .on_click(cx.listener(move |this, _, _, cx| this.open(&clicked, cx)))
            .child(
                div()
                    .relative()
                    .size_full()
                    .flex()
                    .items_center()
                    .justify_center()
                    .when(!preview.is_empty(), |this| {
                        let fetcher = self.session.read(cx).media_fetcher();
                        this.child(
                            div()
                                .absolute()
                                .inset_0()
                                .child(MediaImage::new(preview, fetcher).animate(false).size_full().rounded(px(4.))),
                        )
                    })
                    .when(saving, |this| this.child(spinner()))
                    .when(is_video && !saving, |this| {
                        this.child(Icon::new(IconName::Play).with_size(px(24.)).text_color(white()))
                    })
                    .when(unavailable, |this| {
                        this.child(glyph(Glyph::DangerTriangle, px(16.)).text_color(colors.text_muted))
                    }),
            )
            .into_any_element()
    }

    fn entry(&self, item: &SharedItem, cx: &mut Context<Self>) -> AnyElement {
        let colors = palette(cx);
        let attachment = &item.attachment;
        let is_link = attachment.kind == "link";
        let title = attachment.title.clone().filter(|title| !title.is_empty()).unwrap_or_else(|| {
            if is_link { attachment.url.clone() } else { tr(Key::AttachmentLabel).to_owned() }
        });
        let detail = if attachment.url.is_empty() {
            Some(text("Không khả dụng", "Unavailable").to_owned())
        } else if let Some(size) = attachment.file_size {
            Some(format_size(size))
        } else {
            url_host(&attachment.url).filter(|_| is_link).map(str::to_owned)
        };
        let saving = self.saving.as_ref() == Some(&item.id);
        let clicked = item.clone();
        Button::new(SharedString::from(item.id.clone()))
            .ghost()
            .w_full()
            .h(px(52.))
            .px_2()
            .rounded(px(9.))
            .accessibility_label(title.clone())
            .disabled(attachment.url.is_empty())
            .on_click(cx.listener(move |this, _, _, cx| this.open(&clicked, cx)))
            .child(
                h_flex()
                    .w_full()
                    .gap(px(10.))
                    .text_size(px(13.))
                    .text_color(colors.text)
                    .child(glyph(self.tab.icon(), px(16.)).flex_none().text_color(colors.accent))
                    .child(
                        v_flex().flex_1().min_w_0().items_start().child(div().w_full().truncate().child(title)).children(
                            detail.map(|detail| note(detail, false, cx).w_full().truncate()),
                        ),
                    )
                    .when(saving, |this| this.child(spinner())),
            )
            .into_any_element()
    }

    fn footer(&mut self, cx: &mut Context<Self>) -> AnyElement {
        let button = |id: &'static str, label: &'static str| Button::new(id).ghost().small().label(label);
        if self.history.restore {
            return button("shared-restore", tr(Key::RestoreEncrypted))
                .on_click(cx.listener(|this, _, _, cx| {
                    this.workspace.update(cx, |workspace, cx| workspace.open_overlay(Overlay::Restore, cx));
                }))
                .into_any_element();
        }
        if self.load.is_none() && (self.history.failed || self.history.paused) {
            let label = if self.history.failed {
                text("Tải lỗi · Thử lại", "Load failed · Retry")
            } else {
                text("Tiếp tục tìm", "Keep looking")
            };
            return button("shared-more", label).on_click(cx.listener(|this, _, _, cx| this.load(cx))).into_any_element();
        }
        if self.load.is_some() || self.history.can_load() {
            // The footer came into view, so the next page is wanted. Not during layout, though.
            if self.load.is_none() {
                let this = cx.weak_entity();
                cx.defer(move |cx| {
                    let _ = this.update(cx, |this, cx| this.load(cx));
                });
            }
            return spinner().into_any_element();
        }
        if self.rows.len() == 1 {
            return note(tr(Key::NoSharedMedia), false, cx).py_2().into_any_element();
        }
        Empty.into_any_element()
    }
}

impl Render for SharedLibrary {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        let filters = [
            (MediaFilter::Photos, "shared-photos", text("Ảnh", "Photos")),
            (MediaFilter::Videos, "shared-videos", text("Video", "Videos")),
        ];
        v_flex()
            .id("shared-library")
            .track_focus(&self.focus)
            .on_key_down(cx.listener(|_, event: &KeyDownEvent, _, cx| {
                if event.keystroke.key == "escape" {
                    cx.stop_propagation();
                    cx.emit(Back);
                }
            }))
            .size_full()
            .gap(px(10.))
            .p(px(14.))
            .text_size(px(13.))
            .font_weight(FontWeight::MEDIUM)
            .child(
                h_flex()
                    .flex_none()
                    .gap_2()
                    .child(
                        Button::new("shared-back")
                            .ghost()
                            .icon(IconName::ArrowLeft)
                            .accessibility_label(text("Quay lại", "Back"))
                            .on_click(cx.listener(|_, _, _, cx| cx.emit(Back))),
                    )
                    .child(
                        div().text_size(px(15.)).font_weight(FontWeight::SEMIBOLD).child(tr(Key::MediaSection)),
                    ),
            )
            .child(
                TabBar::new("shared-tabs")
                    .underline()
                    .flex_none()
                    .selected_index(self.tab as usize)
                    .children(SharedTab::ALL.map(|tab| Tab::new().label(tab.title())))
                    .on_click(cx.listener(|this, index: &usize, _, cx| this.show(SharedTab::ALL[*index], None, cx))),
            )
            .when(self.tab == SharedTab::Media, |this| {
                this.child(h_flex().flex_none().gap_2().children(filters.map(|(filter, id, label)| {
                    let selected = self.filter == Some(filter);
                    Button::new(id)
                        .ghost()
                        .label(label)
                        .rounded(px(16.))
                        .px_3()
                        .bg(if selected { colors.accent.opacity(0.28) } else { colors.field })
                        .toggled(selected)
                        .on_click(cx.listener(move |this, _, _, cx| {
                            this.show(SharedTab::Media, (!selected).then_some(filter), cx);
                        }))
                })))
            })
            .children(self.save_error.clone().map(|error| note(error, true, cx)))
            .child(
                list(self.list().clone(), cx.processor(|this, index, _, cx| this.row(index, cx)))
                    .flex_1()
                    .min_h_0()
                    .w_full(),
            )
    }
}

/// Month headings, tile rows and entries, newest month first and undated items last.
fn rows(items: &[SharedItem], tab: SharedTab, filter: Option<MediaFilter>) -> Vec<Row> {
    let mut indexes: Vec<_> = (0..items.len()).filter(|index| items[*index].matches(tab, filter)).collect();
    indexes.sort_by_key(|index| std::cmp::Reverse(items[*index].timestamp_ms));
    let month = |index: &usize| {
        let title = dates::month_title(items[*index].timestamp_ms, language());
        if title.is_empty() { text("Không rõ ngày", "Unknown date").to_owned() } else { title }
    };
    let mut rows = Vec::new();
    for group in indexes.chunk_by(|a, b| month(a) == month(b)) {
        rows.push(Row::Month(month(&group[0])));
        if tab == SharedTab::Media {
            rows.extend(group.chunks(TILES_PER_ROW).map(|chunk| Row::Tiles(chunk.to_vec())));
        } else {
            rows.extend(group.iter().map(|index| Row::Entry(*index)));
        }
    }
    rows.push(Row::Footer);
    rows
}

fn downloads_dir() -> PathBuf {
    std::env::var_os("USERPROFILE")
        .map(|home| PathBuf::from(home).join("Downloads"))
        .filter(|path| path.is_dir())
        .unwrap_or_else(std::env::temp_dir)
}

/// File name offered in the save dialog: the original one made valid for Windows, or a generated
/// one when there is none.
fn suggested_name(attachment: &MessageAttachment) -> String {
    let generated = attachment_file_name(attachment.mime_type.as_deref(), attachment.title.as_deref(), None);
    let title = attachment.title.as_deref().unwrap_or_default();
    let title = title.rsplit(['/', '\\']).next().unwrap_or_default();
    let clean: String =
        title.chars().map(|c| if c.is_control() || "<>:\"|?*".contains(c) { '_' } else { c }).take(120).collect();
    let clean = clean.trim_matches([' ', '.']);
    match (clean, generated.rsplit_once('.')) {
        ("", _) => generated,
        (name, Some((_, extension))) if !name.contains('.') => format!("{name}.{extension}"),
        (name, _) => name.to_owned(),
    }
}

fn format_size(bytes: i64) -> String {
    let mut value = bytes.max(0) as f64;
    let mut unit = "B";
    for next in ["KB", "MB", "GB"] {
        if value < 1000. {
            break;
        }
        value /= 1000.;
        unit = next;
    }
    if unit == "B" || value >= 100. { format!("{value:.0} {unit}") } else { format!("{value:.1} {unit}") }
}

#[cfg(test)]
mod tests {
    use messenger_core::model::MessageAttachment;

    use super::{MediaFilter, Row, SharedItem, SharedTab, format_size, rows, suggested_name};

    fn item(kind: &str, timestamp_ms: i64) -> SharedItem {
        SharedItem {
            id: format!("{kind}{timestamp_ms}"),
            message_id: "m".into(),
            timestamp_ms,
            attachment: MessageAttachment { kind: kind.into(), ..Default::default() },
        }
    }

    #[test]
    fn groups_by_month_with_undated_items_last() {
        const DAY: i64 = 86_400_000;
        let mut items = vec![item("image", 0), item("file", 700 * DAY)];
        items.extend((0..4).map(|i| item("image", 700 * DAY + i)));
        items.push(item("video", 800 * DAY));
        let shape = |rows: Vec<Row>| -> Vec<usize> {
            rows.iter()
                .map(|row| match row {
                    Row::Month(_) => 0,
                    Row::Tiles(tiles) => tiles.len(),
                    Row::Entry(_) => 10,
                    Row::Footer => 99,
                })
                .collect()
        };
        assert_eq!(shape(rows(&items, SharedTab::Media, None)), [0, 1, 0, 3, 1, 0, 1, 99]);
        assert_eq!(shape(rows(&items, SharedTab::Media, Some(MediaFilter::Videos))), [0, 1, 99]);
        assert_eq!(shape(rows(&items, SharedTab::Files, None)), [0, 10, 99]);
        assert_eq!(rows(&items, SharedTab::Links, None), [Row::Footer]);
    }

    #[test]
    fn save_names_are_valid_on_windows() {
        let name = |title: &str, mime: &str| {
            suggested_name(&MessageAttachment {
                title: Some(title.into()),
                mime_type: Some(mime.into()),
                ..Default::default()
            })
        };
        assert_eq!(name("báo cáo.pdf", "application/pdf"), "báo cáo.pdf");
        assert_eq!(name("..\\..\\a:b?.txt", "text/plain"), "a_b_.txt");
        assert_eq!(name("clip", "video/mp4"), "clip.mp4");
        assert!(name("...", "video/mp4").ends_with(".mp4"));
        assert_eq!(name(&"x".repeat(500), "video/mp4").len(), 124);
    }

    #[test]
    fn sizes_are_short() {
        assert_eq!([512, 1_500, 250_000, 3_400_000].map(format_size), ["512 B", "1.5 KB", "250 KB", "3.4 MB"]);
    }
}
