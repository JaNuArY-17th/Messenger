//! Zoom and pan maths of the photo viewer. Sizes are logical pixels; the pan is the distance of the
//! photo's centre from the stage's centre.
use gpui_kit::{Bounds, Pixels, Point, Size, point, px, size};

const MAX_SCALE: f32 = 8.;

/// `scale` is display pixels per photo pixel, `None` while the photo fits the stage.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub(super) struct Zoom {
    scale: Option<f32>,
    pan: Point<Pixels>,
}

impl Zoom {
    pub fn is_fit(&self) -> bool {
        self.scale.is_none()
    }

    pub fn scale(&self, photo: Size<Pixels>, stage: Size<Pixels>) -> f32 {
        self.scale.unwrap_or_else(|| fit_scale(photo, stage))
    }

    /// Where to draw the photo, relative to the stage.
    pub fn frame(&self, photo: Size<Pixels>, stage: Size<Pixels>) -> Bounds<Pixels> {
        let drawn = scaled(photo, self.scale(photo, stage));
        let pan = clamp_pan(self.pan, drawn, stage);
        let origin = point((stage.width - drawn.width) / 2. + pan.x, (stage.height - drawn.height) / 2. + pan.y);
        Bounds::new(origin, drawn)
    }

    /// Multiplies the scale while the photo point under `at` stays put. Zooming out to the fitted
    /// size returns to fit.
    pub fn zoom_by(&mut self, factor: f32, at: Point<Pixels>, photo: Size<Pixels>, stage: Size<Pixels>) {
        let fit = fit_scale(photo, stage);
        let old = self.scale(photo, stage);
        let new = (old * factor).min(MAX_SCALE.max(fit));
        if new <= fit {
            *self = Self::default();
            return;
        }
        let from = self.frame(photo, stage).origin;
        let growth = new / old;
        let drawn = scaled(photo, new);
        let pan = point(
            at.x - (at.x - from.x) * growth - (stage.width - drawn.width) / 2.,
            at.y - (at.y - from.y) * growth - (stage.height - drawn.height) / 2.,
        );
        *self = Self { scale: Some(new), pan: clamp_pan(pan, drawn, stage) };
    }

    /// Switches between fit and 100%, or 200% when the photo already fits at 100%.
    pub fn toggle(&mut self, at: Point<Pixels>, photo: Size<Pixels>, stage: Size<Pixels>) {
        if self.is_fit() {
            let fit = fit_scale(photo, stage);
            let target = if fit < 1. { 1. } else { 2. };
            self.zoom_by(target / fit, at, photo, stage);
        } else {
            *self = Self::default();
        }
    }

    pub fn pan_by(&mut self, delta: Point<Pixels>, photo: Size<Pixels>, stage: Size<Pixels>) {
        if let Some(scale) = self.scale {
            self.pan = clamp_pan(self.pan + delta, scaled(photo, scale), stage);
        }
    }
}

fn scaled(photo: Size<Pixels>, scale: f32) -> Size<Pixels> {
    size(photo.width * scale, photo.height * scale)
}

/// Shrinks large photos to the stage and leaves small ones at 100%.
fn fit_scale(photo: Size<Pixels>, stage: Size<Pixels>) -> f32 {
    if photo.width <= px(0.) || photo.height <= px(0.) || stage.width <= px(0.) || stage.height <= px(0.) {
        return 1.;
    }
    (stage.width / photo.width).min(stage.height / photo.height).min(1.)
}

/// Keeps the photo covering the stage on each axis where it is larger, and centred where it is not.
fn clamp_pan(pan: Point<Pixels>, drawn: Size<Pixels>, stage: Size<Pixels>) -> Point<Pixels> {
    let clamp = |pan: Pixels, drawn: Pixels, stage: Pixels| {
        let limit = ((drawn - stage) / 2.).max(px(0.));
        pan.max(-limit).min(limit)
    };
    point(clamp(pan.x, drawn.width, stage.width), clamp(pan.y, drawn.height, stage.height))
}

#[cfg(test)]
mod tests {
    use super::*;

    const PHOTO: Size<Pixels> = Size { width: px(2000.), height: px(1000.) };
    const STAGE: Size<Pixels> = Size { width: px(1000.), height: px(1000.) };

    fn close(a: Pixels, b: f32) -> bool {
        (f32::from(a) - b).abs() < 0.01
    }

    #[test]
    fn fits_large_photos_and_never_enlarges_small_ones() {
        let frame = Zoom::default().frame(PHOTO, STAGE);
        assert_eq!((frame.origin, frame.size), (point(px(0.), px(250.)), size(px(1000.), px(500.))));
        let small = size(px(100.), px(50.));
        assert_eq!(Zoom::default().frame(small, STAGE).size, small);
        // Before the stage is measured.
        assert_eq!(Zoom::default().frame(PHOTO, Size::default()).size, PHOTO);
    }

    #[test]
    fn the_point_under_the_pointer_stays_put() {
        let mut zoom = Zoom::default();
        zoom.zoom_by(4., point(px(400.), px(500.)), PHOTO, STAGE);
        let frame = zoom.frame(PHOTO, STAGE);
        // 40% across and half way down the photo, before and after.
        assert!(close(frame.origin.x + frame.size.width * 0.4, 400.));
        assert!(close(frame.origin.y + frame.size.height * 0.5, 500.));
    }

    #[test]
    fn panning_stops_at_the_edges() {
        let mut zoom = Zoom::default();
        zoom.pan_by(point(px(50.), px(50.)), PHOTO, STAGE);
        assert_eq!(zoom, Zoom::default());
        zoom.toggle(point(px(500.), px(500.)), PHOTO, STAGE);
        assert_eq!(zoom.scale(PHOTO, STAGE), 1.);
        zoom.pan_by(point(px(9000.), px(9000.)), PHOTO, STAGE);
        assert_eq!(zoom.frame(PHOTO, STAGE).origin, point(px(0.), px(0.)));
        zoom.pan_by(point(px(-9000.), px(0.)), PHOTO, STAGE);
        assert_eq!(zoom.frame(PHOTO, STAGE).origin, point(px(-1000.), px(0.)));
    }

    #[test]
    fn scale_is_limited_and_returns_to_fit() {
        let at = point(px(500.), px(500.));
        let mut zoom = Zoom::default();
        zoom.zoom_by(1000., at, PHOTO, STAGE);
        assert_eq!(zoom.scale(PHOTO, STAGE), MAX_SCALE);
        zoom.zoom_by(0.0001, at, PHOTO, STAGE);
        assert!(zoom.is_fit());
        let small = size(px(100.), px(50.));
        zoom.toggle(at, small, STAGE);
        assert_eq!(zoom.scale(small, STAGE), 2.);
        zoom.toggle(at, small, STAGE);
        assert!(zoom.is_fit());
    }
}
