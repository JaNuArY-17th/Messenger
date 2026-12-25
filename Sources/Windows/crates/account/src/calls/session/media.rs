//! Who may use the camera and microphone.
use gpui_kit::*;
use messenger_core::l10n::language;
use messenger_core::model::CallPhase;
use windows::Win32::Foundation::ERROR_SUCCESS;
use windows::Win32::System::Registry::{HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE, RRF_RT_REG_SZ, RegGetValueW};
use windows::core::{HSTRING, w};

use super::{CallSession, account_matches};
use crate::calls::site;
use crate::web::{Device, PermissionAsk};

impl CallSession {
    /// The user's answer to the page asking for the camera or microphone.
    pub fn answer_devices(&mut self, allow: bool, cx: &mut Context<Self>) {
        if allow {
            self.media_allowed = true;
            for ask in self.consent.drain(..) {
                if !self.granted.contains(&ask.device) {
                    self.granted.push(ask.device);
                }
                ask.allow();
            }
        } else {
            self.consent.clear();
        }
        cx.notify();
    }

    /// Whether a page may use the camera or microphone now: only for a call the user started or answered,
    /// and only on the provider's own pages.
    pub(super) fn may_use_media(&self, ask: &PermissionAsk) -> bool {
        let provider = self.account.provider;
        // Answering on the visible web page instead of the button still gets the question below.
        let answering_on_page = self.showing_web && self.phase == CallPhase::Incoming;
        !self.stopped
            && !self.signing_in
            && (self.media_allowed || answering_on_page)
            && site::trusted(provider, &ask.uri)
            && self.page.as_ref().is_some_and(|page| site::trusted(provider, &page.url()))
    }

    /// Asks the user before the first use of each device; a request that is dropped is denied.
    pub(super) fn permission(&mut self, ask: PermissionAsk, cx: &mut Context<Self>) {
        let Some(page) = self.page.clone().filter(|_| self.may_use_media(&ask)) else { return };
        let account = self.account.clone();
        cx.spawn(async move |this, cx| {
            if !account_matches(&page, &account).await {
                return;
            }
            let _ = this.update(cx, |this, cx| {
                if !this.may_use_media(&ask) {
                    return;
                }
                if blocked_by_windows(ask.device) {
                    this.notice = Some(match ask.device {
                        Device::Microphone => language().pick(
                            "Micrô đang bị tắt trong Cài đặt quyền riêng tư của Windows.",
                            "Microphone access is off in Windows privacy settings.",
                        ),
                        Device::Camera => language().pick(
                            "Camera đang bị tắt trong Cài đặt quyền riêng tư của Windows.",
                            "Camera access is off in Windows privacy settings.",
                        ),
                    });
                }
                if this.media_allowed && this.granted.contains(&ask.device) {
                    ask.allow();
                } else {
                    this.consent.push(ask);
                    this.show(cx);
                }
                cx.notify();
            });
        })
        .detach();
    }
}

fn blocked_by_windows(device: Device) -> bool {
    let capability = match device {
        Device::Microphone => "microphone",
        Device::Camera => "webcam",
    };
    let store = r"SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore";
    [HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE].into_iter().any(|root| {
        ["", r"\NonPackaged"].into_iter().any(|suffix| {
            let key = HSTRING::from(format!(r"{store}\{capability}{suffix}"));
            let mut value = [0u16; 16];
            let mut bytes = size_of_val(&value) as u32;
            let data = value.as_mut_ptr().cast();
            // SAFETY: the buffer and its size in bytes describe `value`.
            let status =
                unsafe { RegGetValueW(root, &key, w!("Value"), RRF_RT_REG_SZ, None, Some(data), Some(&mut bytes)) };
            status == ERROR_SUCCESS && String::from_utf16_lossy(&value).trim_end_matches('\0') == "Deny"
        })
    })
}
