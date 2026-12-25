//! Remote and backend-hosted images (static, GIF, animated WebP) with memory and disk-free caching.
pub(crate) mod cache;
pub(crate) mod decode;

pub use cache::{clear_media_cache, media_bytes, media_size};

use std::time::{Duration, Instant};

use gpui_kit::component::skeleton::Skeleton;
use gpui_kit::*;
use messenger_store::media::MediaFetcher;

use self::cache::Request;
use self::decode::{Shape, Variant};
use crate::assets::{Glyph, glyph};
use crate::palette;

/// Side of the placeholder for an image whose size is not known yet.
const UNKNOWN_SIDE: Pixels = px(180.);

/// Image loaded through a session's [`MediaFetcher`]. Style it like any element (`.size()`,
/// `.rounded()`); it fills that box using `fit`.
#[derive(IntoElement)]
pub struct MediaImage {
    url: SharedString,
    fetcher: MediaFetcher,
    fit: ObjectFit,
    animate: bool,
    within: Option<Size<Pixels>>,
    style: StyleRefinement,
}

impl MediaImage {
    pub fn new(url: impl Into<SharedString>, fetcher: MediaFetcher) -> Self {
        Self {
            url: url.into(),
            fetcher,
            fit: ObjectFit::Cover,
            animate: true,
            within: None,
            style: StyleRefinement::default(),
        }
    }
    pub fn fit(mut self, fit: ObjectFit) -> Self {
        self.fit = fit;
        self
    }
    /// Turn off to show only the first frame.
    pub fn animate(mut self, animate: bool) -> Self {
        self.animate = animate;
        self
    }
    /// Takes the image's own proportions, as large as fits in `max`, instead of a set size. Until
    /// they are known the image is a square placeholder.
    pub fn within(mut self, max: Size<Pixels>) -> Self {
        self.within = Some(max);
        self
    }
}

impl Styled for MediaImage {
    fn style(&mut self) -> &mut StyleRefinement {
        &mut self.style
    }
}

impl RenderOnce for MediaImage {
    fn render(self, _window: &mut Window, _cx: &mut App) -> impl IntoElement {
        MediaElement(self)
    }
}

struct MediaElement(MediaImage);

enum Content {
    /// Scrolled out of view: neither loaded nor drawn.
    Hidden,
    Image(std::sync::Arc<RenderImage>),
    Loading(AnyElement),
    Failed(AnyElement, Hitbox),
}

#[derive(Default)]
struct Playback {
    image: Option<ImageId>,
    frame: usize,
    shown_since: Option<Instant>,
    /// Redraws the view when the next frame is due.
    timer: Option<Task<()>>,
}

impl Element for MediaElement {
    type RequestLayoutState = Style;
    type PrepaintState = Content;

    fn id(&self) -> Option<ElementId> {
        Some(ElementId::Name(self.0.url.clone()))
    }

    fn source_location(&self) -> Option<&'static std::panic::Location<'static>> {
        None
    }

    fn request_layout(
        &mut self,
        _: Option<&GlobalElementId>,
        _: Option<&InspectorElementId>,
        window: &mut Window,
        cx: &mut App,
    ) -> (LayoutId, Style) {
        let mut style = Style::default();
        style.refine(&self.0.style);
        if let Some(max) = self.0.within {
            style.size = fitted_size(media_size(&self.0.url, cx), max).map(Length::from);
        }
        (window.request_layout(style.clone(), None, cx), style)
    }

    fn prepaint(
        &mut self,
        _: Option<&GlobalElementId>,
        _: Option<&InspectorElementId>,
        bounds: Bounds<Pixels>,
        _: &mut Style,
        window: &mut Window,
        cx: &mut App,
    ) -> Content {
        if bounds.is_empty() || !window.content_mask().bounds.intersects(&bounds) {
            return Content::Hidden;
        }
        let scale = window.scale_factor();
        let shape = Shape::Fit {
            width: size_step(f32::from(bounds.size.width) * scale),
            height: size_step(f32::from(bounds.size.height) * scale),
            cover: !matches!(self.0.fit, ObjectFit::Contain | ObjectFit::ScaleDown),
            animate: self.0.animate,
        };
        let variant = Variant { url: self.0.url.clone(), shape };
        let corner_radii = &self.0.style.corner_radii;
        match cache::request(variant, &self.0.fetcher, window.current_view(), cx) {
            Request::Ready(decoded) => Content::Image(decoded.image),
            Request::Loading => {
                let mut bone = Skeleton::new().size_full();
                bone.style().corner_radii = corner_radii.clone();
                Content::Loading(prepaint_over(bounds, bone, window, cx))
            }
            Request::Failed => {
                let colors = palette(cx);
                let short = bounds.size.width.min(bounds.size.height);
                let mut icons = div().flex().flex_col().items_center().justify_center().gap_1p5().bg(colors.hover);
                if short >= px(28.) {
                    icons = icons.text_color(colors.text_muted).child(glyph(Glyph::Gallery, px(18.)));
                }
                if short >= px(56.) {
                    icons = icons.child(glyph(Glyph::Refresh, px(12.)));
                }
                icons.style().corner_radii = corner_radii.clone();
                let element = prepaint_over(bounds, icons.size_full(), window, cx);
                Content::Failed(element, window.insert_hitbox(bounds, HitboxBehavior::Normal))
            }
        }
    }

    fn paint(
        &mut self,
        id: Option<&GlobalElementId>,
        _: Option<&InspectorElementId>,
        bounds: Bounds<Pixels>,
        style: &mut Style,
        content: &mut Content,
        window: &mut Window,
        cx: &mut App,
    ) {
        match content {
            Content::Hidden => {}
            Content::Loading(element) => element.paint(window, cx),
            Content::Failed(element, hitbox) => {
                element.paint(window, cx);
                self.retry_on_click(hitbox, window);
            }
            Content::Image(image) => {
                let frame = match id {
                    Some(id) if image.frame_count() > 1 => play(id, image, window, cx),
                    _ => 0,
                };
                let rem = window.rem_size();
                let fit = &self.0.fit;
                style.paint(bounds, window, cx, |window, _| {
                    let area = fit.get_bounds(bounds, image.size(frame));
                    let visible = area.intersect(&bounds);
                    let radii = style.corner_radii.to_pixels(rem).clamp_radii_for_quad_size(visible.size);
                    let _ = window.paint_image(visible, area, radii, image.clone(), frame, false);
                });
            }
        }
    }
}

impl MediaElement {
    /// Retries on click, and keeps that click from opening an image that isn't there.
    fn retry_on_click(&self, hitbox: &Hitbox, window: &mut Window) {
        let (url, hitbox, view) = (self.0.url.clone(), hitbox.clone(), window.current_view());
        window.on_mouse_event(move |event: &MouseDownEvent, phase, window, cx| {
            if phase == DispatchPhase::Bubble && event.button == MouseButton::Left && hitbox.is_hovered(window) {
                cx.stop_propagation();
                cache::retry(&url, cx);
                cx.notify(view);
            }
        });
    }
}

fn prepaint_over(bounds: Bounds<Pixels>, child: impl IntoElement, window: &mut Window, cx: &mut App) -> AnyElement {
    let mut element = div().w(bounds.size.width).h(bounds.size.height).child(child).into_any_element();
    element.prepaint_as_root(bounds.origin, bounds.size.map(AvailableSpace::Definite), window, cx);
    element
}

/// The frame due now. Asks for a redraw when the next one is, instead of redrawing continuously.
fn play(id: &GlobalElementId, image: &RenderImage, window: &mut Window, cx: &mut App) -> usize {
    window.with_element_state(id, |state: Option<Playback>, window| {
        let mut state = state.filter(|state| state.image == Some(image.id)).unwrap_or_default();
        state.image = Some(image.id);
        state.timer = None;
        if !window.is_window_active() || cx.reduce_motion() {
            state.shown_since = None;
            return (state.frame, state);
        }
        let now = Instant::now();
        let mut since = state.shown_since.unwrap_or(now);
        let mut delay = Duration::from(image.delay(state.frame));
        // After a long pause, continue from here rather than catching up.
        if now - since > Duration::from_secs(1) + delay {
            since = now - delay;
        }
        while now - since >= delay {
            since += delay;
            state.frame = (state.frame + 1) % image.frame_count();
            delay = image.delay(state.frame).into();
        }
        state.shown_since = Some(since);
        let view = window.current_view();
        let timer = cx.background_executor().timer(delay - (now - since));
        state.timer = Some(cx.spawn(async move |cx| {
            timer.await;
            cx.update(|cx| cx.notify(view));
        }));
        (state.frame, state)
    })
}

/// Rounds a size up, so that resizing a pane doesn't decode its images again at every pixel.
fn size_step(px: f32) -> u32 {
    let px = px.ceil().max(1.) as u32;
    let step = match px {
        ..=256 => 32,
        ..=1024 => 128,
        _ => 512,
    };
    px.next_multiple_of(step).min(4096)
}

fn fitted_size(natural: Option<Size<Pixels>>, max: Size<Pixels>) -> Size<Pixels> {
    let Some(natural) = natural.filter(|size| !size.is_zero()) else {
        return size(max.width.min(UNKNOWN_SIDE), max.height.min(UNKNOWN_SIDE));
    };
    let scale = (max.width / natural.width).min(max.height / natural.height);
    natural.map(|side| (side * scale).round().max(px(1.)))
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;

    #[test]
    fn own_proportions_fill_the_space_given() {
        let max = size(px(320.), px(280.));
        assert_eq!(fitted_size(Some(size(px(1600.), px(800.))), max), size(px(320.), px(160.)));
        assert_eq!(fitted_size(Some(size(px(100.), px(200.))), max), size(px(140.), px(280.)));
        assert_eq!(fitted_size(None, max), size(px(180.), px(180.)));
        assert_eq!(fitted_size(Some(size(px(3000.), px(1.))), max).height, px(1.));
    }

    #[test]
    fn sizes_are_rounded_up_in_steps() {
        assert_eq!([1., 32., 33., 300., 1100., 9000.].map(size_step), [32, 32, 64, 384, 1536, 4096]);
    }
}
