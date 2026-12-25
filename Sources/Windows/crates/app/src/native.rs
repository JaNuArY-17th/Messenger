//! Win32 pieces GPUI has no API for: single instance, hide-to-tray and the taskbar badge.
use raw_window_handle::{HasWindowHandle, RawWindowHandle};
use windows::Win32::Foundation::{CloseHandle, ERROR_ALREADY_EXISTS, GetLastError, HANDLE, HWND};
use windows::Win32::Graphics::Gdi::{CreateBitmap, DeleteObject};
use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance};
use windows::Win32::System::Threading::{CreateEventW, INFINITE, SetEvent, WaitForSingleObject};
use windows::Win32::UI::Shell::{ITaskbarList3, TaskbarList};
use windows::Win32::UI::WindowsAndMessaging::{
    ASFW_ANY, AllowSetForegroundWindow, CreateIconIndirect, DestroyIcon, HICON, ICONINFO, IsIconic, SW_HIDE,
    SW_RESTORE, SW_SHOW, SetForegroundWindow, ShowWindow,
};
use windows::core::{HSTRING, PCWSTR, w};

/// Held by the first running copy. Later copies signal it to show its window, then exit.
pub struct Instance {
    event: HANDLE,
}

// SAFETY: an event handle may be used from any thread.
unsafe impl Send for Instance {}

impl Instance {
    /// `None` when another copy is already running; that copy has been asked to come forward.
    pub fn acquire() -> Option<Self> {
        unsafe {
            let event = CreateEventW(None, false, false, w!("Local\\MessengerNative.Activate")).ok()?;
            if GetLastError() == ERROR_ALREADY_EXISTS {
                let _ = AllowSetForegroundWindow(ASFW_ANY);
                let _ = SetEvent(event);
                let _ = CloseHandle(event);
                return None;
            }
            Some(Self { event })
        }
    }

    /// Calls `on_activate` from a background thread each time another copy is launched.
    pub fn listen(self, on_activate: impl Fn() + Send + 'static) {
        std::thread::spawn(move || {
            let this = self;
            while unsafe { WaitForSingleObject(this.event, INFINITE) }.0 == 0 {
                on_activate();
            }
        });
    }
}

/// The main window's handle, for the few calls GPUI doesn't wrap.
#[derive(Clone, Copy)]
pub struct NativeWindow(HWND);

impl NativeWindow {
    pub fn of(window: &gpui_kit::Window) -> Option<Self> {
        match HasWindowHandle::window_handle(window).ok()?.as_raw() {
            RawWindowHandle::Win32(handle) => Some(Self(HWND(handle.hwnd.get() as _))),
            _ => None,
        }
    }

    pub fn hide(self) {
        unsafe {
            let _ = ShowWindow(self.0, SW_HIDE);
        }
    }

    pub fn show(self) {
        unsafe {
            let _ = ShowWindow(self.0, if IsIconic(self.0).as_bool() { SW_RESTORE } else { SW_SHOW });
            let _ = SetForegroundWindow(self.0);
        }
    }

    /// Shows or clears the unread dot on the taskbar button.
    pub fn set_badge(self, unread: usize) -> windows::core::Result<()> {
        unsafe {
            let taskbar: ITaskbarList3 = CoCreateInstance(&TaskbarList, None, CLSCTX_INPROC_SERVER)?;
            taskbar.HrInit()?;
            if unread == 0 {
                return taskbar.SetOverlayIcon(self.0, HICON::default(), PCWSTR::null());
            }
            let icon = icon_from_rgba(&dot(BADGE_SIZE, BADGE_SIZE as f32 / 2.), BADGE_SIZE)?;
            let result = taskbar.SetOverlayIcon(self.0, icon, &HSTRING::from(format!("{unread} unread")));
            let _ = DestroyIcon(icon);
            result
        }
    }
}

const BADGE_SIZE: usize = 32;
const BADGE_COLOR: [u8; 3] = [0xFA, 0x38, 0x3E];

/// Anti-aliased red dot, filling a `size`-pixel square, as straight-alpha RGBA.
pub fn dot(size: usize, radius: f32) -> Vec<u8> {
    let center = size as f32 / 2.;
    let mut rgba = Vec::with_capacity(size * size * 4);
    for y in 0..size {
        for x in 0..size {
            let distance = (x as f32 + 0.5 - center).hypot(y as f32 + 0.5 - center);
            let alpha = (radius - distance + 0.5).clamp(0., 1.);
            rgba.extend_from_slice(&BADGE_COLOR);
            rgba.push((alpha * 255.) as u8);
        }
    }
    rgba
}

fn icon_from_rgba(rgba: &[u8], size: usize) -> windows::core::Result<HICON> {
    let bgra: Vec<u8> = rgba.chunks_exact(4).flat_map(|p| [p[2], p[1], p[0], p[3]]).collect();
    let mask = vec![0u8; size.div_ceil(16) * 2 * size];
    unsafe {
        let color = CreateBitmap(size as i32, size as i32, 1, 32, Some(bgra.as_ptr().cast()));
        let mask = CreateBitmap(size as i32, size as i32, 1, 1, Some(mask.as_ptr().cast()));
        let info = ICONINFO { fIcon: true.into(), hbmColor: color, hbmMask: mask, ..Default::default() };
        let icon = CreateIconIndirect(&info);
        let _ = DeleteObject(color.into());
        let _ = DeleteObject(mask.into());
        icon
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dot_is_opaque_inside_and_clear_at_corners() {
        let rgba = dot(32, 16.);
        assert_eq!(rgba.len(), 32 * 32 * 4);
        assert_eq!(rgba[3], 0);
        assert_eq!(rgba[(16 * 32 + 16) * 4 + 3], 255);
    }
}
