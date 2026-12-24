//! One account's call page and window: opening, the user's commands and what the page reports.
use std::path::PathBuf;
use std::rc::Rc;
use std::time::Instant;

use anyhow::{Context as _, Result};
use futures::StreamExt as _;
use futures::channel::mpsc;
use gpui_kit::*;
use messenger_core::l10n::language;
use messenger_core::model::{AccountId, CallDestination, CallKind, CallPhase};
use messenger_core::process::data_root;
use messenger_store::media::MediaFetcher;
use raw_window_handle::{HasWindowHandle, RawWindowHandle};
use sha2::{Digest as _, Sha256};
use windows::Win32::Foundation::HWND;
use windows::Win32::UI::WindowsAndMessaging::{SW_HIDE, SW_SHOW, ShowWindowAsync};

use super::site;
use super::view::CallView;
use crate::web::{self, Device, Page, PageEvent, PermissionAsk};

mod commands;
mod media;
mod monitor;
mod sign_in;

use sign_in::{account_matches, restore_cookies};

/// Far enough left that the page keeps its size and keeps running without being seen.
const OFFSCREEN: i32 = 20_000;

/// Emitted when someone starts calling this account.
pub struct Ringing;

pub struct CallSession {
    account: AccountId,
    fetcher: MediaFetcher,
    window: Option<(AnyWindowHandle, HWND)>,
    page: Option<Rc<Page>>,
    /// Where the web view goes inside the window, in device pixels: x, y, width, height.
    area: [i32; 4],
    phase: CallPhase,
    kind: CallKind,
    title: String,
    /// The call still to be placed once its conversation page is ready.
    pending: Option<CallDestination>,
    /// The last call the user asked for, so it can be placed again.
    retry: Option<CallDestination>,
    requested_at: Instant,
    missing_end: u8,
    booting: bool,
    loaded: bool,
    has_loaded_once: bool,
    authenticated: bool,
    signing_in: bool,
    media_allowed: bool,
    dismissing: bool,
    answering: bool,
    stopped: bool,
    erase: bool,
    wants_show: bool,
    retried_cookies: bool,
    retried_navigation: bool,
    muted: bool,
    camera_off: bool,
    video_visible: bool,
    showing_web: bool,
    /// Camera and microphone requests waiting for the user's answer.
    consent: Vec<PermissionAsk>,
    granted: Vec<Device>,
    notice: Option<&'static str>,
}

impl EventEmitter<Ringing> for CallSession {}

impl CallSession {
    pub fn new(account: AccountId, fetcher: MediaFetcher, cx: &mut Context<Self>) -> Self {
        let mut session = Self {
            account,
            fetcher,
            window: None,
            page: None,
            area: [0, 0, 900, 650],
            phase: CallPhase::Preparing,
            kind: CallKind::Audio,
            title: String::new(),
            pending: None,
            retry: None,
            requested_at: Instant::now(),
            missing_end: 0,
            booting: false,
            loaded: false,
            has_loaded_once: false,
            authenticated: false,
            signing_in: false,
            media_allowed: false,
            dismissing: false,
            answering: false,
            stopped: false,
            erase: false,
            wants_show: false,
            retried_cookies: false,
            retried_navigation: false,
            muted: false,
            camera_off: false,
            video_visible: false,
            showing_web: false,
            consent: Vec::new(),
            granted: Vec::new(),
            notice: None,
        };
        session.boot(cx);
        session
    }

    pub fn account(&self) -> &AccountId {
        &self.account
    }

    pub fn fetcher(&self) -> MediaFetcher {
        self.fetcher.clone()
    }

    pub fn phase(&self) -> &CallPhase {
        &self.phase
    }

    pub fn kind(&self) -> CallKind {
        self.kind
    }

    pub fn title(&self) -> &str {
        &self.title
    }

    pub fn retry_destination(&self) -> Option<&CallDestination> {
        self.retry.as_ref()
    }

    pub fn muted(&self) -> bool {
        self.muted
    }

    pub fn camera_off(&self) -> bool {
        self.camera_off
    }

    pub fn notice(&self) -> Option<&'static str> {
        self.notice
    }

    pub fn showing_web(&self) -> bool {
        self.showing_web
    }

    pub fn web_visible(&self) -> bool {
        self.page.is_some() && (self.video_visible || self.showing_web)
    }

    /// Whether the page is waiting for the microphone and for the camera.
    pub fn asked_devices(&self) -> (bool, bool) {
        let asked = |device| self.consent.iter().any(|ask| ask.device == device);
        (asked(Device::Microphone), asked(Device::Camera))
    }

    pub fn is_busy(&self) -> bool {
        matches!(self.phase, CallPhase::Incoming | CallPhase::InCall | CallPhase::Opening)
    }

    // -----------------------------------------------------------------------------------------
    // Window and page

    /// Creates the hidden window and its page, then watches the page until the session stops.
    fn boot(&mut self, cx: &mut Context<Self>) {
        if self.booting {
            return;
        }
        self.booting = true;
        let this = cx.entity();
        cx.spawn(async move |_, cx| {
            if let Err(error) = Self::run(&this, cx).await {
                log::warn!("could not open the call page: {error:#}");
                this.update(cx, |this, cx| {
                    this.booting = false;
                    let message = language().pick(
                        "Không mở được trang gọi. Hãy kiểm tra Microsoft Edge WebView2 Runtime.",
                        "The call page could not be opened. Check the Microsoft Edge WebView2 Runtime.",
                    );
                    this.fail(message, cx);
                });
            }
        })
        .detach();
    }

    async fn run(this: &Entity<Self>, cx: &mut AsyncApp) -> Result<()> {
        let hwnd = Self::open_window(this, cx).await?;
        let account = this.update(cx, |this, _| this.account.clone());
        let provider = account.provider;
        let data_dir: PathBuf = data_root()?.join("Calls");
        let (sender, mut events) = mpsc::unbounded();
        let filter: web::NavigationFilter = Rc::new(move |url: &str| site::allows_navigation(provider, url));
        let page = Rc::new(web::create(hwnd, &data_dir, profile_name(&account), filter, sender).await?);

        if this.update(cx, |this, _| this.stopped) {
            // Signed out or quitting while the page was being created.
            if this.update(cx, |this, _| this.erase) {
                page.clear_data().await;
            }
            page.close();
            this.update(cx, |this, cx| this.close_window(cx));
            return Ok(());
        }
        this.update(cx, |this, cx| {
            this.booting = false;
            this.page = Some(page.clone());
            this.apply_bounds();
            cx.notify();
        });
        let listener = this.clone();
        cx.spawn(async move |cx| {
            while let Some(event) = events.next().await {
                listener.update(cx, |this, cx| {
                    if !this.stopped {
                        this.handle(event, cx);
                    }
                });
            }
        })
        .detach();
        Self::prepare(this, &page, cx).await;
        Self::watch(this, &page, cx).await;
        Ok(())
    }

    async fn open_window(this: &Entity<Self>, cx: &mut AsyncApp) -> Result<HWND> {
        if let Some((_, hwnd)) = this.update(cx, |this, _| this.window) {
            return Ok(hwnd);
        }
        let session = this.clone();
        let opening = cx.update(|cx| {
            let title = format!("{} Calls", session.read(cx).account.provider.title());
            let options = WindowOptions {
                window_bounds: Some(WindowBounds::centered(None, size(px(900.), px(650.)), cx)),
                window_min_size: Some(size(px(440.), px(320.))),
                titlebar: Some(TitlebarOptions { title: Some(title.into()), ..Default::default() }),
                show: false,
                focus: false,
                ..Default::default()
            };
            gpui_kit::open_window(options, cx, move |_, cx| cx.new(|cx| CallView::new(session, cx)))
        });
        let (handle, _) = opening.await?;
        let hwnd = handle.update(cx, |_, window, cx| {
            let hwnd = match HasWindowHandle::window_handle(window).ok()?.as_raw() {
                RawWindowHandle::Win32(handle) => HWND(handle.hwnd.get() as _),
                _ => return None,
            };
            // Closing only hides: the page keeps listening for calls.
            window.on_window_should_close(cx, move |_, _| {
                // SAFETY: posts to a window of this thread; fails harmlessly once it is gone.
                let _ = unsafe { ShowWindowAsync(hwnd, SW_HIDE) };
                false
            });
            Some(hwnd)
        })?;
        let hwnd = hwnd.context("the call window has no handle")?;
        this.update(cx, |this, cx| {
            this.window = Some((handle, hwnd));
            if this.wants_show {
                this.show(cx);
            }
        });
        Ok(hwnd)
    }

    /// Brings the call window forward, now or as soon as it exists.
    pub fn show(&mut self, cx: &mut Context<Self>) {
        self.wants_show = true;
        let Some((handle, hwnd)) = self.window else { return };
        // Deferred: activating a window inside an update would re-enter GPUI.
        cx.defer(move |cx| {
            // SAFETY: posts to a window of this thread.
            let _ = unsafe { ShowWindowAsync(hwnd, SW_SHOW) };
            let _ = handle.update(cx, |_, window, _| window.activate_window());
        });
    }

    fn close_window(&mut self, cx: &mut Context<Self>) {
        if let Some((handle, _)) = self.window.take() {
            cx.defer(move |cx| {
                let _ = handle.update(cx, |_, window, _| window.remove_window());
            });
        }
    }

    /// Ends the session for good. `erase` also wipes the account's web data.
    pub fn stop(&mut self, erase: bool, cx: &mut Context<Self>) {
        self.stopped = true;
        self.erase = erase;
        self.revoke();
        match self.page.take() {
            Some(page) if erase => {
                let this = cx.entity();
                cx.spawn(async move |_, cx| {
                    page.clear_data().await;
                    page.close();
                    this.update(cx, |this, cx| this.close_window(cx));
                })
                .detach();
            }
            Some(page) => {
                page.close();
                self.close_window(cx);
            }
            // The page is still being created inside this window; `run` finishes the job.
            None if erase && self.booting => {}
            None => self.close_window(cx),
        }
    }

    /// Records where the view draws the page.
    pub fn place(&mut self, area: [i32; 4]) {
        self.area = area;
        self.apply_bounds();
    }

    fn apply_bounds(&self) {
        let Some(page) = &self.page else { return };
        let [x, y, width, height] = self.area;
        let x = if self.web_visible() { x } else { x - OFFSCREEN };
        page.set_bounds(x, y, width, height);
    }

    fn navigate(&mut self, url: &str) {
        if let Some(page) = &self.page {
            self.loaded = false;
            page.navigate(url);
        }
    }

    fn home(&self) -> &'static str {
        site::home(self.account.provider)
    }

    /// Takes camera and microphone away and refuses whatever is waiting.
    fn revoke(&mut self) {
        self.media_allowed = false;
        self.consent.clear();
    }

    fn fail(&mut self, message: &str, cx: &mut Context<Self>) {
        self.revoke();
        self.loaded = false;
        self.signing_in = false;
        self.showing_web = false;
        self.video_visible = false;
        self.phase = CallPhase::Failed(message.to_owned());
        cx.notify();
    }

    // -----------------------------------------------------------------------------------------
    // Page events

    fn handle(&mut self, event: PageEvent, cx: &mut Context<Self>) {
        match event {
            PageEvent::Loading => self.loaded = false,
            PageEvent::Loaded(true) => self.page_loaded(cx),
            PageEvent::Loaded(false) => {
                let message = language().pick(
                    "Không tải được trang gọi. Hãy kết nối lại.",
                    "The call page could not be loaded. Reconnect to retry.",
                );
                self.fail(message, cx);
            }
            PageEvent::Crashed => {
                let message = language()
                    .pick("Trang gọi đã dừng. Hãy kết nối lại.", "The call page stopped. Reconnect to retry.");
                self.fail(message, cx);
            }
            PageEvent::Permission(ask) => self.permission(ask, cx),
        }
    }
}

/// The profile of one account: stable, and free of the account id itself.
fn profile_name(account: &AccountId) -> String {
    let key = format!("messenger-native-calls:{}:{}", account.provider, account.value);
    let digest = Sha256::digest(key.as_bytes());
    digest.iter().take(16).fold("call-".to_owned(), |name, byte| name + &format!("{byte:02x}"))
}

#[cfg(test)]
mod tests {
    // Not `super::*`: gpui's own `test` attribute would shadow the standard one.
    use super::profile_name;
    use messenger_core::model::{AccountId, ProviderId};

    #[test]
    fn profile_names_are_stable_and_hide_the_account() {
        let account = AccountId { provider: ProviderId::Messenger, value: "100012345".into() };
        let name = profile_name(&account);
        assert_eq!(name, profile_name(&account));
        assert_eq!(name.len(), 37);
        assert!(!name.contains("100012345"));
        assert_ne!(name, profile_name(&AccountId { provider: ProviderId::Instagram, ..account }));
    }
}
