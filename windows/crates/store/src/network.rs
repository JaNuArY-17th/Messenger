//! Reports when the computer goes offline or comes back.
use std::ffi::c_void;
use std::ptr::null_mut;

use gpui_kit::*;
use windows_sys::Win32::Foundation::HANDLE;
use windows_sys::Win32::NetworkManagement::IpHelper::{CancelMibChangeNotify2, NotifyNetworkConnectivityHintChange};
use windows_sys::Win32::Networking::WinSock::{NL_NETWORK_CONNECTIVITY_HINT, NetworkConnectivityLevelHintNone};

use crate::Session;

/// Calls `on_change` with the new availability on every change, and once at the start only when
/// the computer is offline. Dropping the task stops it.
pub(crate) fn watch(cx: &mut Context<Session>, on_change: fn(&mut Session, bool, &mut Context<Session>)) -> Task<()> {
    let Some(monitor) = Monitor::new() else { return Task::ready(()) };
    cx.spawn(async move |this, cx| {
        let mut online = true;
        while let Ok(now) = monitor.changes.recv().await {
            if std::mem::replace(&mut online, now) != now
                && this.update(cx, |session, cx| on_change(session, now, cx)).is_err()
            {
                return;
            }
        }
    })
}

struct Monitor {
    changes: async_channel::Receiver<bool>,
    sender: *mut async_channel::Sender<bool>,
    handle: HANDLE,
}

impl Monitor {
    fn new() -> Option<Self> {
        let (sender, changes) = async_channel::unbounded();
        let sender = Box::into_raw(Box::new(sender));
        let mut handle = null_mut();
        // SAFETY: `sender` stays valid until `drop` has cancelled the callback.
        let status = unsafe { NotifyNetworkConnectivityHintChange(Some(changed), sender.cast(), 1, &mut handle) };
        if status != 0 {
            // SAFETY: registration failed, so nothing else uses the pointer.
            drop(unsafe { Box::from_raw(sender) });
            return None;
        }
        Some(Self { changes, sender, handle })
    }
}

impl Drop for Monitor {
    fn drop(&mut self) {
        // SAFETY: cancelling waits for running callbacks, so the sender is unused afterwards.
        unsafe {
            CancelMibChangeNotify2(self.handle);
            drop(Box::from_raw(self.sender));
        }
    }
}

unsafe extern "system" fn changed(context: *const c_void, hint: NL_NETWORK_CONNECTIVITY_HINT) {
    // SAFETY: `context` is the sender owned by `Monitor`.
    let sender = unsafe { &*context.cast::<async_channel::Sender<bool>>() };
    // Windows reports "local access only" on networks that block its probe, so only a complete
    // loss of connectivity counts as offline.
    let _ = sender.try_send(hint.ConnectivityLevel != NetworkConnectivityLevelHintNone);
}

#[cfg(test)]
mod tests {
    #[test]
    fn monitor_reports_the_initial_state_and_stops() {
        let monitor = super::Monitor::new().unwrap();
        assert!(monitor.changes.recv_blocking().is_ok());
    }
}
