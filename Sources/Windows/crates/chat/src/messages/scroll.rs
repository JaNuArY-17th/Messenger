//! Scroll position: following the end, keeping the reader's place, paging in history, jumping to
//! quoted messages and reporting what was read.
use std::time::Duration;

use gpui_kit::*;
use messenger_core::l10n::language;

use super::{MessageList, Position, ROW_HINT, rows};

/// Further from the end than this, new messages no longer pull the view down.
const FOLLOW_DISTANCE: Pixels = px(110.);
/// Closer to the end than this, the newest message counts as seen.
const READ_DISTANCE: Pixels = px(48.);

impl MessageList {
    /// Brings the list in step with the session. Runs after every store change.
    pub(super) fn sync(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let session = self.workspace.read(cx).active_session().clone();
        let state = session.read(cx);
        let thread = (state.provider, state.selected_thread_id.clone());
        if thread != self.thread {
            self.report_read(None, cx);
            self.leave_thread();
            self.session = session.clone();
            self.restore = self.positions.remove(&thread);
            self.thread = thread;
            self.send_revision = session.read(cx).send_revision;
        }

        let state = session.read(cx);
        let messages = state.active_messages();
        let new = rows::rows(messages, &state.grouping);
        let fresh = self.rows.last().map_or(0, |last| rows::incoming_after(messages, &last.id));
        let typing = state.is_other_typing;
        let typing_senders = if typing { state.typing_senders.clone() } else { Vec::new() };
        let sent = state.send_revision != self.send_revision;
        self.send_revision = state.send_revision;

        if self.rows.is_empty() || new.is_empty() {
            let missed = self.restore.as_ref().map_or(0, |at| rows::incoming_after(messages, &at.last_id));
            self.fill(new, missed);
        } else {
            self.splice(new, fresh, window, cx);
        }
        if typing != self.typing || typing_senders != self.typing_senders {
            let turned_on = typing && !self.typing;
            self.typing = typing;
            self.typing_senders = typing_senders;
            let footer = self.rows.len() + 1;
            if footer < self.list.item_count() {
                self.list.remeasure_items(footer..footer + 1);
            }
            if turned_on && !self.away {
                self.follow_end(cx);
            }
        }
        if sent {
            self.cancel_jump();
            self.follow_end(cx);
        }
        self.advance_jump(window, cx);
        self.update_read_target(window, cx);
        cx.notify();
    }

    fn leave_thread(&mut self) {
        if self.away
            && let Some(last) = self.rows.last()
        {
            let top = self.list.logical_scroll_top();
            if let Some(row) = self.rows.get(top.item_ix.saturating_sub(1)) {
                let position =
                    Position { message_id: row.id.clone(), offset: top.offset_in_item, last_id: last.id.clone() };
                self.positions.insert(self.thread.clone(), position);
            }
        }
        self.cancel_jump();
        self.rows.clear();
        self.list.reset(0);
        self.away = false;
        self.unread = 0;
        self.hovered = None;
        self.picker = None;
        self.open_menu = None;
        self.notice = None;
    }

    /// First messages of a conversation, or none at all.
    fn fill(&mut self, new: Vec<rows::Row>, missed: usize) {
        if new.is_empty() {
            if !self.rows.is_empty() {
                self.list.reset(0);
                self.away = false;
                self.unread = 0;
            }
            self.rows = new;
            return;
        }
        self.list.reset_with_uniform_height(new.len() + 2, ROW_HINT);
        self.list.set_follow_mode(FollowMode::Tail);
        self.hinted_width = px(0.);
        self.away = false;
        self.unread = 0;
        if let Some(at) = self.restore.take()
            && let Some(index) = new.iter().position(|row| row.id == at.message_id)
        {
            self.list.scroll_to(ListOffset { item_ix: index + 1, offset_in_item: at.offset });
            self.away = true;
            self.unread = missed;
        }
        self.rows = new;
    }

    fn splice(&mut self, new: Vec<rows::Row>, fresh: usize, window: &mut Window, cx: &mut Context<Self>) {
        let change = rows::splice(&self.rows, &new);
        let reshaped = rows::reshaped(&self.rows, &new, change.as_ref());
        if let Some(change) = &change {
            let top = self.list.logical_scroll_top();
            let header = self.list.bounds_for_item(0).map_or(px(0.), |bounds| bounds.size.height);
            let grew_at_end = change.old.end == self.rows.len() && change.new > change.old.len();
            self.list.splice(change.old.start + 1..change.old.end + 1, change.new);

            if !self.list.is_following_tail() && top.item_ix <= self.rows.len() {
                // With the header on top, the first message is what the reader is looking at.
                let on_header = top.item_ix == 0;
                let index = rows::follow_anchor(&self.rows, &new, change, top.item_ix.saturating_sub(1)) + 1;
                if on_header && index > 1 {
                    self.list.scroll_to(ListOffset { item_ix: index, offset_in_item: px(0.) });
                    let gap = header - top.offset_in_item;
                    self.after_layout(window, cx, move |this, _| this.list.scroll_by(-gap));
                } else if !on_header && index != self.list.logical_scroll_top().item_ix {
                    self.list.scroll_to(ListOffset { item_ix: index, offset_in_item: top.offset_in_item });
                }
            }
            if change.new > 1 {
                self.apply_height_hint();
            }
            if grew_at_end && self.away {
                self.unread += fresh;
            } else if grew_at_end {
                self.follow_end(cx);
            }
        }
        for index in reshaped {
            self.list.remeasure_items(index + 1..index + 2);
        }
        self.rows = new;
    }

    fn apply_height_hint(&self) {
        // Consuming builder over shared state: the clone updates this list.
        let _ = self.list.clone().with_uniform_item_height(ROW_HINT);
    }

    /// Runs `then` once the next frame has measured the rows around the scroll position.
    fn after_layout(
        &self,
        window: &mut Window,
        cx: &mut Context<Self>,
        then: impl FnOnce(&mut Self, &mut Context<Self>) + 'static,
    ) {
        // Frame callbacks run before their frame is drawn, so the layout is known in the second.
        cx.on_next_frame(window, move |_, window, cx| {
            cx.notify();
            cx.on_next_frame(window, move |this, _, cx| {
                then(this, cx);
                cx.notify();
            });
        });
        cx.notify();
    }

    pub(super) fn follow_end(&mut self, cx: &mut Context<Self>) {
        self.list.set_follow_mode(FollowMode::Tail);
        self.away = false;
        self.unread = 0;
        cx.notify();
    }

    /// Called while drawing: reacts to a new width, and to positions the scroll handler does not
    /// report, such as those of a dragged scrollbar.
    pub(super) fn track_layout(&mut self, width: Pixels, window: &mut Window, cx: &mut Context<Self>) {
        let resized = width != self.hinted_width;
        if resized {
            self.hinted_width = width;
            self.after_layout(window, cx, |this, _| this.apply_height_hint());
        }
        if self.offset() != self.last_offset {
            cx.defer_in(window, |this, window, cx| this.track_position(window, cx));
        }
    }

    fn offset(&self) -> Pixels {
        -self.list.scroll_px_offset_for_scrollbar().y
    }

    fn distance_from_end(&self) -> Pixels {
        if self.list.is_following_tail() {
            return px(0.);
        }
        (self.list.max_offset_for_scrollbar().y - self.offset()).max(px(0.))
    }

    pub(super) fn on_user_scroll(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.cancel_jump();
        self.picker = None;
        self.moving = true;
        self.motion_task = cx.spawn(async move |this, cx| {
            cx.background_executor().timer(Duration::from_millis(130)).await;
            this.update(cx, |this, cx| {
                this.moving = false;
                cx.notify();
            })
            .ok();
        });
        self.track_position(window, cx);
        // At the very top the offset stops changing, but the wheel still asks for more.
        if self.offset() <= px(1.) {
            self.load_older(cx);
        }
    }

    fn track_position(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let offset = self.offset();
        let upward = offset < self.last_offset - px(0.5);
        self.last_offset = offset;
        let away = self.distance_from_end() > FOLLOW_DISTANCE;
        if away != self.away {
            self.away = away;
            if !away {
                self.unread = 0;
            }
            cx.notify();
        }
        let threshold = (self.list.viewport_bounds().size.height * 1.25).max(px(450.));
        if upward && offset < threshold && !self.list.is_following_tail() {
            self.load_older(cx);
        }
        self.update_read_target(window, cx);
    }

    /// Pages in history unless a page is on its way, there is none, or the last one failed.
    fn load_older(&mut self, cx: &mut Context<Self>) {
        self.session.update(cx, |session, cx| {
            if session.has_more_before && !session.is_loading_older && !session.history_needs_retry {
                session.load_older(cx);
            }
        });
    }

    // Jump to a quoted message

    pub(super) fn jump_to(&mut self, message_id: String, window: &mut Window, cx: &mut Context<Self>) {
        self.cancel_jump();
        self.pending_jump = Some(message_id);
        self.advance_jump(window, cx);
    }

    pub(super) fn cancel_jump(&mut self) {
        self.pending_jump = None;
        self.highlighted = None;
        self.highlight_task = Task::ready(());
    }

    /// Reveals the target when it is loaded, else asks for the next page of history.
    fn advance_jump(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(target) = self.pending_jump.clone() else { return };
        if let Some(index) = self.rows.iter().position(|row| row.id == target) {
            self.pending_jump = None;
            self.reveal(index + 1, window, cx);
            self.highlight(target, cx);
        } else if !self.session.read(cx).is_loading_older {
            self.load_older(cx);
            if !self.session.read(cx).is_loading_older {
                self.pending_jump = None;
                self.show_original_unavailable(cx);
            }
        }
    }

    fn reveal(&mut self, row: usize, window: &mut Window, cx: &mut Context<Self>) {
        let viewport = self.list.viewport_bounds();
        let visible = self
            .list
            .bounds_for_item(row)
            .is_some_and(|bounds| bounds.top() >= viewport.top() && bounds.bottom() <= viewport.bottom());
        if visible {
            return;
        }
        self.list.scroll_to(ListOffset { item_ix: row, offset_in_item: px(0.) });
        self.away = true;
        // Leave some context above the message.
        self.after_layout(window, cx, move |this, _| this.list.scroll_by(-viewport.size.height / 3.));
    }

    fn highlight(&mut self, message_id: String, cx: &mut Context<Self>) {
        self.highlight_task = cx.spawn(async move |this, cx| {
            cx.background_executor().timer(Duration::from_millis(120)).await;
            this.update(cx, |this, cx| {
                static PULSES: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
                let pulse = PULSES.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                this.highlighted = Some((message_id, pulse));
                cx.notify();
            })
            .ok();
            cx.background_executor().timer(Duration::from_millis(1000)).await;
            this.update(cx, |this, cx| {
                this.highlighted = None;
                cx.notify();
            })
            .ok();
        });
    }

    pub(super) fn show_original_unavailable(&mut self, cx: &mut Context<Self>) {
        self.show_notice(language().pick("Không thể tìm thấy tin nhắn gốc", "Original message unavailable"), cx);
    }

    pub(super) fn show_notice(&mut self, text: impl Into<SharedString>, cx: &mut Context<Self>) {
        self.notice = Some(text.into());
        self.notice_task = cx.spawn(async move |this, cx| {
            cx.background_executor().timer(Duration::from_secs(2)).await;
            this.update(cx, |this, cx| {
                this.notice = None;
                cx.notify();
            })
            .ok();
        });
        cx.notify();
    }

    // Read receipts

    /// The newest message, while an unread conversation is really in front of the user.
    fn visible_newest(&self, window: &Window, cx: &App) -> Option<String> {
        let session = self.session.read(cx);
        let seen = window.is_window_active()
            && self.workspace.read(cx).overlay.is_none()
            && self.distance_from_end() <= READ_DISTANCE
            && session.active_thread().is_some_and(|thread| thread.is_unread);
        let newest = session.active_messages().last()?;
        (seen && newest.timestamp_ms.is_some_and(|ms| ms > 0)).then(|| newest.id.clone())
    }

    pub(super) fn update_read_target(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let target = self.visible_newest(window, cx);
        if target == self.read_target {
            return;
        }
        self.read_target = target.clone();
        self.read_task = Task::ready(());
        self.report_read(None, cx);
        if target.is_some() {
            // Let scrolling and layout settle before acknowledging.
            self.read_task = cx.spawn(async move |this, cx| {
                cx.background_executor().timer(Duration::from_millis(150)).await;
                this.update(cx, |this, cx| this.report_read(target, cx)).ok();
            });
        }
    }

    fn report_read(&mut self, message_id: Option<String>, cx: &mut Context<Self>) {
        if message_id == self.read_reported {
            return;
        }
        self.read_reported = message_id.clone();
        self.session.update(cx, |session, cx| session.set_visible_message(message_id, cx));
    }
}
