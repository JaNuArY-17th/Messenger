//! Layout of the composer: error, reply or edit banner, buttons, input and send button.
use gpui_kit::component::{
    Disableable as _,
    button::Button,
    h_flex,
    input::{Enter, Escape, IndentInline, MoveDown, MoveUp, Textarea},
    popover::Popover,
    spinner::Spinner,
    v_flex,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::{Key, language, replying_to, tr};
use messenger_core::model::{Capabilities, PastedChatImage, PastedImageState};
use messenger_core::usecase::quick_emoji;
use messenger_ui::{Glyph, MediaImage, emoji_image, glyph, palette};

use super::widgets::{chat_accent, chat_theme, icon_button, note, theme_color};
use super::{Composer, Picker, highlight, mention_list};

const ROW: Pixels = px(36.);
const THUMBNAIL: Pixels = px(56.);

impl Composer {
    /// What is being answered or edited, with a button to stop.
    fn render_context(&self, accent: Hsla, cx: &mut Context<Self>) -> Option<impl IntoElement + use<>> {
        let colors = palette(cx);
        let session = self.session.read(cx);
        let (title, body) = if let Some(message) = &session.replying_to {
            let name = match (message.is_outgoing, message.sender_name.as_str()) {
                (true, _) => tr(Key::Yourself),
                (false, "") => tr(Key::MessageWord),
                (false, name) => name,
            };
            let body = if message.text.is_empty() { tr(Key::AttachmentLabel) } else { &message.text };
            (replying_to(name, language()), body.to_owned())
        } else if let Some(message) = &session.editing {
            (tr(Key::EditingBanner).to_owned(), message.text.clone())
        } else {
            return None;
        };
        let cancel = language().pick("Hủy (Esc)", "Cancel (Esc)");
        Some(
            h_flex()
                .mx(px(14.))
                .pt_2()
                .gap(px(10.))
                .border_t_1()
                .border_color(colors.panel_border)
                .child(div().flex_none().w(px(3.)).h(px(28.)).rounded(px(2.)).bg(accent))
                .child(
                    v_flex()
                        .flex_1()
                        .min_w_0()
                        .text_size(px(12.))
                        .child(div().truncate().font_weight(FontWeight::SEMIBOLD).child(title))
                        .child(div().truncate().text_color(colors.text_muted).child(body.replace('\n', " "))),
                )
                .child(
                    icon_button("cancel-context", Glyph::CloseCircle, px(15.), colors.text_muted, cancel).on_click(
                        cx.listener(|this, _, window, cx| {
                            this.session.update(cx, |session, cx| session.cancel_compose_context(cx));
                            this.focus(window, cx);
                        }),
                    ),
                ),
        )
    }

    fn render_picker(&self, picker: Picker, trigger: Button, cx: &mut Context<Self>) -> impl IntoElement + use<> {
        let current = self.picker.as_ref().filter(|(open, ..)| *open == picker);
        let focus = current.map(|(.., focus)| focus.clone());
        let content = current.map(|(_, view, _)| view.clone());
        let (id, anchor) = match picker {
            Picker::Emoji => ("emoji-popover", Anchor::BottomRight),
            Picker::Sticker => ("sticker-popover", Anchor::BottomLeft),
            Picker::Gif => ("gif-popover", Anchor::BottomLeft),
            Picker::Poll => ("poll-popover", Anchor::BottomLeft),
        };
        Popover::new(id)
            .anchor(anchor)
            .open(content.is_some())
            .on_open_change(cx.listener(move |this, open: &bool, window, cx| {
                if *open || this.picker.as_ref().is_some_and(|(current, ..)| *current == picker) {
                    this.set_picker(open.then_some(picker), window, cx);
                }
            }))
            .trigger(trigger)
            .when_some(focus, |this, focus| this.track_focus(&focus))
            .p_0()
            .content(move |_, _, _| div().children(content.clone()))
    }

    fn render_tools(&self, accent: Hsla, cx: &mut Context<Self>) -> impl IntoElement + use<> {
        let session = self.session.read(cx);
        let has = |capability| session.capabilities.contains(capability);
        let is_group = self.thread_id.as_ref().is_some_and(|id| session.is_group(id));
        let (attach, stickers, gifs) =
            (has(Capabilities::ATTACHMENTS), has(Capabilities::STICKERS), has(Capabilities::GIFS));
        let polls = has(Capabilities::POLLS) && is_group;
        let busy = session.is_sending_file || is_sending_images(&session.pasted_images);
        let tool = |id: &'static str, icon, size, label| {
            icon_button(id, icon, px(size), accent, tr(label)).disabled(busy)
        };
        h_flex()
            .flex_none()
            .h(ROW)
            .gap(px(2.))
            .when(attach, |this| {
                let choose = |this: &mut Self, _: &ClickEvent, _: &mut Window, cx: &mut Context<Self>| {
                    this.attach_files(cx);
                };
                this.child(tool("attach-file", Glyph::AddCircle, 19., Key::AttachFile).on_click(cx.listener(choose)))
                    .child(tool("attach-photo", Glyph::Gallery, 17., Key::SendPhoto).on_click(cx.listener(choose)))
            })
            .when(stickers, |this| {
                let trigger = tool("open-stickers", Glyph::Sticker, 19., Key::SendSticker);
                this.child(self.render_picker(Picker::Sticker, trigger, cx))
            })
            .when(gifs, |this| {
                let trigger = tool("open-gifs", Glyph::Gif, 19., Key::SendGif);
                this.child(self.render_picker(Picker::Gif, trigger, cx))
            })
            .when(polls, |this| {
                let trigger = tool("open-poll", Glyph::LayersMinimalistic, 19., Key::CreatePoll);
                this.child(self.render_picker(Picker::Poll, trigger, cx))
            })
    }

    fn render_thumbnails(&self, cx: &mut Context<Self>) -> Option<impl IntoElement + use<>> {
        let session = self.session.read(cx);
        if session.editing.is_some() || session.pasted_images.is_empty() {
            return None;
        }
        let can_remove = !is_sending_images(&session.pasted_images);
        let images: Vec<_> = session.pasted_images.iter().map(|image| (image.id, image.state)).collect();
        let colors = palette(cx);
        let thumbnails = images.into_iter().enumerate().map(|(index, (id, state))| {
            let label = language().pick("Xóa ảnh", "Remove image");
            div()
                .relative()
                .flex_none()
                .pt(px(8.))
                .pr(px(8.))
                .child(
                    div()
                        .relative()
                        .size(THUMBNAIL)
                        .rounded(px(8.))
                        .overflow_hidden()
                        .bg(colors.hover)
                        .children(self.thumbnails.get(&id).map(|image| {
                            img(image.clone()).size_full().rounded(px(8.)).object_fit(ObjectFit::Cover)
                        }))
                        .when(state != PastedImageState::Ready, |this| {
                            this.child(
                                h_flex()
                                    .absolute()
                                    .inset_0()
                                    .justify_center()
                                    .bg(black().opacity(0.35))
                                    .text_color(white())
                                    .map(|this| match state {
                                        PastedImageState::Sending => this.child(Spinner::new()),
                                        _ => this.child(glyph(Glyph::DangerTriangle, px(18.)).text_color(colors.warning)),
                                    }),
                            )
                        }),
                )
                .when(can_remove, |this| {
                    this.child(
                        icon_button(("remove-image", index), Glyph::Close, px(8.), white(), label)
                            .absolute()
                            .top_0()
                            .right_0()
                            .rounded_full()
                            .bg(black().opacity(0.72))
                            .on_click(cx.listener(move |this, _, _, cx| {
                                this.session.update(cx, |session, cx| session.remove_pasted_image(id, cx));
                            })),
                    )
                })
        });
        Some(h_flex().id("pasted-images").w_full().px(px(12.)).overflow_x_scroll().children(thumbnails))
    }

    fn render_send(&self, accent: Hsla, cx: &mut Context<Self>) -> Button {
        let session = self.session.read(cx);
        let has_images = session.editing.is_none() && !session.pasted_images.is_empty();
        if !self.text.trim().is_empty() || has_images || session.editing.is_some() {
            return icon_button("send", Glyph::Send, px(21.), accent, tr(Key::SendShortcut))
                .size(ROW)
                .disabled(!self.can_send(cx))
                .on_click(cx.listener(|this, _, window, cx| {
                    this.submit(cx);
                    this.focus(window, cx);
                }));
        }
        let header = session.header.as_ref().filter(|header| Some(&header.thread_id) == self.thread_id.as_ref());
        let emoji = quick_emoji(header.and_then(|header| header.custom_emoji.as_deref()));
        let image = header.and_then(|header| header.custom_emoji_image_url.clone());
        let label = tr(Key::SendQuickReaction);
        let button = if emoji == "👍" {
            icon_button("quick-reaction", Glyph::Like, px(19.), accent, label)
        } else {
            let artwork = match image.filter(|url| url.starts_with("https://")) {
                Some(url) => MediaImage::new(url, session.media_fetcher()).size(px(23.)).into_any_element(),
                None => emoji_image(emoji, px(22.)),
            };
            super::widgets::child_button("quick-reaction", artwork, label)
        };
        button.size(ROW).on_click(cx.listener(|this, _, _, cx| {
            this.session.update(cx, |session, cx| session.send_quick_reaction(cx));
        }))
    }

    fn render_input(&self, accent: Hsla, cx: &mut Context<Self>) -> impl IntoElement + use<> {
        let colors = palette(cx);
        let session = self.session.read(cx);
        let background = chat_theme(session).and_then(|theme| theme_color(theme.input.as_deref()));
        let is_sending = is_sending_images(&session.pasted_images);
        let fetcher = session.media_fetcher();
        let view = cx.weak_entity();
        let emoji = icon_button("open-emoji", Glyph::SmileCircle, px(19.), accent, tr(Key::InsertEmoji))
            .disabled(is_sending);
        let suggestions = self.query.as_ref().map(|query| {
            mention_list::render(&query.candidates, query.selected, &self.mention_scroll, accent, fetcher, cx)
        });
        v_flex()
            .relative()
            .flex_1()
            .min_w_0()
            .rounded(px(18.))
            .bg(background.unwrap_or(colors.field))
            .children(self.render_thumbnails(cx))
            .child(
                h_flex()
                    .items_end()
                    .min_h(ROW)
                    .child(
                        div()
                            .relative()
                            .flex_1()
                            .min_w_0()
                            .py(px(3.))
                            .pl(px(4.))
                            // Before the input: while suggestions are open these keys belong to them.
                            .capture_action(cx.listener(|this, _: &MoveUp, _, cx| {
                                if this.query.is_some() {
                                    this.move_selection(false, cx);
                                    cx.stop_propagation();
                                }
                            }))
                            .capture_action(cx.listener(|this, _: &MoveDown, _, cx| {
                                if this.query.is_some() {
                                    this.move_selection(true, cx);
                                    cx.stop_propagation();
                                }
                            }))
                            .capture_action(cx.listener(|this, action: &Enter, window, cx| {
                                if this.query.is_some() && !action.shift {
                                    this.insert_mention(window, cx);
                                    cx.stop_propagation();
                                }
                            }))
                            .capture_action(cx.listener(|this, _: &IndentInline, window, cx| {
                                if this.query.is_some() {
                                    this.insert_mention(window, cx);
                                    cx.stop_propagation();
                                }
                            }))
                            .capture_action(cx.listener(|this, _: &Escape, _, cx| {
                                if this.escape(cx) {
                                    cx.stop_propagation();
                                }
                            }))
                            .child(highlight::render(self.input.clone(), highlight::ranges(self)))
                            .child(
                                Textarea::new(&self.input)
                                    .appearance(false)
                                    .bordered(false)
                                    .readonly(is_sending)
                                    .text_size(px(13.5))
                                    .aria_label(tr(Key::MessagePlaceholder))
                                    .on_paste(move |item, _, cx| {
                                        view.update(cx, |this, cx| this.paste(item, cx)).unwrap_or(false)
                                    }),
                            ),
                    )
                    .child(
                        h_flex()
                            .flex_none()
                            .size(ROW)
                            .justify_center()
                            .child(self.render_picker(Picker::Emoji, emoji, cx)),
                    ),
            )
            .children(suggestions)
    }
}

fn is_sending_images(images: &[PastedChatImage]) -> bool {
    images.iter().any(|image| image.state == PastedImageState::Sending)
}

impl Render for Composer {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        if self.thread_id.is_none() {
            return div().into_any_element();
        }
        let session = self.session.read(cx);
        let accent = chat_accent(session, cx);
        let background = chat_theme(session).and_then(|theme| theme_color(theme.composer.as_deref()));
        let error = session.send_error.clone();
        v_flex()
            .flex_none()
            .w_full()
            .children(error.map(|error| note(error, true, cx).px(px(14.)).pt_2()))
            .children(self.render_context(accent, cx))
            .child(
                h_flex()
                    .items_end()
                    .gap(px(8.))
                    .px(px(14.))
                    .py(px(9.))
                    .when_some(background, |this, color| this.bg(color))
                    .child(self.render_tools(accent, cx))
                    .child(self.render_input(accent, cx))
                    .child(self.render_send(accent, cx)),
            )
            .into_any_element()
    }
}
