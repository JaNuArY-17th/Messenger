//! Dialog that forwards a message to several conversations.
use std::collections::HashMap;
use std::time::Duration;

use gpui_kit::component::{
    Disableable as _, Icon, IconName, Sizable as _,
    button::{Button, ButtonVariants as _},
    h_flex,
    input::{InputEvent, InputState},
    scroll::ScrollableElement as _,
    v_flex,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::{Key, tr};
use messenger_core::model::ForwardTarget;
use messenger_store::{ForwardOutcome, Overlay, Session, Workspace};
use messenger_ui::{Avatar, Glyph, palette};

use super::{close_overlay, dialog_shell, spinner, text};
use crate::composer::widgets::{icon_button, note, search_field};

const SEARCH_DELAY: Duration = Duration::from_millis(220);

pub struct ForwardDialog {
    workspace: Entity<Workspace>,
    session: Entity<Session>,
    message_id: String,
    search: Entity<InputState>,
    /// In the order they were picked.
    selected: Vec<ForwardTarget>,
    search_task: Option<Task<()>>,
    _subscriptions: [Subscription; 2],
}

impl ForwardDialog {
    pub fn new(workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let session = workspace.read(cx).active_session().clone();
        let message_id = match &workspace.read(cx).overlay {
            Some(Overlay::Forward(message)) => message.id.clone(),
            _ => String::new(),
        };
        let search = cx.new(|cx| {
            let input = InputState::new(window, cx).placeholder(tr(Key::SearchConversations));
            input.focus(window, cx);
            input
        });
        let subscriptions = [
            cx.subscribe(&search, |this, _, event: &InputEvent, cx| {
                if matches!(event, InputEvent::Change) {
                    this.search(SEARCH_DELAY, cx);
                }
            }),
            cx.observe(&session, |_, _, cx| cx.notify()),
        ];
        let mut this = Self {
            workspace,
            session,
            message_id,
            search,
            selected: Vec::new(),
            search_task: None,
            _subscriptions: subscriptions,
        };
        this.search(Duration::ZERO, cx);
        this
    }

    fn search(&mut self, delay: Duration, cx: &mut Context<Self>) {
        self.search_task = Some(cx.spawn(async move |this, cx| {
            cx.background_executor().timer(delay).await;
            let _ = this.update(cx, |this, cx| {
                let query = this.search.read(cx).value().trim().to_owned();
                let message_id = this.message_id.clone();
                this.search_task = None;
                this.session.update(cx, |session, cx| session.load_forward_targets(message_id, query, cx));
                cx.notify();
            });
        }));
        cx.notify();
    }

    fn toggle(&mut self, target: &ForwardTarget, cx: &mut Context<Self>) {
        if self.session.read(cx).forward_outcomes.contains_key(&target.thread_id) {
            return;
        }
        let before = self.selected.len();
        self.selected.retain(|selected| selected.thread_id != target.thread_id);
        if self.selected.len() == before {
            self.selected.push(target.clone());
        }
        cx.notify();
    }

    fn send(&mut self, cx: &mut Context<Self>) {
        let session = self.session.read(cx);
        let targets = pending(&self.selected, &session.forward_outcomes);
        if session.is_forwarding || targets.is_empty() {
            return;
        }
        let message_id = self.message_id.clone();
        self.session.update(cx, |session, cx| session.forward(message_id, targets, cx));
    }

    fn close(&mut self, cx: &mut Context<Self>) {
        if !self.session.read(cx).is_forwarding {
            close_overlay(&self.workspace, cx);
        }
    }

    fn selection(&self, cx: &mut Context<Self>) -> AnyElement {
        let colors = palette(cx);
        let session = self.session.read(cx);
        let sending = session.is_forwarding;
        let rows = self.selected.iter().map(|target| {
            let outcome = session.forward_outcomes.get(&target.thread_id).copied();
            let (label, color) = match outcome {
                Some(ForwardOutcome::Sent) => (tr(Key::ForwardSent), colors.success),
                Some(ForwardOutcome::Failed) => (tr(Key::ForwardFailed), colors.danger),
                Some(ForwardOutcome::Uncertain) => (tr(Key::ForwardUnknown), colors.warning),
                None => ("", colors.text_muted),
            };
            let thread_id = target.thread_id.clone();
            let remove = text("Bỏ chọn", "Remove");
            h_flex()
                .h(px(26.))
                .gap_2()
                .text_size(px(13.))
                .child(div().flex_1().min_w_0().truncate().child(target.title.clone()))
                .child(div().flex_none().text_size(px(12.)).text_color(color).child(label))
                .when(matches!(outcome, None | Some(ForwardOutcome::Failed)), |this| {
                    let id = SharedString::from(format!("forward-remove-{thread_id}"));
                    this.child(
                        icon_button(id, Glyph::CloseCircle, px(14.), colors.text_muted, remove)
                            .disabled(sending)
                            .on_click(cx.listener(move |this, _, _, cx| {
                                this.selected.retain(|target| target.thread_id != thread_id);
                                cx.notify();
                            })),
                    )
                })
        });
        v_flex().max_h(px(100.)).children(rows).overflow_y_scrollbar().into_any_element()
    }

    fn results(&self, cx: &mut Context<Self>) -> AnyElement {
        let session = self.session.read(cx);
        if self.search_task.is_some() || session.is_loading_forward_targets {
            return spinner().into_any_element();
        }
        let count = session.forward_targets.len();
        if count == 0 && session.forward_error.is_some() {
            return v_flex()
                .items_start()
                .gap_2()
                .child(note(tr(Key::ForwardSearchFailed), false, cx))
                .child(
                    Button::new("forward-retry")
                        .label(tr(Key::Retry))
                        .on_click(cx.listener(|this, _, _, cx| this.search(Duration::ZERO, cx))),
                )
                .into_any_element();
        }
        if count == 0 {
            return note(tr(Key::NoMatchingConversations), false, cx).into_any_element();
        }
        uniform_list(
            "forward-results",
            count,
            cx.processor(|this, range: std::ops::Range<usize>, _, cx| {
                let targets = this.session.read(cx).forward_targets.get(range).unwrap_or_default().to_vec();
                targets.into_iter().map(|target| this.result(target, cx)).collect()
            }),
        )
        .size_full()
        .into_any_element()
    }

    fn result(&self, target: ForwardTarget, cx: &mut Context<Self>) -> Button {
        let colors = palette(cx);
        let session = self.session.read(cx);
        let selected = self.selected.iter().any(|selected| selected.thread_id == target.thread_id);
        let done = session.forward_outcomes.contains_key(&target.thread_id);
        Button::new(SharedString::from(format!("forward-{}", target.thread_id)))
            .ghost()
            .w_full()
            .h(px(42.))
            .px(px(6.))
            .accessibility_label(target.title.clone())
            .toggled(selected)
            .disabled(session.is_forwarding || done)
            .child(
                h_flex()
                    .w_full()
                    .gap(px(10.))
                    .text_size(px(13.))
                    .text_color(colors.text)
                    .child(
                        Avatar::new(target.title.clone(), px(30.))
                            .url(target.avatar_url.clone())
                            .fetcher(session.media_fetcher()),
                    )
                    .child(div().flex_1().min_w_0().truncate().child(target.title.clone()))
                    .when(selected, |this| {
                        this.child(Icon::new(IconName::CircleCheck).with_size(px(16.)).text_color(colors.accent))
                    }),
            )
            .on_click(cx.listener(move |this, _, _, cx| this.toggle(&target, cx)))
    }
}

/// Picked conversations that still need the message: not tried yet, or failed for certain.
fn pending(selected: &[ForwardTarget], outcomes: &HashMap<String, ForwardOutcome>) -> Vec<String> {
    let unsent = |id: &String| matches!(outcomes.get(id), None | Some(ForwardOutcome::Failed));
    selected.iter().map(|target| &target.thread_id).filter(|id| unsent(id)).cloned().collect()
}

impl Render for ForwardDialog {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let session = self.session.read(cx);
        let sending = session.is_forwarding;
        let can_send = !pending(&self.selected, &session.forward_outcomes).is_empty();
        let uncertain = session.forward_outcomes.values().any(|outcome| *outcome == ForwardOutcome::Uncertain);
        let error = session.forward_error.clone().filter(|_| !session.forward_targets.is_empty());
        let warning = palette(cx).warning;
        dialog_shell(tr(Key::ForwardTo), px(420.), sending, cx.listener(|this, _, _, cx| this.close(cx)), cx)
            .on_key_down(cx.listener(|this, event: &KeyDownEvent, _, cx| {
                if event.keystroke.key == "escape" {
                    cx.stop_propagation();
                    this.close(cx);
                }
            }))
            .child(
                v_flex()
                    .p(px(20.))
                    .gap(px(14.))
                    .child(search_field("forward-search", &self.search, cx).disabled(sending))
                    .when(!self.selected.is_empty(), |this| this.child(self.selection(cx)))
                    .child(div().h(px(210.)).child(self.results(cx)))
                    .when(uncertain, |this| {
                        this.child(note(tr(Key::ForwardUncertain), false, cx).text_color(warning))
                    })
                    .children(error.map(|error| note(error, true, cx)))
                    .child(
                        h_flex().justify_end().child(
                            Button::new("forward-send")
                                .primary()
                                .min_w(px(130.))
                                .label(tr(if sending { Key::SendingStatus } else { Key::ForwardMessage }))
                                .loading(sending)
                                .disabled(!can_send)
                                .on_click(cx.listener(|this, _, _, cx| this.send(cx))),
                        ),
                    ),
            )
    }
}

#[cfg(test)]
mod tests {
    use messenger_core::model::ForwardTarget;
    use messenger_store::ForwardOutcome::{Failed, Sent, Uncertain};

    use super::pending;

    #[test]
    fn only_untried_and_failed_targets_are_sent() {
        let targets =
            ["new", "sent", "failed", "unknown"].map(|id| ForwardTarget { thread_id: id.into(), ..Default::default() });
        let outcomes =
            [("sent", Sent), ("failed", Failed), ("unknown", Uncertain)].map(|(id, outcome)| (id.to_owned(), outcome));
        assert_eq!(pending(&targets, &outcomes.into()), ["new", "failed"]);
    }
}
