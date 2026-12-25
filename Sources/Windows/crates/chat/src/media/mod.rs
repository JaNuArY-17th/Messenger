//! Full-window photo viewer.
mod zoom;

use std::{cell::Cell, collections::HashSet, rc::Rc, sync::Arc};

use anyhow::Context as _;
use gpui_kit::base::{ElementExt as _, VirtualListScrollHandle, h_virtual_list};
use gpui_kit::component::{
    Disableable as _, IconName, Sizable as _,
    button::{Button, ButtonCustomVariant, ButtonVariants as _},
    spinner::Spinner,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::{Key, language, tr};
use messenger_core::model::Message;
use messenger_core::usecase::files::attachment_file_name;
use messenger_store::{Overlay, Session, Workspace};
use messenger_ui::{Glyph, MediaImage, glyph, media_bytes};

use zoom::Zoom;

const THUMBNAIL: Pixels = px(66.);
const THUMBNAIL_GAP: Pixels = px(8.);
const ZOOM_STEP: f32 = 1.5;

/// The viewer is dark in both appearances so photos keep their contrast.
fn surface() -> Hsla {
    black().opacity(0.92)
}

enum Photo {
    Loading,
    /// The bytes arrived, but this format cannot be shown (it can still be saved).
    Undecodable(Arc<Vec<u8>>),
    Failed,
    Ready { bytes: Arc<Vec<u8>>, image: Arc<Image>, frames: Arc<RenderImage>, size: Size<Pixels> },
}

pub struct PhotoViewer {
    workspace: Entity<Workspace>,
    session: Entity<Session>,
    thread_id: Option<String>,
    /// URL the overlay was opened with; browsing afterwards stays inside the viewer.
    opened: SharedString,
    url: SharedString,
    photo: Photo,
    zoom: Zoom,
    stage: Rc<Cell<Bounds<Pixels>>>,
    /// Last pointer position of a drag.
    drag: Option<Point<Pixels>>,
    status: Option<SharedString>,
    strip: VirtualListScrollHandle,
    focus: FocusHandle,
    _load: Task<()>,
    _subscriptions: Vec<Subscription>,
}

impl PhotoViewer {
    pub fn new(workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let session = workspace.read(cx).active_session().clone();
        let url = overlay_url(&workspace, cx).unwrap_or_default();
        let focus = cx.focus_handle();
        focus.focus(window, cx);
        let subscriptions = vec![
            cx.observe(&workspace, |this, _, cx| this.workspace_changed(cx)),
            cx.on_release(|this: &mut Self, cx| this.drop_frames(cx)),
        ];
        let mut this = Self {
            thread_id: session.read(cx).selected_thread_id.clone(),
            workspace,
            session,
            opened: url.clone(),
            url: SharedString::default(),
            photo: Photo::Loading,
            zoom: Zoom::default(),
            stage: Rc::default(),
            drag: None,
            status: None,
            strip: VirtualListScrollHandle::new(),
            focus,
            _load: Task::ready(()),
            _subscriptions: subscriptions,
        };
        this.show(url, cx);
        this
    }

    fn workspace_changed(&mut self, cx: &mut Context<Self>) {
        let Some(url) = overlay_url(&self.workspace, cx) else { return };
        let same_chat = *self.workspace.read(cx).active_session() == self.session
            && self.session.read(cx).selected_thread_id == self.thread_id;
        if !same_chat {
            self.close(cx);
        } else if url != self.opened {
            self.opened = url.clone();
            self.show(url, cx);
        } else {
            cx.notify();
        }
    }

    fn close(&self, cx: &mut Context<Self>) {
        self.workspace.update(cx, |workspace, cx| workspace.close_overlay(cx));
    }

    fn urls(&self, cx: &App) -> Vec<SharedString> {
        photo_urls(self.session.read(cx).active_messages(), &self.opened)
    }

    fn show(&mut self, url: SharedString, cx: &mut Context<Self>) {
        self.drop_frames(cx);
        self.url = url.clone();
        self.photo = Photo::Loading;
        self.zoom = Zoom::default();
        self.drag = None;
        self.status = None;
        if let Some(ix) = self.urls(cx).iter().position(|other| *other == url) {
            self.strip.scroll_to_item(ix, ScrollStrategy::Center);
        }
        let fetch = media_bytes(url, self.session.read(cx).media_fetcher(), cx);
        let svg = cx.svg_renderer();
        self._load = cx.spawn(async move |this, cx| {
            let photo = match fetch.await {
                Ok(bytes) => cx.background_spawn(async move { decode(bytes, svg) }).await,
                Err(_) => Photo::Failed,
            };
            this.update(cx, |this, cx| {
                this.photo = photo;
                cx.notify();
            })
            .ok();
        });
        cx.notify();
    }

    /// Frees the texture of the current photo.
    fn drop_frames(&mut self, cx: &mut App) {
        if let Photo::Ready { frames, .. } = std::mem::replace(&mut self.photo, Photo::Loading) {
            cx.drop_image(frames, None);
        }
    }

    fn step(&mut self, step: isize, cx: &mut Context<Self>) {
        let urls = self.urls(cx);
        if let Some(url) = neighbour(&urls, &self.url, step) {
            self.show(url.clone(), cx);
        }
    }

    fn bytes(&self) -> Option<&Arc<Vec<u8>>> {
        match &self.photo {
            Photo::Ready { bytes, .. } | Photo::Undecodable(bytes) => Some(bytes),
            Photo::Loading | Photo::Failed => None,
        }
    }

    /// Runs `change` with the pointer relative to the stage, the photo size and the stage size.
    fn edit_zoom(
        &mut self,
        at: Option<Point<Pixels>>,
        cx: &mut Context<Self>,
        change: impl FnOnce(&mut Zoom, Point<Pixels>, Size<Pixels>, Size<Pixels>),
    ) {
        if let Photo::Ready { size, .. } = self.photo {
            let stage = self.stage.get();
            change(&mut self.zoom, at.unwrap_or_else(|| stage.center()) - stage.origin, size, stage.size);
            cx.notify();
        }
    }

    fn zoom_by(&mut self, factor: f32, at: Option<Point<Pixels>>, cx: &mut Context<Self>) {
        self.edit_zoom(at, cx, |zoom, at, photo, stage| zoom.zoom_by(factor, at, photo, stage));
    }

    fn copy(&mut self, cx: &mut Context<Self>) {
        if let Photo::Ready { image, .. } = &self.photo {
            cx.write_to_clipboard(ClipboardItem::new_image(image));
            self.status = Some(language().pick("Đã sao chép ảnh", "Photo copied").into());
            cx.notify();
        }
    }

    /// The system dialog asks before replacing an existing file.
    fn save(&mut self, cx: &mut Context<Self>) {
        let Some(bytes) = self.bytes().cloned() else { return };
        let name = format!("{} Photo.{}", self.session.read(cx).provider.title(), extension(&bytes));
        let folder = std::env::home_dir().unwrap_or_default().join("Downloads");
        let chosen = cx.prompt_for_new_path(&folder, Some(&name));
        cx.spawn(async move |this, cx| {
            let result = async {
                let Some(path) = chosen.await.context("save dialog closed")?? else { return Ok(None) };
                let target = path.clone();
                cx.background_spawn(async move { std::fs::write(target, bytes.as_slice()) }).await?;
                anyhow::Ok(path.file_name().map(|name| name.to_string_lossy().into_owned()))
            }
            .await;
            let status = match result {
                Ok(None) => return,
                Ok(Some(name)) => format!("{} {name}", language().pick("Đã lưu", "Saved")),
                Err(error) => format!("{} {error}", language().pick("Không lưu được ảnh.", "Couldn’t save the photo.")),
            };
            this.update(cx, |this, cx| {
                this.status = Some(status.into());
                cx.notify();
            })
            .ok();
        })
        .detach();
    }

    fn on_key(&mut self, event: &KeyDownEvent, _: &mut Window, cx: &mut Context<Self>) {
        let control = event.keystroke.modifiers.control;
        match (event.keystroke.key.as_str(), control) {
            ("escape", _) => self.close(cx),
            ("left", false) => self.step(-1, cx),
            ("right", false) => self.step(1, cx),
            ("+" | "=", _) => self.zoom_by(ZOOM_STEP, None, cx),
            ("-", _) => self.zoom_by(1. / ZOOM_STEP, None, cx),
            ("0", _) => self.edit_zoom(None, cx, |zoom, _, _, _| *zoom = Zoom::default()),
            ("c", true) => self.copy(cx),
            ("s", true) => self.save(cx),
            _ => return,
        }
        cx.stop_propagation();
    }

    fn control(&self, id: &'static str, icon: impl IntoElement, label: &'static str, cx: &App) -> Button {
        let variant = ButtonCustomVariant::new(cx)
            .color(white().opacity(0.12))
            .foreground(white())
            .hover(white().opacity(0.22))
            .active(white().opacity(0.3));
        Button::new(id)
            .custom(variant)
            .rounded(px(20.))
            .p_0()
            .size(px(40.))
            .tooltip(label)
            .accessibility_label(label)
            .child(icon)
    }

    fn toolbar(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let l = language();
        let ready = matches!(self.photo, Photo::Ready { .. });
        div()
            .flex()
            .items_center()
            .gap_3()
            .px_5()
            .py_3()
            .child(
                div()
                    .id("photo-status")
                    .role(Role::Status)
                    .flex_1()
                    .min_w_0()
                    .truncate()
                    .text_size(px(13.))
                    .children(self.status.clone()),
            )
            .child(
                self.control("photo-zoom-out", IconName::Minus, l.pick("Thu nhỏ", "Zoom out"), cx)
                    .disabled(self.zoom.is_fit())
                    .on_click(cx.listener(|this, _, _, cx| this.zoom_by(1. / ZOOM_STEP, None, cx))),
            )
            .child(
                self.control("photo-zoom-in", IconName::Plus, l.pick("Phóng to", "Zoom in"), cx)
                    .disabled(!ready)
                    .on_click(cx.listener(|this, _, _, cx| this.zoom_by(ZOOM_STEP, None, cx))),
            )
            .child(
                self.control(
                    "photo-copy",
                    glyph(Glyph::ClipboardCopy, px(18.)).text_color(white()),
                    l.pick("Sao chép ảnh", "Copy photo"),
                    cx,
                )
                .disabled(!ready)
                .on_click(cx.listener(|this, _, _, cx| this.copy(cx))),
            )
            .child(
                self.control("photo-save", IconName::ArrowDown, l.pick("Lưu ảnh…", "Save photo…"), cx)
                    .disabled(self.bytes().is_none())
                    .on_click(cx.listener(|this, _, _, cx| this.save(cx))),
            )
            .child(
                self.control("photo-close", glyph(Glyph::Close, px(14.)).text_color(white()), tr(Key::Close), cx)
                    .on_click(cx.listener(|this, _, _, cx| this.close(cx))),
            )
    }

    fn render_photo(&self, cx: &mut Context<Self>) -> AnyElement {
        let centered = || div().size_full().flex().flex_col().items_center().justify_center().gap_2p5();
        let l = language();
        match &self.photo {
            Photo::Loading => centered().child(Spinner::new().large().color(white())).into_any_element(),
            Photo::Failed => {
                let retry = self.url.clone();
                centered()
                    .text_size(px(13.))
                    .child(l.pick("Không tải được ảnh", "Couldn’t load the photo"))
                    .child(
                        Button::new("photo-retry")
                            .label(tr(Key::Retry))
                            .on_click(cx.listener(move |this, _, _, cx| this.show(retry.clone(), cx))),
                    )
                    .into_any_element()
            }
            Photo::Undecodable(_) => centered()
                .text_size(px(13.))
                .child(glyph(Glyph::Gallery, px(30.)).text_color(white()))
                .child(l.pick(
                    "Không xem được định dạng này. Hãy lưu ảnh để mở bằng ứng dụng khác.",
                    "This format can’t be shown. Save the photo to open it in another app.",
                ))
                .into_any_element(),
            Photo::Ready { frames, size, .. } => {
                let frame = self.zoom.frame(*size, self.stage.get().size);
                img(frames.clone())
                    .id("photo")
                    .role(Role::Image)
                    .aria_label(l.pick("Ảnh", "Photo"))
                    .absolute()
                    .map(|this| {
                        if self.zoom.is_fit() {
                            // Laid out without the measured stage, so the first frame is right too.
                            this.inset_0().size_full().object_fit(ObjectFit::ScaleDown)
                        } else {
                            this.left(frame.origin.x)
                                .top(frame.origin.y)
                                .w(frame.size.width)
                                .h(frame.size.height)
                                .max_w(frame.size.width)
                                .object_fit(ObjectFit::Fill)
                        }
                    })
                    .into_any_element()
            }
        }
    }

    fn stage(&self, urls: &[SharedString], cx: &mut Context<Self>) -> impl IntoElement {
        let l = language();
        let stage = self.stage.clone();
        let viewer = cx.entity_id();
        div()
            .id("photo-stage")
            .relative()
            .flex_1()
            .min_h_0()
            .mx_5()
            .overflow_hidden()
            .on_prepaint(move |bounds, window, _| {
                if stage.replace(bounds) != bounds {
                    window.on_next_frame(move |_, cx| cx.notify(viewer));
                }
            })
            .when(!self.zoom.is_fit(), |this| {
                this.cursor(if self.drag.is_some() { CursorStyle::ClosedHand } else { CursorStyle::OpenHand })
            })
            .on_scroll(cx.listener(|this, event: &ScrollEvent, _, cx| {
                let distance = f32::from(event.delta.pixel_delta(px(20.)).y);
                this.zoom_by((distance / 200.).exp(), Some(event.position), cx);
            }))
            .on_mouse_down(
                MouseButton::Left,
                cx.listener(|this, event: &MouseDownEvent, _, cx| {
                    if event.click_count == 2 {
                        this.edit_zoom(Some(event.position), cx, Zoom::toggle);
                    } else if !this.zoom.is_fit() {
                        this.drag = Some(event.position);
                    }
                }),
            )
            .on_mouse_move(cx.listener(|this, event: &MouseMoveEvent, _, cx| {
                if event.pressed_button != Some(MouseButton::Left) {
                    this.drag = None;
                } else if let Some(last) = this.drag.replace(event.position).or(Some(event.position)) {
                    let delta = event.position - last;
                    this.edit_zoom(None, cx, |zoom, _, photo, stage| zoom.pan_by(delta, photo, stage));
                }
            }))
            .on_mouse_up(MouseButton::Left, cx.listener(|this, _, _, _| this.drag = None))
            .on_mouse_up_out(MouseButton::Left, cx.listener(|this, _, _, _| this.drag = None))
            .child(self.render_photo(cx))
            .when(urls.len() > 1, |this| {
                let side = || div().absolute().top_0().bottom_0().flex().items_center();
                let previous = self.control(
                    "photo-previous",
                    IconName::ChevronLeft,
                    l.pick("Ảnh trước", "Previous photo"),
                    cx,
                );
                let next =
                    self.control("photo-next", IconName::ChevronRight, l.pick("Ảnh tiếp theo", "Next photo"), cx);
                this.child(
                    side().left_0().child(
                        previous
                            .disabled(neighbour(urls, &self.url, -1).is_none())
                            .on_click(cx.listener(|this, _, _, cx| this.step(-1, cx))),
                    ),
                )
                .child(
                    side().right_0().child(
                        next.disabled(neighbour(urls, &self.url, 1).is_none())
                            .on_click(cx.listener(|this, _, _, cx| this.step(1, cx))),
                    ),
                )
            })
    }

    fn thumbnails(&self, urls: Vec<SharedString>, cx: &mut Context<Self>) -> impl IntoElement {
        let total = urls.len();
        let sizes = Rc::new(vec![size(THUMBNAIL + THUMBNAIL_GAP, THUMBNAIL); total]);
        let fetcher = self.session.read(cx).media_fetcher();
        let strip = h_virtual_list(cx.entity(), "photo-strip", sizes, move |this, range, _, cx| {
            range
                .map(|ix| {
                    let url = urls[ix].clone();
                    let selected = url == this.url;
                    let label = format!("{} {} / {total}", language().pick("Ảnh", "Photo"), ix + 1);
                    div().w(THUMBNAIL + THUMBNAIL_GAP).h_full().child(
                        Button::new(url.clone())
                            .ghost()
                            .rounded(px(7.))
                            .p_0()
                            .size(THUMBNAIL)
                            .overflow_hidden()
                            .border_1()
                            .border_color(white().opacity(if selected { 1. } else { 0.24 }))
                            .when(selected, |this| this.border_2())
                            .accessibility_label(label)
                            .aria_selected(selected)
                            .child(MediaImage::new(url.clone(), fetcher.clone()).animate(false).size_full().rounded(px(5.)))
                            .on_click(cx.listener(move |this, _, _, cx| this.show(url.clone(), cx))),
                    )
                })
                .collect()
        });
        div().mx_5().mb_3p5().h(THUMBNAIL).flex_shrink_0().child(strip.track_scroll(&self.strip))
    }
}

impl Render for PhotoViewer {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let urls = self.urls(cx);
        div()
            .id("photo-viewer")
            .track_focus(&self.focus)
            .on_key_down(cx.listener(Self::on_key))
            .size_full()
            .flex()
            .flex_col()
            .rounded(px(14.))
            .bg(surface())
            .text_color(white())
            .child(self.toolbar(cx))
            .child(self.stage(&urls, cx))
            .map(|this| {
                if urls.len() > 1 { this.child(self.thumbnails(urls, cx).into_any_element()) } else { this.pb_5() }
            })
    }
}

fn overlay_url(workspace: &Entity<Workspace>, cx: &App) -> Option<SharedString> {
    match &workspace.read(cx).overlay {
        Some(Overlay::Photo { url, .. }) => Some(url.clone().into()),
        _ => None,
    }
}

/// Distinct photos of the conversation in message order. `opened` leads when it is not among them.
fn photo_urls(messages: &[Message], opened: &str) -> Vec<SharedString> {
    let mut seen = HashSet::new();
    let attachments = messages.iter().flat_map(|message| &message.attachments);
    let mut urls: Vec<SharedString> = attachments
        .filter(|a| a.kind == "image" && !a.url.is_empty() && seen.insert(a.url.as_str()))
        .map(|a| a.url.clone().into())
        .collect();
    if !opened.is_empty() && !seen.contains(opened) {
        urls.insert(0, opened.to_owned().into());
    }
    urls
}

fn neighbour<'a>(urls: &'a [SharedString], current: &str, step: isize) -> Option<&'a SharedString> {
    let ix = urls.iter().position(|url| url == current)?;
    urls.get(ix.checked_add_signed(step)?)
}

/// File extension from the image data.
fn extension(bytes: &[u8]) -> String {
    let name = attachment_file_name(None, None, Some(bytes));
    name.rsplit_once('.').map_or("jpg", |(_, extension)| extension).to_owned()
}

fn decode(bytes: Arc<Vec<u8>>, svg: SvgRenderer) -> Photo {
    let format = match extension(&bytes).as_str() {
        "png" => ImageFormat::Png,
        "jpg" => ImageFormat::Jpeg,
        "gif" => ImageFormat::Gif,
        "webp" => ImageFormat::Webp,
        "bmp" => ImageFormat::Bmp,
        _ => return Photo::Undecodable(bytes),
    };
    let image = Arc::new(Image::from_bytes(format, bytes.to_vec()));
    match image.to_image_data(svg) {
        Ok(frames) => {
            let pixels = frames.size(0);
            let size = size(px(i32::from(pixels.width) as f32), px(i32::from(pixels.height) as f32));
            Photo::Ready { bytes, image, frames, size }
        }
        Err(_) => Photo::Undecodable(bytes),
    }
}

#[cfg(test)]
mod tests {
    use messenger_core::model::{Message, MessageAttachment};

    use super::{extension, neighbour, photo_urls};

    fn message(kind: &str, url: &str) -> Message {
        let attachment = MessageAttachment { kind: kind.into(), url: url.into(), ..Default::default() };
        Message { attachments: vec![attachment], ..Default::default() }
    }

    #[test]
    fn photos_are_distinct_and_include_the_opened_one() {
        let messages = [message("image", "a"), message("video", "v"), message("image", "b"), message("image", "a")];
        assert_eq!(photo_urls(&messages, "b"), ["a", "b"]);
        assert_eq!(photo_urls(&messages, "old"), ["old", "a", "b"]);
        assert!(photo_urls(&[message("image", "")], "").is_empty());
    }

    #[test]
    fn stepping_stops_at_both_ends() {
        let urls = photo_urls(&[message("image", "a"), message("image", "b")], "a");
        assert_eq!(neighbour(&urls, "a", -1), None);
        assert_eq!(neighbour(&urls, "a", 1).map(|url| url.as_ref()), Some("b"));
        assert_eq!(neighbour(&urls, "b", 1), None);
        assert_eq!(neighbour(&urls, "gone", 1), None);
    }

    #[test]
    fn extensions_come_from_the_data() {
        assert_eq!(extension(b"\x89PNG\r\n"), "png");
        assert_eq!(extension(b"GIF89a"), "gif");
        assert_eq!(extension(b"unknown"), "jpg");
    }
}
