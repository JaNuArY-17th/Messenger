//! Reads the page once a second and moves the call state along.
use std::rc::Rc;
use std::time::{Duration, Instant};

use gpui_kit::*;
use messenger_core::model::{CallKind, CallPhase};

use super::{CallSession, Ringing, account_matches, restore_cookies};
use crate::calls::script::{self, Action, Snapshot};
use crate::calls::site;
use crate::web::Page;

const POLL: Duration = Duration::from_secs(1);
/// Snapshots without an end button before a call counts as over.
const MISSING_END_LIMIT: u8 = 6;
const OPENING_TIMEOUT: Duration = Duration::from_secs(15);

impl CallSession {
    /// Polls until the session stops or `page` is replaced.
    pub(super) async fn watch(this: &Entity<Self>, page: &Rc<Page>, cx: &mut AsyncApp) {
        loop {
            let current = this.update(cx, |this, _| {
                !this.stopped && this.page.as_ref().is_some_and(|current| Rc::ptr_eq(current, page))
            });
            if !current {
                return;
            }
            Self::refresh(this, page, cx).await;
            cx.background_executor().timer(POLL).await;
        }
    }

    async fn refresh(this: &Entity<Self>, page: &Page, cx: &mut AsyncApp) {
        let (loaded, account) = this.update(cx, |this, _| (this.loaded, this.account.clone()));
        let url = page.url();
        if !loaded || !site::trusted(account.provider, &url) {
            return;
        }
        let matches = account_matches(page, &account).await;
        if page.url() != url {
            return;
        }
        if !matches || site::is_sign_in_page(&url) {
            let (restore, was_opening) = this.update(cx, |this, cx| this.signed_out(matches, &url, cx));
            if restore && restore_cookies(page, &account, cx).await {
                page.navigate(&url);
            } else if was_opening {
                this.update(cx, |this, cx| this.authenticate(cx));
            }
            return;
        }
        let read = this.update(cx, |this, cx| {
            this.authenticated = true;
            this.retried_cookies = false;
            if this.signing_in {
                this.finish_sign_in(cx);
                return None;
            }
            if matches!(this.phase, CallPhase::SignIn | CallPhase::Preparing) {
                this.phase = CallPhase::Listening;
                cx.notify();
            }
            Some((this.kind == CallKind::Video && this.phase == CallPhase::InCall, this.video_visible))
        });
        let Some((video, was_video)) = read else { return };
        let Some(json) = page.run(&script::snapshot()).await else { return };
        let Ok(snapshot) = serde_json::from_str::<Snapshot>(&json) else { return };
        let mut video_visible = false;
        if video {
            video_visible = page.run(script::VIDEO_LAYOUT).await.as_deref() == Some("true");
        } else if was_video {
            page.run(script::CLEAR_VIDEO_LAYOUT).await;
        }
        if page.url() != url {
            return;
        }
        this.update(cx, |this, cx| {
            if !this.stopped && this.loaded && !this.signing_in {
                this.video_visible = video_visible;
                this.apply(snapshot, &url, cx);
                this.apply_bounds();
                cx.notify();
            }
        });
    }

    /// The page is not signed in. Returns whether to try the saved cookies and whether a call was waiting.
    fn signed_out(&mut self, matches: bool, url: &str, cx: &mut Context<Self>) -> (bool, bool) {
        self.authenticated = false;
        if self.signing_in {
            return (false, false);
        }
        let was_opening = self.phase == CallPhase::Opening;
        self.revoke();
        self.video_visible = false;
        self.phase = CallPhase::SignIn;
        self.apply_bounds();
        cx.notify();
        let restore = !matches && !site::is_sign_in_page(url) && !self.retried_cookies;
        self.retried_cookies |= restore;
        (restore, was_opening)
    }

    fn apply(&mut self, state: Snapshot, url: &str, cx: &mut Context<Self>) {
        if self.phase == CallPhase::InCall {
            self.muted = state.muted;
            self.camera_off = state.camera_off;
        }
        // While still ringing, the reply to the answer button decides what comes next.
        let answering_here = self.answering && self.phase == CallPhase::Incoming;
        if !state.incoming {
            if self.dismissing && !state.end {
                self.finish_locally(cx);
                return;
            }
            self.answering = answering_here;
        }
        if state.incoming
            && !self.dismissing
            && !self.answering
            && !matches!(self.phase, CallPhase::Incoming | CallPhase::InCall)
        {
            self.pending = None;
            self.retry = None;
            self.revoke();
            self.kind = if state.incoming_video { CallKind::Video } else { CallKind::Audio };
            self.title.clear();
            self.showing_web = false;
            self.phase = CallPhase::Incoming;
            cx.emit(Ringing);
            return;
        }
        if self.phase == CallPhase::Incoming && !state.incoming && !answering_here {
            self.phase = CallPhase::Listening;
            self.revoke();
        }
        if state.end || state.on_call_url {
            self.missing_end = 0;
            let entering = matches!(self.phase, CallPhase::Opening | CallPhase::Incoming | CallPhase::Unconfirmed);
            if !self.dismissing && entering {
                self.phase = CallPhase::InCall;
                self.pending = None;
                self.answering = false;
                // Joined by the user on the visible page.
                self.media_allowed |= self.showing_web;
            }
            if self.dismissing && self.requested_at.elapsed() > OPENING_TIMEOUT {
                self.dismissing = false;
                self.phase = CallPhase::Unconfirmed;
            }
        } else if self.phase == CallPhase::InCall {
            self.missing_end += 1;
            if self.missing_end >= MISSING_END_LIMIT {
                self.finish_locally(cx);
                return;
            }
        }
        if self.phase == CallPhase::Opening {
            self.place_call(state, url, cx);
        }
    }

    /// Takes the pending call to its conversation and presses its button.
    fn place_call(&mut self, state: Snapshot, url: &str, cx: &mut Context<Self>) {
        if let Some(destination) = self.pending.as_ref() {
            let provider = self.account.provider;
            if site::thread_of(provider, url) != site::thread_of(provider, &destination.url) {
                if !self.retried_navigation && self.requested_at.elapsed() > Duration::from_secs(2) {
                    self.retried_navigation = true;
                    let url = destination.url.clone();
                    self.navigate(&url);
                }
                return;
            }
            let (ready, action) = match self.kind {
                CallKind::Audio => (state.audio, Action::Audio),
                CallKind::Video => (state.video, Action::Video),
            };
            if ready {
                self.pending = None;
                self.media_allowed = true;
                self.requested_at = Instant::now();
                self.press(action, cx, |this, pressed, _| {
                    if !pressed {
                        this.give_up();
                    }
                });
                return;
            }
        }
        if self.requested_at.elapsed() > OPENING_TIMEOUT {
            log::warn!("the {} call page did not confirm the call in time", self.account.provider);
            self.give_up();
        }
    }

    /// Leaves the web page to the user when the call could not be confirmed.
    fn give_up(&mut self) {
        self.pending = None;
        self.phase = CallPhase::Unconfirmed;
        self.showing_web = true;
    }

    fn finish_locally(&mut self, cx: &mut Context<Self>) {
        self.pending = None;
        self.retry = None;
        self.revoke();
        self.missing_end = 0;
        self.dismissing = false;
        self.answering = false;
        self.title.clear();
        self.notice = None;
        self.video_visible = false;
        self.showing_web = false;
        self.muted = false;
        self.camera_off = false;
        self.phase = CallPhase::Listening;
        self.loaded = false;
        cx.notify();
        let Some(page) = self.page.clone() else { return };
        cx.spawn(async move |this, cx| {
            page.run(script::CLEAR_VIDEO_LAYOUT).await;
            let _ = this.update(cx, |this, _| {
                if !this.stopped {
                    let home = this.home();
                    this.navigate(home);
                }
            });
        })
        .detach();
    }
}
