//! Poll creation form shown above the composer.
use std::rc::Rc;

use gpui_kit::component::{
    Disableable as _, Sizable as _,
    button::{Button, ButtonVariants as _},
    input::{Input, InputEvent, InputState},
    scroll::ScrollableElement as _,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::{Key, language, tr};
use messenger_store::{Session, Workspace};
use messenger_ui::{Glyph, glyph, palette};

use super::widgets::{chat_accent, close_button, note};

const MIN_OPTIONS: usize = 2;
const MAX_OPTIONS: usize = 50;
const FIELD_HEIGHT: f32 = 36.;
const FIELD_GAP: f32 = 8.;

struct PollOption {
    id: usize,
    input: Entity<InputState>,
    _subscription: Subscription,
}

pub(crate) struct PollForm {
    session: Entity<Session>,
    on_close: Rc<dyn Fn(&mut Window, &mut App)>,
    question: Entity<InputState>,
    options: Vec<PollOption>,
    next_id: usize,
    scroll: ScrollHandle,
    /// `send_revision` when the poll was submitted, until its result is known.
    submitted: Option<u64>,
    error: Option<SharedString>,
    _subscriptions: Vec<Subscription>,
}

impl PollForm {
    pub(crate) fn new(
        workspace: Entity<Workspace>,
        on_close: impl Fn(&mut Window, &mut App) + 'static,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let session = workspace.read(cx).active_session().clone();
        let question = cx.new(|cx| InputState::new(window, cx).placeholder(tr(Key::PollQuestionPlaceholder)));
        let subscriptions = vec![
            cx.subscribe_in(&question, window, Self::on_input),
            cx.observe_in(&session, window, |this, _, window, cx| this.check_result(window, cx)),
        ];
        question.update(cx, |question, cx| question.focus(window, cx));
        let mut this = Self {
            session,
            on_close: Rc::new(on_close),
            question,
            options: Vec::new(),
            next_id: 0,
            scroll: ScrollHandle::new(),
            submitted: None,
            error: None,
            _subscriptions: subscriptions,
        };
        for _ in 0..MIN_OPTIONS {
            this.add_option(window, cx);
        }
        this
    }

    fn add_option(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let input = cx.new(|cx| InputState::new(window, cx));
        let subscription = cx.subscribe_in(&input, window, Self::on_input);
        self.options.push(PollOption { id: self.next_id, input, _subscription: subscription });
        self.next_id += 1;
        self.number_options(window, cx);
    }

    fn remove_option(&mut self, id: usize, window: &mut Window, cx: &mut Context<Self>) {
        self.options.retain(|option| option.id != id);
        self.number_options(window, cx);
    }

    fn number_options(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        for (ix, option) in self.options.iter().enumerate() {
            let label = format!("{} {}", tr(Key::PollOptionPlaceholder), ix + 1);
            option.input.update(cx, |input, cx| input.set_placeholder(label, window, cx));
        }
        cx.notify();
    }

    fn on_input(&mut self, _: &Entity<InputState>, event: &InputEvent, window: &mut Window, cx: &mut Context<Self>) {
        match event {
            InputEvent::Change => cx.notify(),
            InputEvent::PressEnter { .. } => {
                let mut fields = std::iter::once(&self.question).chain(self.options.iter().map(|o| &o.input));
                match fields.find(|field| field.read(cx).value().trim().is_empty()).cloned() {
                    Some(empty) => empty.update(cx, |field, cx| field.focus(window, cx)),
                    None => self.submit(window, cx),
                }
            }
            _ => {}
        }
    }

    fn poll(&self, cx: &App) -> Result<(String, Vec<String>), Invalid> {
        let options: Vec<_> = self.options.iter().map(|option| option.input.read(cx).value()).collect();
        validate(&self.question.read(cx).value(), &options)
    }

    fn submit(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Ok((question, options)) = self.poll(cx) else { return };
        if self.submitted.is_some() {
            return;
        }
        self.error = None;
        self.submitted = Some(self.session.read(cx).send_revision);
        self.session.update(cx, |session, cx| session.create_poll(question, options, cx));
        self.check_result(window, cx);
        cx.notify();
    }

    /// Closes once the store reports the send; keeps the form when it reports an error.
    fn check_result(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(revision) = self.submitted else { return };
        let session = self.session.read(cx);
        if let Some(error) = &session.send_error {
            self.error = Some(error.clone().into());
            self.submitted = None;
            cx.notify();
        } else if session.send_revision != revision {
            self.submitted = None;
            self.close(window, cx);
        }
    }

    fn close(&self, window: &mut Window, cx: &mut App) {
        let on_close = self.on_close.clone();
        window.defer(cx, move |window, cx| on_close(window, cx));
    }

    fn field(&self, id: impl Into<ElementId>, input: &Entity<InputState>, cx: &App) -> Input {
        Input::new(input)
            .id(id)
            .appearance(false)
            .disabled(self.submitted.is_some())
            .h(px(FIELD_HEIGHT))
            .px_3()
            .text_size(px(13.))
            .rounded(px(18.))
            .bg(palette(cx).field)
    }
}

#[derive(Debug, PartialEq)]
enum Invalid {
    Incomplete,
    Duplicate,
}

/// Trimmed question and options, ready to send.
fn validate(question: &str, options: &[impl AsRef<str>]) -> Result<(String, Vec<String>), Invalid> {
    let question = question.trim();
    let options: Vec<_> = options.iter().map(|option| option.as_ref().trim().to_owned()).collect();
    if question.is_empty() || !(MIN_OPTIONS..=MAX_OPTIONS).contains(&options.len()) || options.iter().any(String::is_empty)
    {
        return Err(Invalid::Incomplete);
    }
    if options.iter().enumerate().any(|(ix, option)| options[..ix].contains(option)) {
        return Err(Invalid::Duplicate);
    }
    Ok((question.to_owned(), options))
}

impl Focusable for PollForm {
    fn focus_handle(&self, cx: &App) -> FocusHandle {
        self.question.focus_handle(cx)
    }
}

impl Render for PollForm {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        let accent = chat_accent(self.session.read(cx), cx);
        let count = self.options.len();
        let list_height = (count as f32 * (FIELD_HEIGHT + FIELD_GAP) - FIELD_GAP).min(212.);
        let poll = self.poll(cx);
        let missing_option = self.options.iter().any(|option| option.input.read(cx).value().trim().is_empty());
        let hint = match (&self.error, &poll) {
            (Some(error), _) => Some(note(error.clone(), true, cx)),
            (_, Err(Invalid::Duplicate)) => {
                Some(note(language().pick("Các lựa chọn phải khác nhau", "Options must be different"), true, cx))
            }
            _ if missing_option => Some(note(tr(Key::PollOptionCountHint), false, cx)),
            _ => None,
        };

        div()
            .id("poll-form")
            .w(px(320.))
            .p_4()
            .flex()
            .flex_col()
            .gap_3p5()
            .text_color(colors.text)
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap_2()
                    .child(glyph(Glyph::LayersMinimalistic, px(20.)).text_color(accent))
                    .child(div().flex_1().text_size(px(16.)).font_weight(FontWeight::BOLD).child(tr(Key::CreatePoll)))
                    .child(
                        close_button("poll-close", cx).on_click(cx.listener(|this, _, window, cx| this.close(window, cx))),
                    ),
            )
            .child(self.field("poll-question", &self.question, cx))
            .child(
                div()
                    .relative()
                    .h(px(list_height))
                    .child(
                        div()
                            .id("poll-options")
                            .size_full()
                            .overflow_y_scroll()
                            .track_scroll(&self.scroll)
                            .flex()
                            .flex_col()
                            .gap(px(FIELD_GAP))
                            .children(self.options.iter().map(|option| {
                                let id = option.id;
                                div()
                                    .flex()
                                    .flex_shrink_0()
                                    .items_center()
                                    .gap_1p5()
                                    .child(div().flex_1().min_w_0().child(self.field(("poll-option", id), &option.input, cx)))
                                    .when(count > MIN_OPTIONS, |row| {
                                        let label = language().pick("Xóa lựa chọn", "Remove option");
                                        row.child(
                                            close_button(("poll-remove", id), cx)
                                                .tooltip(label)
                                                .accessibility_label(label)
                                                .on_click(cx.listener(move |this, _, window, cx| {
                                                    this.remove_option(id, window, cx);
                                                })),
                                        )
                                    })
                            })),
                    )
                    .vertical_scrollbar(&self.scroll),
            )
            .when(count < MAX_OPTIONS, |this| {
                this.child(
                    div().flex().child(
                        Button::new("poll-add")
                            .ghost()
                            .small()
                            .text_color(accent)
                            .child(glyph(Glyph::AddCircle, px(16.)).text_color(accent))
                            .child(tr(Key::AddPollOption))
                            .accessibility_label(tr(Key::AddPollOption))
                            .on_click(cx.listener(|this, _, window, cx| {
                                this.add_option(window, cx);
                                this.scroll.scroll_to_bottom();
                                if let Some(option) = this.options.last() {
                                    option.input.update(cx, |input, cx| input.focus(window, cx));
                                }
                            })),
                    ),
                )
            })
            .children(hint)
            .child(
                Button::new("poll-send")
                    .primary()
                    .w_full()
                    .label(tr(Key::SendPoll))
                    .loading(self.submitted.is_some())
                    .disabled(poll.is_err())
                    .on_click(cx.listener(|this, _, window, cx| this.submit(window, cx))),
            )
    }
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;

    #[test]
    fn polls_need_a_question_and_two_different_options() {
        assert_eq!(validate(" Ăn gì? ", &["Phở ", "Bún"]), Ok(("Ăn gì?".into(), vec!["Phở".into(), "Bún".into()])));
        assert_eq!(validate("", &["a", "b"]), Err(Invalid::Incomplete));
        assert_eq!(validate("q", &["a"]), Err(Invalid::Incomplete));
        assert_eq!(validate("q", &["a", " "]), Err(Invalid::Incomplete));
        assert_eq!(validate("q", &["a", "b", "a "]), Err(Invalid::Duplicate));
        assert_eq!(validate("q", &["x"; 51]), Err(Invalid::Incomplete));
    }
}
