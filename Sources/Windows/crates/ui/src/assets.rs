//! Embedded SVG icons and logos, reused from `Sources/MacOS/Resources`.
use std::borrow::Cow;

use gpui_kit::*;
use messenger_core::model::ProviderId;

use crate::raster::{RasterKey, raster};

/// Bytes of a file under `Sources/MacOS/Resources`.
macro_rules! resource {
    ($($path:tt)*) => {
        include_bytes!(concat!(env!("CARGO_MANIFEST_DIR"), "/../../../MacOS/Resources/", $($path)*))
            as &'static [u8]
    };
}
pub(crate) use resource;

/// Asset source for `application().with_assets(..)`: app assets first, then GPUI Kit's icons.
pub struct Assets;

const PREFIX: &str = "app/";

impl AssetSource for Assets {
    fn load(&self, path: &str) -> anyhow::Result<Option<Cow<'static, [u8]>>> {
        match path.strip_prefix(PREFIX) {
            Some(name) => Ok(Glyph::ALL.iter().find(|glyph| glyph.name() == name).map(|glyph| glyph.svg().into())),
            None => gpui_kit::assets::Assets.load(path),
        }
    }

    fn list(&self, path: &str) -> anyhow::Result<Vec<SharedString>> {
        let mut names = gpui_kit::assets::Assets.list(path)?;
        let own = Glyph::ALL.iter().map(|glyph| format!("{PREFIX}{}", glyph.name()));
        names.extend(own.filter(|name| name.starts_with(path)).map(SharedString::from));
        Ok(names)
    }
}

macro_rules! glyphs {
    ($($glyph:ident => $file:literal,)*) => {
        /// App icon names; each maps to `Resources/Icons/<kebab-name>.svg`.
        #[derive(Clone, Copy, Debug, PartialEq, Eq)]
        pub enum Glyph { $($glyph,)* }

        impl Glyph {
            pub const ALL: &[Self] = &[$(Self::$glyph,)*];

            pub fn name(self) -> &'static str {
                match self { $(Self::$glyph => $file,)* }
            }

            fn svg(self) -> &'static [u8] {
                match self { $(Self::$glyph => resource!(concat!("Icons/", $file, ".svg")),)* }
            }
        }
    };
}

glyphs! {
    AddCircle => "add-circle",
    AltArrowDown => "alt-arrow-down",
    ArrowToTopRight => "arrow-to-top-right",
    ArrowUp => "arrow-up",
    Bell => "bell",
    BellOff => "bell-off",
    ChatRound => "chat-round",
    ChatRoundDots => "chat-round-dots",
    ChatRoundUnread => "chat-round-unread",
    ClipboardCopy => "clipboard-copy",
    ClipboardPaste => "clipboard-paste",
    Close => "close",
    CloseCircle => "close-circle",
    Cpu => "cpu",
    DangerTriangle => "danger-triangle",
    DownloadMinimalistic => "download-minimalistic",
    Eye => "eye",
    EyeOff => "eye-off",
    FileSend => "file-send",
    Gallery => "gallery",
    Gif => "gif",
    Global => "global",
    InboxArchive => "inbox-archive",
    InboxIn => "inbox-in",
    InfoCircle => "info-circle",
    Key => "key",
    LayersMinimalistic => "layers-minimalistic",
    Letter => "letter",
    Like => "like",
    Link => "link",
    Lock => "lock",
    Magnifier => "magnifier",
    MenuDots => "menu-dots",
    PaintBrush => "paint-brush",
    PanelLeftClose => "panel-left-close",
    PanelLeftOpen => "panel-left-open",
    Paperclip => "paperclip",
    PenNewSquare => "pen-new-square",
    Phone => "phone",
    Refresh => "refresh",
    Reply => "reply",
    Send => "send",
    Shield => "shield",
    ShieldLock => "shield-lock",
    Shop => "shop",
    SmileCircle => "smile-circle",
    Sticker => "sticker",
    UserCircle => "user-circle",
    UserId => "user-id",
    UsersGroupRounded => "users-group-rounded",
    Videocamera => "videocamera",
}

impl From<Glyph> for gpui_kit::component::Icon {
    fn from(glyph: Glyph) -> Self {
        Self::empty().path(glyph.path())
    }
}

impl Glyph {
    /// Asset path, for components that take one.
    pub fn path(self) -> SharedString {
        format!("{PREFIX}{}", self.name()).into()
    }
}

/// See [`glyph`].
#[derive(IntoElement)]
pub struct GlyphIcon {
    glyph: Glyph,
    style: StyleRefinement,
    transformation: Option<Transformation>,
}

impl GlyphIcon {
    pub fn with_transformation(mut self, transformation: Transformation) -> Self {
        self.transformation = Some(transformation);
        self
    }
}

impl Styled for GlyphIcon {
    fn style(&mut self) -> &mut StyleRefinement {
        &mut self.style
    }
}

impl RenderOnce for GlyphIcon {
    fn render(self, window: &mut Window, _cx: &mut App) -> impl IntoElement {
        let mut icon = svg().path(self.glyph.path()).flex_none().text_color(window.text_style().color);
        if let Some(transformation) = self.transformation {
            icon = icon.with_transformation(transformation);
        }
        icon.style().refine(&self.style);
        icon
    }
}

/// Monochrome icon that inherits the text colour unless `.text_color(..)` is set.
pub fn glyph(name: Glyph, size: impl Into<Pixels>) -> GlyphIcon {
    GlyphIcon { glyph: name, style: StyleRefinement::default(), transformation: None }.size(size.into())
}

/// Full-colour provider logo.
pub fn provider_logo(provider: ProviderId, size: impl Into<Pixels>) -> AnyElement {
    raster(size.into(), move |px| RasterKey::Logo(provider, px)).into_any_element()
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;

    #[test]
    fn loads_app_icons_before_the_kit_ones() {
        for glyph in Glyph::ALL {
            let svg = Assets.load(&glyph.path()).unwrap().unwrap();
            assert!(std::str::from_utf8(&svg).unwrap().contains("<svg"), "{glyph:?}");
        }
        assert!(Assets.load("icons/check.svg").unwrap().is_some());
        assert_eq!(Assets.list("app/").unwrap().len(), Glyph::ALL.len());
    }
}
