//! Dialog that changes the conversation's quick reaction emoji.
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::usecase::quick_emoji;
use messenger_store::{Session, Workspace};

use super::{close_overlay, dialog_shell, is_open, spinner, text};
use crate::composer::EmojiPicker;
use crate::composer::widgets::note;

pub struct ThreadEmojiPicker {
    workspace: Entity<Workspace>,
    session: Entity<Session>,
    thread_id: String,
    picker: Entity<EmojiPicker>,
    saving: Option<String>,
    error: Option<SharedString>,
    focus: FocusHandle,
    _subscription: Subscription,
}

impl ThreadEmojiPicker {
    pub fn new(workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let session = workspace.read(cx).active_session().clone();
        let this = cx.weak_entity();
        let picker = cx.new(|cx| {
            EmojiPicker::new(
                move |emoji, _, cx| {
                    let _ = this.update(cx, |this, cx| this.pick(emoji.to_owned(), cx));
                },
                window,
                cx,
            )
        });
        let focus = cx.focus_handle();
        focus.focus(window, cx);
        Self {
            thread_id: session.read(cx).selected_thread_id.clone().unwrap_or_default(),
            _subscription: cx.observe(&session, |this, _, cx| this.check_saved(cx)),
            workspace,
            session,
            picker,
            saving: None,
            error: None,
            focus,
        }
    }

    fn pick(&mut self, emoji: String, cx: &mut Context<Self>) {
        if self.saving.is_some() {
            return;
        }
        if !is_open(self.session.read(cx), &self.thread_id) || self.is_current(&emoji, cx) {
            close_overlay(&self.workspace, cx);
            return;
        }
        self.saving = Some(emoji.clone());
        self.error = None;
        self.session.update(cx, |session, cx| session.set_thread_emoji(emoji, cx));
        cx.notify();
    }

    fn is_current(&self, emoji: &str, cx: &App) -> bool {
        let header = self.session.read(cx).header.as_ref();
        let current = quick_emoji(header.and_then(|header| header.custom_emoji.as_deref()));
        same_emoji(current, emoji)
    }

    /// The store reports no result: see `NicknameEditor::check_saved`.
    fn check_saved(&mut self, cx: &mut Context<Self>) {
        let Some(emoji) = &self.saving else { return };
        let session = self.session.read(cx);
        if !is_open(session, &self.thread_id) || self.is_current(emoji, cx) {
            self.saving = None;
            close_overlay(&self.workspace, cx);
        } else if let Some(error) = session.thread_action_error.clone() {
            self.saving = None;
            self.error = Some(error.into());
            cx.notify();
        }
    }
}

/// Servers may drop or add the emoji presentation selector.
fn same_emoji(a: &str, b: &str) -> bool {
    a.chars().filter(|c| *c != '\u{fe0f}').eq(b.chars().filter(|c| *c != '\u{fe0f}'))
}

impl Render for ThreadEmojiPicker {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let busy = self.saving.is_some();
        let workspace = self.workspace.clone();
        let title = text("Biểu tượng cảm xúc", "Emoji");
        dialog_shell(title, px(384.), busy, move |_, _, cx| close_overlay(&workspace, cx), cx)
            .track_focus(&self.focus)
            .on_key_down(cx.listener(|this, event: &KeyDownEvent, _, cx| {
                if event.keystroke.key == "escape" {
                    cx.stop_propagation();
                    if this.saving.is_none() {
                        close_overlay(&this.workspace, cx);
                    }
                }
            }))
            .child(div().flex().justify_center().when(busy, |this| this.opacity(0.5)).child(self.picker.clone()))
            .when(busy, |this| this.child(spinner()))
            .children(self.error.clone().map(|error| note(error, true, cx).p_3()))
    }
}

#[cfg(test)]
mod tests {
    use super::same_emoji;

    #[test]
    fn variation_selectors_do_not_matter() {
        assert!(same_emoji("❤️", "❤"));
        assert!(!same_emoji("❤️", "👍"));
    }
}
