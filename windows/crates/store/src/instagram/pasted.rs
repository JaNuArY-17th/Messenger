//! Images pasted into the composer, with previews in the conversation while they are sent.
use std::time::{SystemTime, UNIX_EPOCH};

use gpui_kit::*;
use messenger_core::api::instagram::{InstagramMedia, MAX_MEDIA_SIZE};
use messenger_core::model::*;
use uuid::Uuid;

use super::composer::send_text;
use super::inbox::{refresh_inbox, refresh_outbox};
use super::{accepted_thread, api, live, live_mut};
use crate::remote::{self, has_uncertain_send, is_open, set_messages, take_draft, text};
use crate::{Session, media};

pub(crate) fn add_pasted_images(s: &mut Session, images: Vec<PastedChatImage>, cx: &mut Context<Session>) {
    cx.notify();
    let thread = accepted_thread(s).filter(|_| s.editing.is_none());
    if thread.is_none() || live(s).pasting_thread == thread {
        s.send_error = Some(text(
            "Chọn một đoạn chat đã có trước khi đính kèm ảnh.",
            "Choose an existing chat before attaching images.",
        ));
        return;
    }
    let count = images.len();
    let is_valid = |image: &PastedChatImage| {
        (1..=MAX_MEDIA_SIZE).contains(&image.data.len()) && image.mime_type.starts_with("image/")
    };
    let before = s.pasted_images.len();
    s.pasted_images.extend(images.into_iter().filter(is_valid));
    s.send_error = (s.pasted_images.len() - before != count)
        .then(|| text("Mỗi ảnh tối đa 20 MB.", "Images must be at most 20 MB."));
}

pub(crate) fn remove_pasted_image(s: &mut Session, id: Uuid, cx: &mut Context<Session>) {
    if live(s).pasting_thread != s.selected_thread_id {
        s.pasted_images.retain(|image| image.id != id);
        cx.notify();
    }
}

fn preview_id(image: &PastedChatImage) -> MessageId {
    format!("opt_paste_{}", image.id)
}

fn preview(image: &PastedChatImage, timestamp_ms: i64) -> Message {
    let url = format!("messengernative-media://media/{}", image.id);
    media::seed(&url, image.data.clone());
    Message {
        id: preview_id(image),
        sender_name: "You".into(),
        is_outgoing: true,
        timestamp_ms: Some(timestamp_ms),
        attachments: vec![MessageAttachment {
            id: image.id.to_string(),
            kind: "image".into(),
            url,
            title: Some(image.filename.clone()),
            mime_type: Some(image.mime_type.clone()),
            ..Default::default()
        }],
        delivery_status: Some("sending".into()),
        is_optimistic: true,
        ..Default::default()
    }
}

fn remove_preview(s: &mut Session, thread_id: &str, id: &str) {
    let messages = s.messages.get(thread_id).into_iter().flatten().filter(|m| m.id != id).cloned().collect();
    set_messages(s, thread_id, messages);
}

/// Puts unsent images back into the composer. The first one is the one that failed.
fn put_back(s: &mut Session, thread_id: &str, images: &[PastedChatImage], first: PastedImageState) {
    let restored = images.iter().cloned().enumerate().map(|(index, mut image)| {
        image.state = if index == 0 { first } else { PastedImageState::Ready };
        if index == 0 && first == PastedImageState::Ready {
            image.request_id = Uuid::new_v4();
        }
        image
    });
    let restored: Vec<_> = restored.collect();
    remote::pasted_images(s, thread_id).extend(restored);
}

/// Sends the images in order, then the text that was typed with them.
pub(super) fn send(s: &mut Session, cx: &mut Context<Session>) {
    let Some(id) = accepted_thread(s).filter(|_| live(s).pasting_thread.is_none()) else { return };
    if has_uncertain_send(s, &id) || s.pasted_images.iter().any(|image| image.state != PastedImageState::Ready) {
        s.send_error = Some(check_text());
        return cx.notify();
    }
    super::composer::stop_typing(s, cx);
    live_mut(s).pasting_thread = Some(id.clone());
    s.send_error = None;
    s.send_revision += 1;
    let images = std::mem::take(&mut s.pasted_images);
    let caption = (!s.draft.trim().is_empty()).then(|| take_draft(s, cx));
    let mut reply_to = s.replying_to.take().map(|message| message.id);
    let now = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |time| time.as_millis() as i64);
    let mut messages = s.active_messages().to_vec();
    messages.extend(images.iter().zip(now..).map(|(image, at)| preview(image, at)));
    set_messages(s, &id, messages);
    cx.notify();

    remote::run(s, cx, async move |job, cx| {
        for (index, image) in images.iter().enumerate() {
            let media = InstagramMedia {
                request_id: image.request_id.to_string(),
                filename: image.filename.clone(),
                mime_type: image.mime_type.clone(),
                data: image.data.clone(),
                reply_to: reply_to.take(),
            };
            let thread = id.clone();
            let state = job.call(cx, |client| async move { api(client).send_media(&thread, media).await }).await;
            job.apply(cx, |s, _| remove_preview(s, &id, &preview_id(image)))?;
            if state.as_deref() == Ok("sent") {
                continue;
            }
            let failed_upload = state.as_deref() == Ok("upload_failed");
            job.apply(cx, |s, cx| {
                for unsent in &images[index + 1..] {
                    remove_preview(s, &id, &preview_id(unsent));
                }
                let state = if failed_upload { PastedImageState::Ready } else { PastedImageState::Uncertain };
                put_back(s, &id, &images[index..], state);
                if let Some(caption) = caption {
                    remote::restore_draft(s, &id, caption, cx);
                }
                live_mut(s).pasting_thread = None;
                s.send_error = Some(if failed_upload {
                    text("Tải ảnh lên không thành công. Bạn có thể thử lại.", "Image upload failed. You can retry.")
                } else {
                    check_text()
                });
            })?;
            return refresh_outbox(job, cx).await;
        }
        super::conversation::load_messages(job, cx, &id, true).await?;
        job.apply(cx, |s, cx| {
            live_mut(s).pasting_thread = None;
            if let Some((body, mentions)) = caption {
                send_text(s, id.clone(), body, mentions, None, cx);
            } else if is_open(s, &id) {
                s.send_revision += 1;
            }
        })?;
        refresh_inbox(job, cx).await
    });
}

fn check_text() -> String {
    text(
        "Hãy kiểm tra cuộc trò chuyện trước khi gửi lại ảnh này.",
        "Check the conversation before retrying this image.",
    )
}
