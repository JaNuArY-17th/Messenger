//! What the user can do in the call window.
use std::time::Instant;

use gpui_kit::*;
use messenger_core::model::{CallDestination, CallKind, CallPhase};

use super::{CallSession, account_matches};
use crate::calls::script::{self, Action};
use crate::calls::site;

impl CallSession {
    pub fn start(&mut self, destination: CallDestination, kind: CallKind, cx: &mut Context<Self>) {
        if self.stopped
            || destination.account != self.account
            || site::thread_of(self.account.provider, &destination.url).is_none()
        {
            return;
        }
        if self.is_busy() {
            self.show(cx);
            return;
        }
        self.title = destination.title.clone();
        self.retry = Some(destination.clone());
        self.pending = Some(destination);
        self.kind = kind;
        self.requested_at = Instant::now();
        self.consent.clear();
        self.media_allowed = true;
        self.signing_in = false;
        self.showing_web = false;
        self.notice = None;
        self.apply_bounds();
        self.show(cx);
        cx.notify();

        if matches!(self.phase, CallPhase::Failed(_)) {
            self.phase = CallPhase::Opening;
            self.recreate(cx);
        } else if self.page.is_none() || (!self.has_loaded_once && self.phase == CallPhase::Preparing) {
            // `prepare` or the watcher opens it once the page is there.
            self.phase = CallPhase::Opening;
        } else if self.authenticated {
            self.open_pending(cx);
        } else if self.phase == CallPhase::SignIn {
            self.authenticate(cx);
        } else if let Some(page) = self.page.clone() {
            self.phase = CallPhase::Opening;
            let account = self.account.clone();
            cx.spawn(async move |this, cx| {
                let matches = account_matches(&page, &account).await;
                let _ = this.update(cx, |this, cx| {
                    if this.stopped {
                        return;
                    }
                    if matches {
                        this.authenticated = true;
                        this.open_pending(cx);
                    } else {
                        this.phase = CallPhase::SignIn;
                        this.authenticate(cx);
                    }
                });
            })
            .detach();
        }
    }

    pub fn retry_call(&mut self, cx: &mut Context<Self>) {
        if let Some(destination) = self.retry.clone() {
            self.start(destination, self.kind, cx);
        }
    }

    /// Presses a control of the web client, then hands `then` whether it was there to press.
    /// Nothing is pressed unless the page is the provider's and signed in as this account.
    pub(super) fn press(
        &self,
        action: Action,
        cx: &mut Context<Self>,
        then: impl FnOnce(&mut Self, bool, &mut Context<Self>) + 'static,
    ) {
        let page = self.page.clone().filter(|_| self.authenticated);
        let account = self.account.clone();
        cx.spawn(async move |this, cx| {
            let pressed = match page {
                Some(page) => {
                    let url = page.url();
                    site::trusted(account.provider, &url)
                        && account_matches(&page, &account).await
                        && page.url() == url
                        && page.run(&script::press(action)).await.as_deref() == Some("true")
                }
                None => false,
            };
            let _ = this.update(cx, |this, cx| {
                if !this.stopped {
                    then(this, pressed, cx);
                    this.apply_bounds();
                    cx.notify();
                }
            });
        })
        .detach();
    }

    pub fn answer(&mut self, cx: &mut Context<Self>) {
        if self.phase != CallPhase::Incoming || self.answering {
            return;
        }
        self.media_allowed = true;
        self.answering = true;
        self.press(Action::Accept, cx, |this, pressed, cx| {
            this.requested_at = Instant::now();
            if pressed {
                // The page may already have shown the call.
                if this.phase == CallPhase::Incoming {
                    this.phase = CallPhase::Opening;
                }
            } else {
                this.answering = false;
                this.revoke();
                this.phase = CallPhase::Unconfirmed;
                this.show(cx);
            }
        });
    }

    pub fn decline(&mut self, cx: &mut Context<Self>) {
        if self.phase == CallPhase::Incoming {
            self.dismiss(Action::Decline, cx);
        }
    }

    pub fn end(&mut self, cx: &mut Context<Self>) {
        self.dismiss(Action::End, cx);
    }

    pub(super) fn dismiss(&mut self, action: Action, cx: &mut Context<Self>) {
        self.dismissing = true;
        self.requested_at = Instant::now();
        self.press(action, cx, |this, pressed, cx| {
            this.phase = CallPhase::Unconfirmed;
            if pressed {
                this.revoke();
            } else {
                this.dismissing = false;
                this.show(cx);
            }
        });
    }

    pub fn toggle_microphone(&mut self, cx: &mut Context<Self>) {
        self.control(Action::Mic, cx);
    }

    pub fn toggle_camera(&mut self, cx: &mut Context<Self>) {
        self.control(Action::Camera, cx);
    }

    pub(super) fn control(&mut self, action: Action, cx: &mut Context<Self>) {
        if self.phase == CallPhase::InCall {
            // The next snapshot reads the actual state back from the page.
            self.press(action, cx, |this, pressed, _| {
                if !pressed {
                    this.phase = CallPhase::Unconfirmed;
                }
            });
        }
    }

    pub fn toggle_web(&mut self, cx: &mut Context<Self>) {
        self.showing_web = !self.showing_web;
        if self.signing_in && !self.showing_web {
            // Hiding the sign-in page abandons the sign-in and the call that needed it.
            self.signing_in = false;
            self.retry = None;
            self.title.clear();
        }
        self.apply_bounds();
        cx.notify();
    }

    /// Loads the call page afresh.
    pub fn reload(&mut self, cx: &mut Context<Self>) {
        let failed = matches!(self.phase, CallPhase::Failed(_));
        self.pending = None;
        self.revoke();
        self.dismissing = false;
        self.answering = false;
        self.signing_in = false;
        self.showing_web = false;
        self.video_visible = false;
        self.phase = CallPhase::Preparing;
        if failed {
            self.recreate(cx);
        } else {
            let home = self.home();
            self.navigate(home);
            self.apply_bounds();
        }
        cx.notify();
    }

    /// Replaces the page, for when its browser process is gone.
    pub(super) fn recreate(&mut self, cx: &mut Context<Self>) {
        if let Some(page) = self.page.take() {
            page.close();
        }
        self.loaded = false;
        self.has_loaded_once = false;
        self.authenticated = false;
        self.boot(cx);
    }
}
