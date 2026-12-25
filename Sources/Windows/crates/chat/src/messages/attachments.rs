//! Photos, stickers, videos, files, link cards and polls inside a message.
use gpui_kit::component::{
    Icon, IconName, Sizable as _,
    button::{Button, ButtonVariants as _},
    h_flex,
    spinner::Spinner,
    v_flex,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::{Key, language, tr};
use messenger_core::model::{Capabilities, Message, MessageAttachment, PollContent};
use messenger_store::Overlay;
use messenger_ui::{EmojiText, Glyph, MediaImage, glyph, media_bytes};

use super::bubble::{row_id, small_text};
use super::policy::{self, duration_text, size_text, source_url};
use super::{MessageList, RowContext, files};
use crate::details::url_host;

const MEDIA_WIDTH: Pixels = px(280.);
const MEDIA_MAX_HEIGHT: Pixels = px(380.);
const GAP: Pixels = px(3.);

/// Size of a lone photo or video that keeps `ratio` inside `width` and the height limit.
fn fitted(ratio: Option<f64>, fallback: f32, width: Pixels) -> Size<Pixels> {
    let ratio = ratio.map(|ratio| ratio as f32).filter(|r| r.is_finite() && *r > 0.).unwrap_or(fallback);
    let height = width / ratio;
    if height > MEDIA_MAX_HEIGHT {
        size((MEDIA_MAX_HEIGHT * ratio).max(px(60.)), MEDIA_MAX_HEIGHT)
    } else {
        size(width, height.max(px(40.)))
    }
}

/// Columns of a photo album.
fn album_columns(count: usize) -> usize {
    if matches!(count, 2 | 4) { 2 } else { 3 }
}

impl MessageList {
    pub(super) fn render_media(
        &self,
        message: &Message,
        context: &RowContext,
        cx: &mut Context<Self>,
    ) -> Vec<AnyElement> {
        let of_kind = |kinds: &'static [&'static str]| {
            message.attachments.iter().filter(move |a| kinds.contains(&a.kind.as_str()) && !a.url.is_empty())
        };
        let photos: Vec<&MessageAttachment> = of_kind(&["image", "gif"]).collect();
        let width = MEDIA_WIDTH.min(context.bubble_width);
        let mut elements = Vec::new();
        if let [photo] = photos.as_slice() {
            elements.push(self.render_photo(message, photo, fitted(photo.aspect_ratio, 1., width), context, cx));
        } else if !photos.is_empty() {
            let columns = album_columns(photos.len());
            let side = (width - GAP * (columns - 1) as f32) / columns as f32;
            let tiles = photos.iter().map(|photo| self.render_photo(message, photo, size(side, side), context, cx));
            // The extra pixel keeps rounding from pushing the last tile to the next line.
            elements.push(h_flex().flex_wrap().w(width + px(1.)).gap(GAP).children(tiles).into_any_element());
        }
        elements.extend(of_kind(&["sticker"]).map(|sticker| {
            let size = fitted(sticker.aspect_ratio, 1., px(96.));
            MediaImage::new(sticker.url.clone(), context.fetcher.clone())
                .fit(ObjectFit::Contain)
                .w(size.width)
                .h(size.height)
                .into_any_element()
        }));
        elements
    }

    fn render_photo(
        &self,
        message: &Message,
        photo: &MessageAttachment,
        size: Size<Pixels>,
        context: &RowContext,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let overlay = Overlay::Photo { url: photo.url.clone(), message_id: message.id.clone() };
        div()
            .id(row_id("photo", &photo.id))
            .role(Role::Button)
            .aria_label(quote_label("[Photo]"))
            .relative()
            .w(size.width)
            .h(size.height)
            .rounded(px(16.))
            .bg(context.style.colors.field)
            .child(
                MediaImage::new(photo.url.clone(), context.fetcher.clone())
                    .w(size.width)
                    .h(size.height)
                    .rounded(px(16.)),
            )
            .when(policy::is_sending(message), |this| {
                this.child(
                    h_flex()
                        .absolute()
                        .inset_0()
                        .rounded(px(16.))
                        .justify_center()
                        .bg(black().opacity(0.32))
                        .child(Spinner::new().small().color(white())),
                )
            })
            .on_click(cx.listener(move |this, _, _, cx| this.open_overlay(overlay.clone(), cx)))
            .into_any_element()
    }

    /// Videos, audio, files and link cards, below the text.
    pub(super) fn render_files(
        &self,
        message: &Message,
        context: &RowContext,
        cx: &mut Context<Self>,
    ) -> Vec<AnyElement> {
        let of_kind = |kind: &'static str| message.attachments.iter().filter(move |a| a.kind == kind);
        let mut elements: Vec<_> = of_kind("video").map(|video| self.render_video(video, context, cx)).collect();
        elements.extend(of_kind("audio").chain(of_kind("file")).map(|file| self.render_file(file, context, cx)));
        elements.extend(of_kind("link").filter_map(|link| render_link(link, context)));
        elements
    }

    fn render_video(&self, video: &MessageAttachment, context: &RowContext, cx: &mut Context<Self>) -> AnyElement {
        let size = fitted(video.aspect_ratio, 16. / 9., MEDIA_WIDTH.min(context.bubble_width));
        let preview = video.preview_url.clone().filter(|url| !url.is_empty());
        let badge = black().opacity(0.55);
        div()
            .id(row_id("video", &video.id))
            .role(Role::Button)
            .aria_label(language().pick("Phát video", "Play video"))
            .relative()
            .w(size.width)
            .h(size.height)
            .rounded(px(16.))
            .bg(if preview.is_some() { context.style.colors.field } else { black().opacity(0.84) })
            .children(preview.map(|url| {
                MediaImage::new(url, context.fetcher.clone()).w(size.width).h(size.height).rounded(px(16.))
            }))
            .child(
                h_flex().absolute().inset_0().justify_center().child(
                    h_flex().size(px(46.)).rounded_full().justify_center().bg(badge).child(
                        if self.opening.contains(&video.id) {
                            Spinner::new().small().color(white()).into_any_element()
                        } else {
                            Icon::new(IconName::Play).size(px(20.)).text_color(white()).into_any_element()
                        },
                    ),
                ),
            )
            .children(video.duration_ms.filter(|ms| *ms > 0).map(|ms| {
                small_text(duration_text(ms), 11., white())
                    .absolute()
                    .right(px(8.))
                    .bottom(px(8.))
                    .px(px(6.))
                    .py(px(1.))
                    .rounded(px(6.))
                    .bg(badge)
            }))
            .on_click(self.open_listener(video, cx))
            .into_any_element()
    }

    fn render_file(&self, file: &MessageAttachment, context: &RowContext, cx: &mut Context<Self>) -> AnyElement {
        let colors = context.style.colors;
        let is_audio = file.kind == "audio";
        let title = file.title.clone().filter(|title| !title.is_empty());
        let title = title.map_or_else(
            || if is_audio { quote_label("[Audio]") } else { tr(Key::AttachmentLabel).into() },
            SharedString::from,
        );
        let detail = file
            .duration_ms
            .filter(|ms| *ms > 0)
            .map(duration_text)
            .or_else(|| file.file_size.filter(|bytes| *bytes > 0).map(size_text));
        let icon = if self.opening.contains(&file.id) {
            Spinner::new().xsmall().into_any_element()
        } else if is_audio {
            Icon::new(IconName::Play).size(px(14.)).text_color(colors.text).into_any_element()
        } else {
            glyph(Glyph::FileSend, px(14.)).text_color(colors.text).into_any_element()
        };
        Button::new(row_id("file", &file.id))
            .ghost()
            .h_auto()
            .max_w(MEDIA_WIDTH.min(context.bubble_width))
            .px(px(11.))
            .py(px(7.))
            .rounded(px(12.))
            .bg(colors.field)
            .accessibility_label(title.clone())
            .child(
                h_flex()
                    .min_w_0()
                    .gap(px(8.))
                    .child(div().flex_none().child(icon))
                    .child(small_text(title, 12., colors.text).min_w_0().truncate())
                    .children(detail.map(|detail| small_text(detail, 11., colors.text_muted).flex_none())),
            )
            .on_click(self.open_listener(file, cx))
            .into_any_element()
    }

    fn open_listener(
        &self,
        attachment: &MessageAttachment,
        cx: &mut Context<Self>,
    ) -> impl Fn(&ClickEvent, &mut Window, &mut App) + 'static {
        let attachment = attachment.clone();
        cx.listener(move |this, _, _, cx| this.open_attachment(&attachment, cx))
    }

    /// Plays media in the default player; any other file is saved to Downloads and shown there.
    fn open_attachment(&mut self, attachment: &MessageAttachment, cx: &mut Context<Self>) {
        let attachment = attachment.clone();
        if !policy::is_downloadable(&attachment) || !self.opening.insert(attachment.id.clone()) {
            return;
        }
        let bytes = media_bytes(source_url(&attachment).to_owned().into(), self.session.read(cx).media_fetcher(), cx);
        cx.spawn(async move |this, cx| {
            let id = attachment.id.clone();
            let stored = match bytes.await {
                Ok(data) => cx.background_spawn(async move { files::store(&attachment, &data) }).await,
                Err(error) => Err(error),
            };
            this.update(cx, |this, cx| {
                this.opening.remove(&id);
                match stored {
                    Ok(stored) => files::present(&stored, cx),
                    Err(_) => this.show_notice(
                        language().pick("Không mở được tệp đính kèm", "Couldn’t open the attachment"),
                        cx,
                    ),
                }
                cx.notify();
            })
            .ok();
        })
        .detach();
        cx.notify();
    }

    /// Asks for a file name, or for a folder when the message has several attachments.
    pub(super) fn save_attachments(&mut self, message: &Message, _window: &mut Window, cx: &mut Context<Self>) {
        let attachments: Vec<_> = message.attachments.iter().filter(|a| policy::is_downloadable(a)).cloned().collect();
        let directory = files::downloads_dir().unwrap_or_default();
        let fetcher = self.session.read(cx).media_fetcher();
        let downloads: Vec<_> = attachments
            .iter()
            .map(|a| media_bytes(source_url(a).to_owned().into(), fetcher.clone(), cx))
            .collect();
        let (file, folder) = match attachments.as_slice() {
            [] => return,
            [only] => (Some(cx.prompt_for_new_path(&directory, Some(&files::suggested_name(only)))), None),
            _ => {
                let options =
                    PathPromptOptions { files: false, directories: true, multiple: false, prompt: None };
                (None, Some(cx.prompt_for_paths(options)))
            }
        };
        cx.spawn(async move |this, cx| {
            let file = match file {
                Some(chosen) => chosen.await.ok().and_then(Result::ok).flatten(),
                None => None,
            };
            let folder = match folder {
                Some(chosen) => chosen.await.ok().and_then(Result::ok).flatten().and_then(|paths| paths.into_iter().next()),
                None => None,
            };
            if file.is_none() && folder.is_none() {
                return;
            }
            let mut failed = false;
            for (attachment, data) in attachments.into_iter().zip(downloads) {
                let (file, folder) = (file.clone(), folder.clone());
                let saved = match data.await {
                    Ok(data) => {
                        cx.background_spawn(async move {
                            let path = file.or_else(|| {
                                folder.map(|dir| files::free_path(&dir, &files::suggested_name(&attachment)))
                            });
                            path.map_or(Ok(()), |path| files::save(&path, &data))
                        })
                        .await
                    }
                    Err(error) => Err(error),
                };
                failed |= saved.is_err();
            }
            if failed {
                this.update(cx, |this, cx| {
                    let text = language().pick("Không lưu được tệp đính kèm", "Couldn’t save the attachment");
                    this.show_notice(text, cx);
                })
                .ok();
            }
        })
        .detach();
    }

    pub(super) fn render_poll(
        &self,
        message: &Message,
        poll: &PollContent,
        context: &RowContext,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let colors = context.style.colors;
        let accent = context.style.accent;
        let total: i64 = poll.options.iter().map(|option| option.vote_count).sum();
        let can_vote = context.capabilities.contains(Capabilities::POLLS) && !message.is_optimistic;
        let question = if poll.question.is_empty() { &message.text } else { &poll.question };
        v_flex()
            .w(px(300.).min(context.bubble_width))
            .p(px(10.))
            .gap(px(8.))
            .rounded(px(14.))
            .bg(colors.field)
            .when(message.is_optimistic, |this| this.opacity(0.7))
            .child(
                h_flex()
                    .gap(px(6.))
                    .items_start()
                    .text_size(px(13.))
                    .font_weight(FontWeight::SEMIBOLD)
                    .text_color(colors.text)
                    .child(glyph(Glyph::ChatRoundDots, px(13.)).flex_none().mt(px(3.)))
                    .child(div().min_w_0().child(EmojiText::new(question.clone()))),
            )
            .children(poll.options.iter().map(|option| {
                let share = if total > 0 { option.vote_count as f32 / total as f32 } else { 0. };
                let fill = if option.voted { accent.opacity(0.55) } else { colors.text.opacity(0.25) };
                let row = h_flex()
                    .id(row_id("poll-option", &format!("{}-{}", message.id, option.option_id)))
                    .w_full()
                    .gap(px(8.))
                    .px(px(10.))
                    .py(px(7.))
                    .rounded(px(10.))
                    .bg(if option.voted { accent.opacity(0.16) } else { colors.hover })
                    .child(
                        v_flex()
                            .flex_1()
                            .min_w_0()
                            .gap(px(3.))
                            .child(
                                h_flex()
                                    .gap(px(4.))
                                    .text_size(px(12.5))
                                    .text_color(colors.text)
                                    .when(option.voted, |this| this.font_weight(FontWeight::SEMIBOLD))
                                    .child(div().min_w_0().child(EmojiText::new(option.text.clone())))
                                    .when(option.voted, |this| this.child(small_text("✓", 11., accent))),
                            )
                            .child(
                                div()
                                    .h(px(5.))
                                    .rounded(px(3.))
                                    .bg(colors.text.opacity(0.08))
                                    .child(div().h_full().w(relative(share)).rounded(px(3.)).bg(fill)),
                            ),
                    )
                    .when(option.vote_count > 0, |this| {
                        this.child(small_text(option.vote_count.to_string(), 11., colors.text_muted).flex_none())
                    });
                if !can_vote {
                    return row;
                }
                let (id, option_id) = (message.id.clone(), option.option_id);
                row.role(Role::CheckBox)
                    .aria_label(option.text.clone())
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.session.update(cx, |session, cx| session.vote(id.clone(), option_id, cx));
                    }))
            }))
            .into_any_element()
    }
}

fn quote_label(snippet: &str) -> SharedString {
    super::bubble::quote_text(snippet, language())
}

fn render_link(link: &MessageAttachment, context: &RowContext) -> Option<AnyElement> {
    let host = url_host(&link.url)?.to_owned();
    let colors = context.style.colors;
    let width = MEDIA_WIDTH.min(context.bubble_width);
    let text = |value: &Option<String>| value.clone().filter(|text| !text.is_empty());
    let image = text(&link.preview_url).map(|url| {
        let ratio = link.aspect_ratio.filter(|r| r.is_finite() && *r > 0.).unwrap_or(1.7) as f32;
        let height = (width / ratio).min(px(280.));
        h_flex().w_full().h(height).justify_center().bg(colors.hover).rounded_t(px(14.)).child(
            MediaImage::new(url, context.fetcher.clone())
                .w((height * ratio).min(width))
                .h(height)
                .rounded_t(px(14.)),
        )
    });
    let url = link.url.clone();
    let title = text(&link.title).unwrap_or_else(|| link.url.clone());
    Some(
        v_flex()
            .id(row_id("link", &link.id))
            .role(Role::Link)
            .aria_label(title.clone())
            .cursor_pointer()
            .w(width)
            .rounded(px(14.))
            .bg(colors.field)
            .children(image)
            .child(
                v_flex()
                    .p(px(10.))
                    .gap(px(4.))
                    .child(small_text(host, 11., colors.text_muted).truncate())
                    .child(
                        div()
                            .text_size(px(14.))
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_color(colors.text)
                            .line_clamp(3)
                            .child(EmojiText::new(title)),
                    )
                    .children(text(&link.preview_description).map(|description| {
                        div()
                            .text_size(px(12.))
                            .text_color(colors.text_muted)
                            .line_clamp(3)
                            .child(EmojiText::new(description))
                    })),
            )
            .on_click(move |_, _, cx| cx.open_url(&url))
            .into_any_element(),
    )
}

#[cfg(test)]
mod tests {
    use gpui_kit::{px, size};

    use super::{MEDIA_MAX_HEIGHT, album_columns, fitted};

    #[test]
    fn media_keeps_its_ratio_inside_the_limits() {
        assert_eq!(fitted(Some(2.), 1., px(280.)), size(px(280.), px(140.)));
        assert_eq!(fitted(Some(0.5), 1., px(280.)), size(px(190.), MEDIA_MAX_HEIGHT));
        for bad in [None, Some(0.), Some(f64::NAN)] {
            assert_eq!(fitted(bad, 1., px(100.)), size(px(100.), px(100.)));
        }
    }

    #[test]
    fn albums_avoid_a_lone_last_tile() {
        assert_eq!([2, 3, 4, 5, 6, 9].map(album_columns), [2, 3, 2, 3, 3, 3]);
    }
}
