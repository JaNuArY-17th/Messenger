//! Translucent window backdrop (Mica or acrylic), the Windows counterpart of Liquid Glass.
use std::sync::LazyLock;

use gpui_kit::*;
use raw_window_handle::{HasWindowHandle, RawWindowHandle};
use windows::Win32::Foundation::HWND;
use windows::Win32::Graphics::Dwm::{DWMWA_USE_IMMERSIVE_DARK_MODE, DwmSetWindowAttribute};
use windows::core::BOOL;

/// What shows through the translucent parts of a window.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Backdrop {
    /// Nothing: colours must be opaque.
    Solid,
    /// Wallpaper tint, always close to the light or dark base colour.
    Mica,
    /// Blurred view of whatever is behind the window, of any brightness.
    Acrylic,
}

static BUILD: LazyLock<u32> = LazyLock::new(|| windows_version::OsVersion::current().build);

impl Backdrop {
    pub fn current(translucent: bool) -> Self {
        match *BUILD {
            _ if !translucent => Self::Solid,
            22621.. => Self::Mica,
            17763.. => Self::Acrylic,
            _ => Self::Solid,
        }
    }

    pub fn appearance(self) -> WindowBackgroundAppearance {
        match self {
            Self::Solid => WindowBackgroundAppearance::Opaque,
            Self::Mica => WindowBackgroundAppearance::MicaBackdrop,
            Self::Acrylic => WindowBackgroundAppearance::Blurred,
        }
    }

    /// Gives `window` this backdrop in the app's appearance, which may differ from the system's.
    pub fn apply(self, dark: bool, window: &Window) {
        // Mica stays on until its own attribute is cleared, which only the Mica calls touch.
        window.set_background_appearance(self.appearance());
        let Ok(handle) = HasWindowHandle::window_handle(window) else { return };
        let RawWindowHandle::Win32(handle) = handle.as_raw() else { return };
        let dark = BOOL::from(dark);
        // SAFETY: the handle belongs to a live window and the attribute takes a BOOL.
        let _ = unsafe {
            DwmSetWindowAttribute(
                HWND(handle.hwnd.get() as _),
                DWMWA_USE_IMMERSIVE_DARK_MODE,
                (&raw const dark).cast(),
                size_of::<BOOL>() as u32,
            )
        };
    }
}
