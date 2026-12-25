//! Images pasted into the composer, queued per thread and sent before the text.

use gpui_kit::*;
use messenger_core::api::messenger::{FileSource, SendFile};
use messenger_core::model::*;

use super::composer::{Delivery, Outgoing, reload_uncertain, send_text, take_reply, trimmed};
use super::conversation::load_latest;
use super::files::{MAX_IMAGE_SIZE, add_pending, media_delivery, media_url, remove_pending};
use super::*;
use crate::Session;

/// Copies the open thread's queue to the composer.
pub(super) fn show(s: &mut Session) {
    let queue = s.selected_thread_id.as_ref().and_then(|id| live(s).pasted.get(id));
    s.pasted_images = queue.cloned().unwrap_or_default();
}

pub(crate) fn add_pasted_images(s: &mut Session, images: Vec<PastedChatImage>, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    if images.is_empty() || s.editing.is_some() || live(s).pasted_sends.contains_key(&thread_id) {
        return;
    }
    let count = images.len();
    let accepted: Vec<_> = images.into_iter().filter(|image| image.data.len() <= MAX_IMAGE_SIZE).collect();
    if accepted.len() < count {
        s.send_error = Some(text("Ảnh vượt quá giới hạn 50 MB.", "An image exceeds the 50 MB limit."));
    }
    live_mut(s).pasted.entry(thread_id).or_default().extend(accepted);
    show(s);
    cx.notify();
}

pub(crate) fn remove_pasted_image(s: &mut Session, id: uuid::Uuid, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    if live(s).pasted_sends.contains_key(&thread_id) {
        return;
    }
    if let Some(queue) = live_mut(s).pasted.get_mut(&thread_id) {
        queue.retain(|image| image.id != id);
    }
    show(s);
    cx.notify();
}

/// Settles the image of an uncertain send: it is done, or can be sent again as a new message.
pub(super) fn resolve(s: &mut Session, request_id: &str, delivered: bool) {
    let is_match = |image: &PastedChatImage| {
        image.state == PastedImageState::Uncertain && image.request_id.to_string() == request_id
    };
    for queue in live_mut(s).pasted.values_mut() {
        if delivered {
            queue.retain(|image| !is_match(image));
        } else if let Some(image) = queue.iter_mut().find(|image| is_match(image)) {
            image.state = PastedImageState::Ready;
            image.request_id = uuid::Uuid::new_v4();
        }
    }
    show(s);
}

/// Sends the queued images in order, then the draft. A failure puts the rest back.
pub(super) fn send(s: &mut Session, thread_id: ThreadId, cx: &mut Context<Session>) {
    cx.notify();
    let staging = state(s).process.staging_dir();
    let is_busy =
        live(s).pasted_sends.contains_key(&thread_id) || s.is_sending_file || live(s).is_sending_pick;
    let (Ok(staging), Some(_), false) = (staging, &state(s).client, is_busy) else {
        s.send_error = Some(text("Không thể gửi ảnh lúc này.", "Cannot send images right now."));
        return;
    };
    if s.pasted_images.iter().any(|image| image.state == PastedImageState::Uncertain) {
        s.send_error = Some(check_first());
        return;
    }
    s.send_error = None;
    let images = live_mut(s).pasted.remove(&thread_id).unwrap_or_default();
    show(s);
    let (body, mentions) = trimmed(&s.draft, &s.draft_mentions);
    let reply = if body.is_empty() { None } else { take_reply(s) };
    if !body.is_empty() {
        drafts::replace(s, &thread_id, String::new(), Vec::new(), cx);
    }
    for image in &images {
        let url = media_url(&image.id.to_string());
        crate::media::seed(&url, image.data.clone());
        let attachment = MessageAttachment {
            id: image.id.to_string(),
            kind: "image".into(),
            url,
            title: Some(image.filename.clone()),
            mime_type: Some(image.mime_type.clone()),
            ..Default::default()
        };
        add_pending(s, &thread_id, &local_id(image), attachment);
    }

    let thread = thread_id.clone();
    let task = spawn_job(s, cx, async move |job, cx| {
        let outgoing = Outgoing { thread_id: thread_id.clone(), body, mentions, reply };
        for (index, image) in images.iter().enumerate() {
            let message = SendFile {
                client_request_id: image.request_id.to_string(),
                thread_id: thread_id.clone(),
                source: FileSource::Data(image.data.clone()),
                filename: image.filename.clone(),
                mime_type: image.mime_type.clone(),
            };
            let staging = staging.clone();
            let result = job.call(cx, move |api| async move { api.send_file(message, staging).await }).await;
            let delivery = media_delivery(&job, &image.request_id.to_string(), result, cx).await;
            if matches!(delivery, Delivery::Sent(_)) {
                job.apply(cx, |s, _| remove_pending(s, &thread_id, &local_id(image)));
                load_latest(&job, &thread_id, cx).await.ok();
                continue;
            }
            let is_uncertain = delivery == Delivery::Uncertain;
            job.apply(cx, |s, cx| give_back(s, &images[index..], outgoing, is_uncertain, cx));
            if is_uncertain {
                reload_uncertain(&job, cx).await;
            }
            return;
        }
        job.apply(cx, |s, cx| {
            live_mut(s).pasted_sends.remove(&thread_id);
            if !outgoing.body.is_empty() {
                send_text(s, outgoing, cx);
            }
        });
    });
    if let Some(task) = task {
        live_mut(s).pasted_sends.insert(thread, task);
    }
}

fn local_id(image: &PastedChatImage) -> String {
    format!("opt_paste_{}", image.id)
}

fn check_first() -> String {
    text(
        "Kiểm tra hội thoại trước khi gửi lại ảnh chưa xác nhận.",
        "Check the conversation before retrying an unconfirmed image.",
    )
}

/// Returns unsent images and text to the composer. `images` starts with the one that failed.
fn give_back(
    s: &mut Session,
    images: &[PastedChatImage],
    outgoing: Outgoing,
    is_uncertain: bool,
    cx: &mut Context<Session>,
) {
    let thread_id = outgoing.thread_id;
    for image in images {
        remove_pending(s, &thread_id, &local_id(image));
    }
    let mut queue = images.to_vec();
    if is_uncertain {
        queue[0].state = PastedImageState::Uncertain;
        s.send_error = Some(check_first());
    } else {
        queue[0].request_id = uuid::Uuid::new_v4();
        s.send_error = Some(text("Gửi ảnh thất bại. Bạn có thể thử lại.", "Image send failed. You can retry."));
    }
    let live = live_mut(s);
    live.pasted_sends.remove(&thread_id);
    live.pasted.entry(thread_id.clone()).or_default().splice(0..0, queue);
    show(s);
    // Unless the user has started something new.
    if !outgoing.body.is_empty() && drafts::is_empty(s, &thread_id) {
        drafts::replace(s, &thread_id, outgoing.body, outgoing.mentions, cx);
    }
}
