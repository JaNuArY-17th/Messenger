//! One message row: time divider, sender, avatar, quote, body, reactions and delivery status.
use std::ops::Range;
use std::time::Duration;

use gpui_kit::component::{
    Sizable as _,
    button::{Button, ButtonVariants as _},
    h_flex,
    menu::ContextMenuExt as _,
    tooltip::Tooltip,
    v_flex,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::dates::hover_timestamp;
use messenger_core::l10n::{Key, Language, seen_by, tr};
use messenger_core::model::{Capabilities, Message, MessageMention, MessageReadReceipt, ReplyPreview};
use messenger_core::usecase::grouping::{BubbleGroupPosition, delivery_status_text};
use messenger_core::usecase::mentions::mention_byte_range;
use messenger_core::usecase::reactions::ReactionSummary;
use messenger_store::{MessageGroupInfo, Overlay};
use messenger_ui::{Avatar, EmojiText, Glyph, emoji_image, glyph};

use super::policy::{self, Command};
use super::style::{bubble_corners, rounded_by};
use super::{MessageList, RowContext};
use crate::details::link_ranges;

/// Space for the quote that slides under the reply bubble.
const QUOTE_OVERLAP: Pixels = px(16.);

/// Element id that stays with a message.
pub(super) fn row_id(part: &'static str, message_id: &str) -> ElementId {
    SharedString::from(format!("{part}-{message_id}")).into()
}

impl MessageList {
    pub(super) fn render_message(
        &mut self,
        message: Message,
        group: MessageGroupInfo,
        is_first: bool,
        context: &RowContext,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let colors = context.style.colors;
        if message.is_system_message() {
            let receipts = read_receipts(&message);
            return v_flex()
                .id(row_id("system", &message.id))
                .w_full()
                .px(px(16.))
                .pt(if is_first { px(0.) } else { px(10.) })
                .gap(px(2.))
                .children(message.section_timestamp.as_ref().filter(|text| !text.is_empty()).map(|text| {
                    small_text(text.clone(), 11.5, colors.text_muted).w_full().py(px(10.)).text_center()
                }))
                .child(
                    div()
                        .w_full()
                        .px(px(24.))
                        .py(px(6.))
                        .text_size(px(12.))
                        .text_color(colors.text_muted)
                        .text_center()
                        .child(EmojiText::new(message.text.clone())),
                )
                .when(!receipts.is_empty(), |this| this.child(render_receipts(&message.id, &receipts, context)))
                .into_any_element();
        }
        let outgoing = message.is_outgoing;
        let show_sender = context.is_group && !group.same_prev && !outgoing && !message.sender_name.is_empty();
        let ends_group = matches!(group.position, BubbleGroupPosition::Single | BubbleGroupPosition::Bottom);
        let receipts = read_receipts(&message);
        let hover_id = message.id.clone();

        let mut body = v_flex().min_w_0().gap(px(3.)).when(outgoing, |this| this.items_end()).when(!outgoing, |this| this.items_start());
        if message.is_pinned {
            body = body.child(small_text(tr(Key::PinnedMessage), 10., colors.text_muted));
        }
        if let Some(reply) = &message.reply_to {
            body = body.child(self.render_quote(&message, reply, context, cx));
        }
        body = body.child(self.render_bubble(&message, group, context, window, cx));
        if policy::is_failed(&message) {
            body = body.child(self.render_failure(&message, context, cx));
        } else {
            let status = delivery_status_text(&message, group.is_thread_final, context.language);
            if message.is_edited || status.is_some() {
                body = body.child(
                    h_flex()
                        .gap(px(4.))
                        .pt(px(1.))
                        .when(message.is_edited, |this| {
                            this.child(small_text(tr(Key::EditedLabel), 10., colors.text_muted.opacity(0.7)))
                        })
                        .children(status.map(|status| small_text(status, 10.5, colors.text_muted))),
                );
            }
        }

        v_flex()
            .id(row_id("message", &message.id))
            .w_full()
            .px(px(16.))
            .pt(if is_first {
                px(0.)
            } else if group.same_prev {
                px(2.)
            } else {
                px(10.)
            })
            .gap(px(2.))
            .on_hover(cx.listener(move |this, hovered: &bool, _, cx| {
                if *hovered {
                    this.hovered = Some(hover_id.clone());
                } else if this.hovered.as_deref() == Some(&hover_id) {
                    this.hovered = None;
                } else {
                    return;
                }
                cx.notify();
            }))
            .children(message.section_timestamp.as_ref().filter(|text| !text.is_empty()).map(|text| {
                small_text(text.clone(), 11.5, colors.text_muted).w_full().py(px(10.)).text_center()
            }))
            .when(show_sender, |this| {
                this.child(small_text(message.sender_name.clone(), 11., colors.text_muted).pl(px(34.)).pt(px(4.)))
            })
            .child(
                h_flex()
                    .w_full()
                    .items_end()
                    .gap(px(8.))
                    .when(outgoing, |this| this.justify_end())
                    .when(!outgoing, |this| {
                        this.child(div().flex_none().w(px(26.)).when(ends_group, |slot| {
                            let name = if message.sender_name.is_empty() {
                                context.title.clone()
                            } else {
                                message.sender_name.clone().into()
                            };
                            let url = message.sender_avatar_url.clone().or_else(|| context.avatar_url.clone());
                            slot.child(Avatar::new(name, px(26.)).url(url).fetcher(context.fetcher.clone()))
                        }))
                    })
                    .child(body),
            )
            .when(!receipts.is_empty(), |this| this.child(render_receipts(&message.id, &receipts, context)))
            .into_any_element()
    }

    /// Body with everything that hangs on it: context menu, tooltip, reactions and hover controls.
    fn render_bubble(
        &mut self,
        message: &Message,
        group: MessageGroupInfo,
        context: &RowContext,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let content = v_flex()
            .max_w(context.bubble_width)
            .gap(px(3.))
            .when(message.is_outgoing, |this| this.items_end())
            .when(!message.is_outgoing, |this| this.items_start())
            .children(self.render_media(message, context, cx))
            .children(message.poll.as_ref().map(|poll| self.render_poll(message, poll, context, cx)))
            .when(policy::shows_text(message), |this| {
                this.child(if message.is_standalone_big_emoji() {
                    big_emoji(message)
                } else {
                    text_bubble(message, group.position, context)
                })
            })
            .children(self.render_files(message, context, cx));

        let timestamp = (!policy::is_sending(message) && !policy::is_failed(message))
            .then(|| hover_timestamp(message.timestamp_ms, &message.timestamp_text, context.language))
            .flatten()
            .filter(|_| !self.moving);
        let menu = self.menu_builder(message, context.capabilities, cx);
        let bubble = div()
            .id(row_id("bubble", &message.id))
            .child(content)
            .when_some(timestamp, |this, text| {
                this.tooltip(move |window, cx| Tooltip::new(text.clone()).build(window, cx))
            })
            .context_menu(move |popup, window, cx| menu(popup, true, window, cx));

        let bubble = match self.highlighted.as_ref().filter(|(id, _)| *id == message.id) {
            Some((_, pulse)) => div()
                .child(bubble)
                .with_animation(("pulse", *pulse), Animation::new(Duration::from_millis(950)), |this, t| {
                    // A third of the time to fade, the rest to come back.
                    let dip = if t < 0.35 { t / 0.35 } else { (1. - t) / 0.65 };
                    this.opacity(1. - 0.45 * dip)
                })
                .into_any_element(),
            None => bubble.into_any_element(),
        };

        div()
            .relative()
            .when(!message.reactions.is_empty(), |this| this.mb(px(14.)))
            .child(bubble)
            .when(!message.reactions.is_empty(), |this| this.child(self.render_reactions(message, context, cx)))
            .children(self.render_toolbar(message, context, window, cx))
            .into_any_element()
    }

    fn render_quote(
        &self,
        message: &Message,
        reply: &ReplyPreview,
        context: &RowContext,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let colors = context.style.colors;
        let sender = match reply.sender_name.as_str() {
            "You" => tr(Key::Yourself).into(),
            "" => tr(Key::MessageWord).into(),
            name => SharedString::from(name.to_owned()),
        };
        let unsent = reply.snippet == "[Message unsent]";
        let target = reply.target_id.clone().filter(|id| !id.is_empty());
        let side = if message.is_outgoing { px(0.) } else { px(16.) };
        let quote = v_flex()
            .id(row_id("quote", &message.id))
            .max_w(context.bubble_width)
            .mb(-QUOTE_OVERLAP - px(3.))
            .gap(px(4.))
            .when(message.is_outgoing, |this| this.items_end())
            .when(!message.is_outgoing, |this| this.items_start())
            .child(
                h_flex()
                    .gap(px(4.))
                    .max_w_full()
                    .text_size(px(12.))
                    .text_color(colors.text)
                    .child(glyph(Glyph::Reply, px(13.)).flex_none().text_color(colors.text))
                    .child(div().min_w_0().truncate().child(sender)),
            )
            .child(
                div()
                    .max_w_full()
                    .px(px(12.))
                    .pt(px(7.))
                    .pb(px(7.) + QUOTE_OVERLAP)
                    .rounded_t(px(18.))
                    .rounded_br(side)
                    .rounded_bl(px(16.) - side)
                    .bg(colors.field)
                    .text_size(px(13.))
                    .text_color(colors.text_muted)
                    .line_clamp(2)
                    .child(EmojiText::new(quote_text(&reply.snippet, context.language))),
            );
        match target {
            Some(target) => quote
                .role(Role::Button)
                .aria_label(context.language.pick("Đi đến tin nhắn gốc", "Go to original message"))
                .on_click(cx.listener(move |this, _, window, cx| {
                    if unsent {
                        this.show_original_unavailable(cx);
                    } else {
                        this.jump_to(target.clone(), window, cx);
                    }
                })),
            None => quote,
        }
    }

    fn render_reactions(&self, message: &Message, context: &RowContext, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = context.style.colors;
        let summary = ReactionSummary::new(&message.reactions);
        let single = summary.total_count == 1;
        let badge = h_flex()
            .id(row_id("reactions", &message.id))
            .absolute()
            .bottom(px(-12.))
            .right(px(-2.))
            .h(px(22.))
            .min_w(px(22.))
            .justify_center()
            .px(if single { px(4.) } else { px(6.) })
            .gap(px(1.5))
            .rounded_full()
            .bg(colors.overlay)
            .shadow_sm()
            .children(summary.displayed_emojis.iter().map(|emoji| emoji_image(emoji, px(14.))))
            .when(!single, |this| {
                this.child(
                    small_text(summary.total_count.to_string(), 11., colors.text_muted)
                        .font_weight(FontWeight::SEMIBOLD)
                        .pl(px(1.5)),
                )
            });
        if !context.capabilities.contains(Capabilities::REACTIONS) {
            return badge;
        }
        let message = message.clone();
        badge
            .role(Role::Button)
            .aria_label(tr(Key::MessageReactionsTitle))
            .on_click(cx.listener(move |this, _, _, cx| this.open_overlay(Overlay::Reactions(message.clone()), cx)))
    }

    fn render_failure(&self, message: &Message, context: &RowContext, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = context.style.colors;
        let button = |part, label: &'static str, color, command, cx: &mut Context<Self>| {
            let message = message.clone();
            Button::new(row_id(part, &message.id))
                .text()
                .xsmall()
                .child(small_text(label, 10.5, color).font_weight(FontWeight::SEMIBOLD))
                .accessibility_label(label)
                .on_click(cx.listener(move |this, _, window, cx| this.perform(command, &message, window, cx)))
        };
        h_flex()
            .gap(px(8.))
            .pt(px(2.))
            .child(
                h_flex()
                    .gap(px(4.))
                    .child(glyph(Glyph::DangerTriangle, px(11.)).text_color(colors.danger))
                    .child(small_text(tr(Key::FailedStatus), 10.5, colors.danger).font_weight(FontWeight::SEMIBOLD)),
            )
            .child(button("retry", tr(Key::Retry), context.style.accent, Command::Retry, cx))
            .child(button("delete", tr(Key::Delete), colors.text_muted, Command::DeleteFailed, cx))
    }
}

pub(super) fn small_text(text: impl Into<SharedString>, size: f32, color: Hsla) -> Div {
    div().text_size(px(size)).font_weight(FontWeight::MEDIUM).text_color(color).child(text.into())
}

fn text_bubble(message: &Message, position: BubbleGroupPosition, context: &RowContext) -> AnyElement {
    let style = &context.style;
    let color = if message.is_outgoing { style.outgoing_text } else { style.incoming_text };
    let links = link_ranges(&message.text);
    let mentions = mention_ranges(&message.text, message.mentions.as_deref().unwrap_or_default());
    let clickable: Vec<_> = links.iter().map(|(range, _)| range.clone()).collect();
    let urls: Vec<String> = links.into_iter().map(|(_, url)| url).collect();
    let text = EmojiText::new(message.text.clone())
        .highlights(highlights(&clickable, &mentions, message.is_outgoing, style.accent))
        .selectable(row_id("text", &message.id))
        .on_click(clickable, move |index, _, cx| cx.open_url(&urls[index]));
    let bubble = div()
        .max_w_full()
        .px(if style.compact { px(12.) } else { px(14.) })
        .py(if style.compact { px(7.) } else { px(9.) })
        .when(message.is_outgoing, |this| this.bg(style.outgoing))
        .when(!message.is_outgoing, |this| this.bg(style.incoming))
        .text_size(style.font_size)
        .line_height(relative(1.3))
        .text_color(color.opacity(if message.is_optimistic { 0.68 } else { 1. }))
        .child(text);
    rounded_by(bubble, bubble_corners(message.is_outgoing, position, style.radius)).into_any_element()
}

fn big_emoji(message: &Message) -> AnyElement {
    use unicode_segmentation::UnicodeSegmentation as _;
    h_flex()
        .gap(px(2.))
        .py(px(2.))
        .when(message.is_optimistic, |this| this.opacity(0.7))
        .children(message.text.trim().graphemes(true).map(|emoji| emoji_image(emoji, px(42.))))
        .into_any_element()
}

fn mention_ranges(text: &str, mentions: &[MessageMention]) -> Vec<Range<usize>> {
    let mut ranges: Vec<_> = mentions.iter().filter_map(|m| mention_byte_range(text, m)).collect();
    ranges.sort_by_key(|range| range.start);
    let mut end = 0;
    ranges.retain(|range| {
        let keep = range.start >= end && !range.is_empty();
        if keep {
            end = range.end;
        }
        keep
    });
    ranges
}

/// Styles for links and mentions, in order and without overlap; a mention wins over a link.
fn highlights(
    links: &[Range<usize>],
    mentions: &[Range<usize>],
    outgoing: bool,
    accent: Hsla,
) -> Vec<(Range<usize>, HighlightStyle)> {
    let link = HighlightStyle {
        color: (!outgoing).then_some(accent),
        underline: Some(UnderlineStyle { thickness: px(1.), ..Default::default() }),
        ..Default::default()
    };
    let mention = HighlightStyle {
        font_weight: Some(FontWeight::BOLD),
        ..Default::default()
    };
    let overlaps = |link: &Range<usize>| mentions.iter().any(|m| m.start < link.end && link.start < m.end);
    let mut all: Vec<_> = mentions.iter().map(|range| (range.clone(), mention)).collect();
    all.extend(links.iter().filter(|range| !overlaps(range)).map(|range| (range.clone(), link)));
    all.sort_by_key(|(range, _)| range.start);
    all
}

pub(super) fn quote_text(snippet: &str, language: Language) -> SharedString {
    match snippet {
        "[Photo]" => language.pick("Ảnh", "Photo"),
        "[Sticker]" => language.pick("Nhãn dán", "Sticker"),
        "[Video]" => "Video",
        "[GIF]" => "GIF",
        "[Audio]" => language.pick("Âm thanh", "Audio"),
        "[File]" => language.pick("Tệp", "File"),
        "[Message unsent]" => language.pick("Tin nhắn đã thu hồi", "Message unsent"),
        "" => language.pick("Không có nội dung trích dẫn", "Quote unavailable"),
        text => return text.to_owned().into(),
    }
    .into()
}

/// Receipts, or bare avatars from providers that report nothing else.
fn read_receipts(message: &Message) -> Vec<MessageReadReceipt> {
    if !message.read_receipts.is_empty() {
        return message.read_receipts.clone();
    }
    message
        .seen_by_avatars
        .iter()
        .map(|url| MessageReadReceipt { avatar_url: Some(url.clone()), ..Default::default() })
        .collect()
}

fn render_receipts(message_id: &str, receipts: &[MessageReadReceipt], context: &RowContext) -> impl IntoElement {
    const VISIBLE: usize = 5;
    let colors = context.style.colors;
    let names: Vec<&str> =
        receipts.iter().filter_map(|r| r.name.as_deref()).map(str::trim).filter(|name| !name.is_empty()).collect();
    let tooltip = (!names.is_empty()).then(|| SharedString::from(seen_by(&names.join(", "), context.language)));
    h_flex().w_full().justify_end().pt(px(2.)).child(
        h_flex()
            .id(row_id("receipts", message_id))
            .children(receipts.iter().take(VISIBLE).enumerate().map(|(index, receipt)| {
                let name = receipt.name.clone().filter(|name| !name.is_empty());
                div().when(index > 0, |this| this.ml(px(-3.))).child(
                    Avatar::new(name.map_or_else(|| context.title.clone(), Into::into), px(14.))
                        .url(receipt.avatar_url.clone())
                        .fetcher(context.fetcher.clone()),
                )
            }))
            .when(receipts.len() > VISIBLE, |this| {
                this.child(
                    small_text(format!("+{}", receipts.len() - VISIBLE), 8.5, colors.text_muted)
                        .ml(px(2.))
                        .px(px(4.))
                        .rounded_full()
                        .bg(colors.hover),
                )
            })
            .when_some(tooltip, |this, names| {
                this.aria_label(names.clone())
                    .tooltip(move |window, cx| Tooltip::new(names.clone()).build(window, cx))
            }),
    )
}

#[cfg(test)]
mod tests {
    use gpui_kit::{FontWeight, Hsla, rgb};
    use messenger_core::l10n::Language;
    use messenger_core::model::{Message, MessageMention, MessageReadReceipt};

    use super::{highlights, mention_ranges, quote_text, read_receipts};

    #[test]
    fn mentions_are_bold_without_pill_and_win_over_links() {
        let accent = Hsla::from(rgb(0x0085ff));
        let styled = highlights(&[0..10, 15..25], &[0..10], false, accent);
        assert_eq!(styled.len(), 2);
        assert_eq!(styled[0].0, 0..10);
        assert_eq!(styled[0].1.font_weight, Some(FontWeight::BOLD));
        assert_eq!(styled[0].1.background_color, None);
        assert_eq!(styled[0].1.color, None);
        assert_eq!(styled[1].0, 15..25);
        assert_eq!(styled[1].1.color, Some(accent));
    }

    #[test]
    fn mentions_use_utf16_offsets_and_never_overlap() {
        let mention = |offset, length| MessageMention { offset, length, ..Default::default() };
        let text = "😀 @Đức hi";
        // The emoji takes two UTF-16 units and four bytes.
        assert_eq!(mention_ranges(text, &[mention(3, 4), mention(4, 2), mention(90, 3)]), [5..12]);
        assert_eq!(&text[5..12], "@Đức");
    }

    #[test]
    fn quotes_translate_attachment_labels() {
        assert_eq!(quote_text("[Photo]", Language::Vi), "Ảnh");
        assert_eq!(quote_text("", Language::En), "Quote unavailable");
        assert_eq!(quote_text("hello", Language::En), "hello");
    }

    #[test]
    fn bare_avatars_stand_in_for_receipts() {
        let mut message = Message { seen_by_avatars: vec!["a".into(), "b".into()], ..Default::default() };
        assert_eq!(read_receipts(&message).len(), 2);
        message.read_receipts = vec![MessageReadReceipt { user_id: "7".into(), ..Default::default() }];
        assert_eq!(read_receipts(&message)[0].user_id, "7");
    }
}
