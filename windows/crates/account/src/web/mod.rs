//! WebView2 hosting without nested message loops: every result arrives through a callback.
//!
//! The page is locked down: no host objects, devtools, downloads, popups, external apps or screen capture.
//! Camera and microphone requests are handed to the owner, who denies them by dropping them.
use std::cell::RefCell;
use std::collections::HashSet;
use std::future::Future;
use std::path::Path;
use std::rc::Rc;

use anyhow::{Result, anyhow};
use futures::channel::{mpsc, oneshot};
use webview2_com::Microsoft::Web::WebView2::Win32::*;
use webview2_com::{
    BasicAuthenticationRequestedEventHandler, ClearBrowsingDataCompletedHandler,
    ClientCertificateRequestedEventHandler, CoreWebView2EnvironmentOptions,
    CreateCoreWebView2ControllerCompletedHandler, CreateCoreWebView2EnvironmentCompletedHandler,
    DownloadStartingEventHandler, ExecuteScriptCompletedHandler, GetCookiesCompletedHandler,
    LaunchingExternalUriSchemeEventHandler, NavigationCompletedEventHandler, NavigationStartingEventHandler,
    NewWindowRequestedEventHandler, PermissionRequestedEventHandler, ProcessFailedEventHandler,
    ScreenCaptureStartingEventHandler, ServerCertificateErrorDetectedEventHandler, take_pwstr,
};
use windows::Win32::Foundation::{E_POINTER, HWND, RECT};
use windows::core::{BOOL, HSTRING, Interface, PCWSTR, PWSTR};

/// Keeps a hidden page alive enough to notice incoming calls and lets call audio start by itself.
const BROWSER_ARGUMENTS: &str = "--autoplay-policy=no-user-gesture-required --disable-background-timer-throttling \
     --disable-renderer-backgrounding --disable-backgrounding-occluded-windows \
     --disable-features=CalculateNativeWinOcclusion";

/// Which addresses a page, its frames and its popups may open.
pub type NavigationFilter = Rc<dyn Fn(&str) -> bool>;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Device {
    Microphone,
    Camera,
}

/// A page waiting for camera or microphone access. Dropping it denies the request.
pub struct PermissionAsk {
    pub device: Device,
    /// Origin of the frame that asks.
    pub uri: String,
    args: ICoreWebView2PermissionRequestedEventArgs,
    deferral: Option<ICoreWebView2Deferral>,
}

impl PermissionAsk {
    pub fn allow(mut self) {
        self.finish(true);
    }

    fn finish(&mut self, allow: bool) {
        let Some(deferral) = self.deferral.take() else { return };
        let state = if allow { COREWEBVIEW2_PERMISSION_STATE_ALLOW } else { COREWEBVIEW2_PERMISSION_STATE_DENY };
        // SAFETY: COM calls on the UI thread that created the objects.
        unsafe {
            let _ = self.args.SetState(state);
            let _ = deferral.Complete();
        }
    }
}

impl Drop for PermissionAsk {
    fn drop(&mut self) {
        self.finish(false);
    }
}

pub enum PageEvent {
    Loading,
    /// A page finished loading; `false` when it could not be loaded.
    Loaded(bool),
    Crashed,
    Permission(PermissionAsk),
}

pub struct Cookie {
    pub name: String,
    pub value: String,
    pub domain: String,
}

/// One WebView2 view inside a window the caller owns. Closed on drop.
pub struct Page {
    controller: ICoreWebView2Controller,
    view: ICoreWebView2,
}

impl Drop for Page {
    fn drop(&mut self) {
        self.close();
    }
}

type Reply = Rc<RefCell<Option<oneshot::Sender<Result<Page>>>>>;

fn reply(sender: &Reply, result: Result<Page>) {
    if let Some(sender) = sender.borrow_mut().take() {
        let _ = sender.send(result);
    }
}

/// Creates a view in `parent` with a persistent profile of its own.
pub fn create(
    parent: HWND,
    data_dir: &Path,
    profile: String,
    filter: NavigationFilter,
    events: mpsc::UnboundedSender<PageEvent>,
) -> impl Future<Output = Result<Page>> + use<> {
    let (sender, receiver) = oneshot::channel();
    let sender: Reply = Rc::new(RefCell::new(Some(sender)));
    let done = sender.clone();
    let completed = CreateCoreWebView2EnvironmentCompletedHandler::create(Box::new(move |result, environment| {
        let started = result.and_then(|()| {
            let environment = environment.ok_or(E_POINTER)?;
            create_controller(environment, parent, &profile, filter, events, done.clone())
        });
        if let Err(error) = started {
            reply(&done, Err(error.into()));
        }
        Ok(())
    }));
    let options = CoreWebView2EnvironmentOptions::default();
    // SAFETY: the options are not shared yet.
    unsafe { options.set_additional_browser_arguments(BROWSER_ARGUMENTS.into()) };
    let options: ICoreWebView2EnvironmentOptions = options.into();
    let data_dir = HSTRING::from(data_dir.as_os_str());
    // SAFETY: the strings and handler outlive the call.
    let started = unsafe { CreateCoreWebView2EnvironmentWithOptions(PCWSTR::null(), &data_dir, &options, &completed) };
    if let Err(error) = started {
        reply(&sender, Err(error.into()));
    }
    async move { receiver.await.map_err(|_| anyhow!("WebView2 did not answer"))? }
}

fn create_controller(
    environment: ICoreWebView2Environment,
    parent: HWND,
    profile: &str,
    filter: NavigationFilter,
    events: mpsc::UnboundedSender<PageEvent>,
    done: Reply,
) -> windows::core::Result<()> {
    let environment: ICoreWebView2Environment10 = environment.cast()?;
    let completed = CreateCoreWebView2ControllerCompletedHandler::create(Box::new(move |result, controller| {
        let page = result.and_then(|()| {
            let controller = controller.ok_or(E_POINTER)?;
            // SAFETY: a fresh controller on the UI thread.
            let view = unsafe { controller.CoreWebView2()? };
            let page = Page { controller, view };
            page.lock_down(filter, events)?;
            Ok(page)
        });
        reply(&done, page.map_err(Into::into));
        Ok(())
    }));
    // SAFETY: COM calls on the UI thread; the arguments outlive them.
    unsafe {
        let options = environment.CreateCoreWebView2ControllerOptions()?;
        options.SetProfileName(&HSTRING::from(profile))?;
        environment.CreateCoreWebView2ControllerWithOptions(parent, &options, &completed)
    }
}

/// Takes a string WebView2 allocated; empty when the call failed.
fn read(get: impl FnOnce(*mut PWSTR) -> windows::core::Result<()>) -> String {
    let mut value = PWSTR::null();
    match get(&mut value) {
        Ok(()) => take_pwstr(value),
        Err(_) => String::new(),
    }
}

impl Page {
    fn lock_down(
        &self,
        filter: NavigationFilter,
        events: mpsc::UnboundedSender<PageEvent>,
    ) -> windows::core::Result<()> {
        let view = &self.view;
        let mut token = 0;
        let blocked = Rc::new(RefCell::new(HashSet::<u64>::new()));
        // SAFETY: COM calls on the UI thread; WebView2 keeps the handlers it is given.
        unsafe {
            let settings = view.Settings()?;
            settings.SetAreDevToolsEnabled(false)?;
            settings.SetAreDefaultContextMenusEnabled(false)?;
            settings.SetAreDefaultScriptDialogsEnabled(false)?;
            settings.SetAreHostObjectsAllowed(false)?;
            settings.SetIsWebMessageEnabled(false)?;
            settings.SetIsStatusBarEnabled(false)?;
            settings.cast::<ICoreWebView2Settings3>()?.SetAreBrowserAcceleratorKeysEnabled(false)?;
            let settings: ICoreWebView2Settings4 = settings.cast()?;
            settings.SetIsPasswordAutosaveEnabled(false)?;
            settings.SetIsGeneralAutofillEnabled(false)?;

            let (allows, rejected, sender) = (filter.clone(), blocked.clone(), events.clone());
            let starting = NavigationStartingEventHandler::create(Box::new(move |_, args| {
                let Some(args) = args else { return Ok(()) };
                if allows(&read(|out| args.Uri(out))) {
                    let _ = sender.unbounded_send(PageEvent::Loading);
                } else {
                    let mut id = 0;
                    args.NavigationId(&mut id)?;
                    rejected.borrow_mut().insert(id);
                    args.SetCancel(true)?;
                }
                Ok(())
            }));
            view.add_NavigationStarting(&starting, &mut token)?;
            let allows = filter.clone();
            let frame = NavigationStartingEventHandler::create(Box::new(move |_, args| {
                let Some(args) = args else { return Ok(()) };
                if !allows(&read(|out| args.Uri(out))) {
                    args.SetCancel(true)?;
                }
                Ok(())
            }));
            view.add_FrameNavigationStarting(&frame, &mut token)?;

            let sender = events.clone();
            let completed = NavigationCompletedEventHandler::create(Box::new(move |_, args| {
                let Some(args) = args else { return Ok(()) };
                let mut id = 0;
                args.NavigationId(&mut id)?;
                let mut ok = BOOL::default();
                args.IsSuccess(&mut ok)?;
                let mut status = COREWEBVIEW2_WEB_ERROR_STATUS::default();
                args.WebErrorStatus(&mut status)?;
                let superseded = status == COREWEBVIEW2_WEB_ERROR_STATUS_OPERATION_CANCELED;
                if !blocked.borrow_mut().remove(&id) && (ok.as_bool() || !superseded) {
                    let _ = sender.unbounded_send(PageEvent::Loaded(ok.as_bool()));
                }
                Ok(())
            }));
            view.add_NavigationCompleted(&completed, &mut token)?;

            let sender = events.clone();
            let crashed = ProcessFailedEventHandler::create(Box::new(move |_, args| {
                let Some(args) = args else { return Ok(()) };
                let mut kind = COREWEBVIEW2_PROCESS_FAILED_KIND::default();
                args.ProcessFailedKind(&mut kind)?;
                if kind == COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED
                    || kind == COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED
                {
                    let _ = sender.unbounded_send(PageEvent::Crashed);
                }
                Ok(())
            }));
            view.add_ProcessFailed(&crashed, &mut token)?;

            // Popups never open a window: an allowed address replaces the current page instead.
            let popup = NewWindowRequestedEventHandler::create(Box::new(move |view, args| {
                let Some(args) = args else { return Ok(()) };
                args.SetHandled(true)?;
                let uri = read(|out| args.Uri(out));
                if let Some(view) = view
                    && filter(&uri)
                {
                    view.Navigate(&HSTRING::from(uri))?;
                }
                Ok(())
            }));
            view.add_NewWindowRequested(&popup, &mut token)?;

            let permission = PermissionRequestedEventHandler::create(Box::new(move |_, args| {
                let Some(args) = args else { return Ok(()) };
                // Never remembered, and never WebView2's own prompt.
                args.cast::<ICoreWebView2PermissionRequestedEventArgs3>()?.SetSavesInProfile(false)?;
                args.cast::<ICoreWebView2PermissionRequestedEventArgs2>()?.SetHandled(true)?;
                args.SetState(COREWEBVIEW2_PERMISSION_STATE_DENY)?;
                let mut kind = COREWEBVIEW2_PERMISSION_KIND::default();
                args.PermissionKind(&mut kind)?;
                let device = match kind {
                    COREWEBVIEW2_PERMISSION_KIND_MICROPHONE => Device::Microphone,
                    COREWEBVIEW2_PERMISSION_KIND_CAMERA => Device::Camera,
                    _ => return Ok(()),
                };
                let uri = read(|out| args.Uri(out));
                let deferral = Some(args.GetDeferral()?);
                // A closed channel drops the request, which denies it.
                let _ = events.unbounded_send(PageEvent::Permission(PermissionAsk { device, uri, args, deferral }));
                Ok(())
            }));
            view.add_PermissionRequested(&permission, &mut token)?;

            let download = DownloadStartingEventHandler::create(Box::new(|_, args| {
                let Some(args) = args else { return Ok(()) };
                args.SetCancel(true)?;
                args.SetHandled(true)
            }));
            view.cast::<ICoreWebView2_4>()?.add_DownloadStarting(&download, &mut token)?;
            let sign_in = BasicAuthenticationRequestedEventHandler::create(Box::new(|_, args| match args {
                Some(args) => args.SetCancel(true),
                None => Ok(()),
            }));
            view.cast::<ICoreWebView2_10>()?.add_BasicAuthenticationRequested(&sign_in, &mut token)?;
            let external = LaunchingExternalUriSchemeEventHandler::create(Box::new(|_, args| match args {
                Some(args) => args.SetCancel(true),
                None => Ok(()),
            }));
            view.cast::<ICoreWebView2_18>()?.add_LaunchingExternalUriScheme(&external, &mut token)?;
            let certificate = ClientCertificateRequestedEventHandler::create(Box::new(|_, args| {
                let Some(args) = args else { return Ok(()) };
                args.SetCancel(true)?;
                args.SetHandled(true)
            }));
            view.cast::<ICoreWebView2_5>()?.add_ClientCertificateRequested(&certificate, &mut token)?;
            // No page may offer to continue past a bad certificate.
            let untrusted = ServerCertificateErrorDetectedEventHandler::create(Box::new(|_, args| match args {
                Some(args) => args.SetAction(COREWEBVIEW2_SERVER_CERTIFICATE_ERROR_ACTION_CANCEL),
                None => Ok(()),
            }));
            view.cast::<ICoreWebView2_14>()?.add_ServerCertificateErrorDetected(&untrusted, &mut token)?;
            // Older runtimes lack this event; they show their own picker, which the user can cancel.
            if let Ok(view) = view.cast::<ICoreWebView2_27>() {
                let capture = ScreenCaptureStartingEventHandler::create(Box::new(|_, args| {
                    let Some(args) = args else { return Ok(()) };
                    args.SetCancel(true)?;
                    args.SetHandled(true)
                }));
                view.add_ScreenCaptureStarting(&capture, &mut token)?;
            }
            self.controller.SetIsVisible(true)
        }
    }

    /// Ends the page and with it any camera or microphone use.
    pub fn close(&self) {
        // SAFETY: called on the UI thread; closing twice is harmless.
        unsafe {
            let _ = self.controller.Close();
        }
    }

    /// Position inside the parent window, in device pixels.
    pub fn set_bounds(&self, x: i32, y: i32, width: i32, height: i32) {
        let bounds = RECT { left: x, top: y, right: x + width, bottom: y + height };
        // SAFETY: COM call on the UI thread.
        if let Err(error) = unsafe { self.controller.SetBounds(bounds) } {
            log::warn!("could not place the web view: {error}");
        }
    }

    pub fn navigate(&self, url: &str) {
        // SAFETY: COM call on the UI thread.
        if let Err(error) = unsafe { self.view.Navigate(&HSTRING::from(url)) } {
            log::warn!("could not open a web page: {error}");
        }
    }

    pub fn url(&self) -> String {
        // SAFETY: COM call on the UI thread.
        read(|out| unsafe { self.view.Source(out) })
    }

    /// Runs `script` in the page and resolves to its result as JSON, or `None` if it could not run.
    pub fn run(&self, script: &str) -> impl Future<Output = Option<String>> + use<> {
        let (sender, receiver) = oneshot::channel();
        let completed = ExecuteScriptCompletedHandler::create(Box::new(move |result, json| {
            let _ = sender.send(result.ok().map(|()| json));
            Ok(())
        }));
        // SAFETY: COM call on the UI thread. A failed start drops the handler and so the sender.
        let started = unsafe { self.view.ExecuteScript(&HSTRING::from(script), &completed) };
        drop(completed);
        async move {
            started.ok()?;
            receiver.await.ok().flatten()
        }
    }

    /// Every cookie of the profile.
    pub fn cookies(&self) -> impl Future<Output = Vec<Cookie>> + use<> {
        let (sender, receiver) = oneshot::channel();
        let completed = GetCookiesCompletedHandler::create(Box::new(move |result, list| {
            let mut cookies = Vec::new();
            if let (Ok(()), Some(list)) = (result, list) {
                // SAFETY: the list is valid for the duration of the callback.
                unsafe {
                    let mut count = 0;
                    list.Count(&mut count)?;
                    for index in 0..count {
                        let cookie = list.GetValueAtIndex(index)?;
                        cookies.push(Cookie {
                            name: read(|out| cookie.Name(out)),
                            value: read(|out| cookie.Value(out)),
                            domain: read(|out| cookie.Domain(out)),
                        });
                    }
                }
            }
            let _ = sender.send(cookies);
            Ok(())
        }));
        // SAFETY: COM calls on the UI thread. A failed start drops the handler and so the sender.
        let started =
            self.cookie_manager().and_then(|manager| unsafe { manager.GetCookies(&HSTRING::new(), &completed) });
        drop(completed);
        async move {
            match started {
                Ok(()) => receiver.await.unwrap_or_default(),
                Err(_) => Vec::new(),
            }
        }
    }

    fn cookie_manager(&self) -> windows::core::Result<ICoreWebView2CookieManager> {
        // SAFETY: COM call on the UI thread.
        unsafe { self.view.cast::<ICoreWebView2_2>()?.CookieManager() }
    }

    /// Adds a secure cookie for `/`. `expires` is in seconds since 1970.
    pub fn set_cookie(
        &self,
        name: &str,
        value: &str,
        domain: &str,
        http_only: bool,
        expires: f64,
    ) -> windows::core::Result<()> {
        let manager = self.cookie_manager()?;
        let [name, value, domain, path] = [name, value, domain, "/"].map(HSTRING::from);
        // SAFETY: COM calls on the UI thread; the strings outlive them.
        unsafe {
            let cookie = manager.CreateCookie(&name, &value, &domain, &path)?;
            cookie.SetIsSecure(true)?;
            cookie.SetIsHttpOnly(http_only)?;
            cookie.SetExpires(expires)?;
            manager.AddOrUpdateCookie(&cookie)
        }
    }

    /// Erases everything the profile stored.
    pub fn clear_data(&self) -> impl Future<Output = ()> + use<> {
        let (sender, receiver) = oneshot::channel();
        let completed = ClearBrowsingDataCompletedHandler::create(Box::new(move |_| {
            let _ = sender.send(());
            Ok(())
        }));
        let profile = self
            .view
            .cast::<ICoreWebView2_13>()
            // SAFETY: COM calls on the UI thread.
            .and_then(|view| unsafe { view.Profile() })
            .and_then(|profile| profile.cast::<ICoreWebView2Profile2>());
        // SAFETY: as above. A failed start drops the handler and so the sender.
        let started = profile.and_then(|profile| unsafe { profile.ClearBrowsingDataAll(&completed) });
        drop(completed);
        if let Err(error) = &started {
            log::warn!("could not erase web data: {error}");
        }
        async move {
            let _ = receiver.await;
        }
    }
}
