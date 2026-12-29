//! Drafts, typing indicators, text and file sends, and sends with an unknown result.
use std::path::{Path, PathBuf};
use std::time::Duration;

use gpui_kit::*;
use messenger_core::api::instagram::{InstagramAction, InstagramMedia, InstagramSend, MAX_MEDIA_SIZE};
use messenger_core::model::*;
use uuid::Uuid;

use super::conversation::load_messages;
use super::inbox::{refresh_inbox, refresh_outbox, remove_unsent};
use super::session::reload;
use super::{accepted_thread, api, is_new, is_request, live_mut, pasted, uncertain_text};
use crate::Session;
use crate::remote::{self, has_uncertain_send, is_open, restore_draft, sleep, take_draft, text};

pub(crate) fn set_draft(s: &mut Session, value: String, mentions: Vec<MessageMention>, cx: &mut Context<Session>) {
    s.draft = value;
    s.draft_mentions = mentions;
    cx.notify();
    if s.draft.trim().is_empty() || s.editing.is_some() {
        stop_typing(s, cx);
        return;
    }
    let Some(id) = accepted_thread(s) else { return };
    let task = remote::spawn(s, cx, async move |job, cx| {
        sleep(cx, Duration::from_millis(350)).await;
        job.apply_in(&id, cx, |s, _| live_mut(s).typing_thread = Some(id.clone()))?;
        let thread = id.clone();
        job.call(cx, |client| async move { api(client).send_typing(&thread, true).await.ok() }).await;
        sleep(cx, Duration::from_secs(4)).await;
        job.apply(cx, |s, cx| stop_typing(s, cx))
    });
    live_mut(s).typing = task;
}

/// Tells the other side that the user is no longer typing, if it was told before.
pub(super) fn stop_typing(s: &mut Session, cx: &mut Context<Session>) {
    let live = live_mut(s);
    live.typing = None;
    if let Some(id) = live.typing_thread.take() {
        remote::run(s, cx, async move |job, cx| {
            job.call(cx, |client| async move { api(client).send_typing(&id, false).await.ok() }).await
        });
    }
}

pub(crate) fn send(s: &mut Session, cx: &mut Context<Session>) {
    let Some(id) = s.selected_thread_id.clone() else { return };
    if s.editing.is_none() && !s.pasted_images.is_empty() {
        return pasted::send(s, cx);
    }
    if s.draft.trim().is_empty() {
        return;
    }
    cx.notify();
    if let Some(message) = s.editing.clone() {
        return edit(s, id, message, cx);
    }
    if has_uncertain_send(s, &id) {
        s.send_error = Some(uncertain_text());
        return;
    }
    if is_request(s, &id) {
        s.send_error = Some(text(
            "Hãy chấp nhận tin nhắn đang chờ trước khi trả lời.",
            "Accept the message request before replying.",
        ));
        return;
    }
    stop_typing(s, cx);
    let (raw_body, mentions) = take_draft(s, cx);
    let body = trim_trailing_empty_lines(&raw_body);
    let reply_to = s.replying_to.take().map(|message| message.id);
    s.send_error = None;
    send_text(s, id, body, mentions, reply_to, cx);
}

pub(super) fn send_text(
    s: &mut Session,
    id: ThreadId,
    body: String,
    mentions: Vec<MessageMention>,
    reply_to: Option<MessageId>,
    cx: &mut Context<Session>,
) {
    let message = InstagramSend { request_id: request_id(), body, reply_to, mentions, ..Default::default() };
    remote::run(s, cx, async move |job, cx| {
        let thread = id.clone();
        let result = job.call(cx, |client| async move { api(client).send(&thread, &message).await }).await;
        let Some(sent) = result.ok().filter(|result| result.state == "sent") else {
            job.apply(cx, |s, _| s.send_error = Some(uncertain_text()))?;
            return refresh_outbox(job, cx).await;
        };
        job.apply(cx, |s, cx| {
            s.send_revision += 1;
            if is_new(&id) {
                follow_new_thread(s, &id, sent.thread_id, cx);
            }
        })?;
        reload(job, cx, &id).await
    });
}

/// The first message created the real thread: replace the local one with it.
fn follow_new_thread(s: &mut Session, local: &str, real: Option<ThreadId>, cx: &mut Context<Session>) {
    let was_open = is_open(s, local);
    let title = s.threads.iter().find(|thread| thread.id == local).cloned();
    remove_unsent(s, local);
    if !was_open {
        return;
    }
    match real {
        Some(real) => {
            if let Some(thread) = title
                && !s.threads.iter().any(|existing| existing.id == real)
            {
                s.threads.insert(0, Conversation { id: real.clone(), ..thread });
            }
            super::select_thread(s, real, cx);
        }
        None => super::close_if_open(s, local, cx),
    }
}

fn edit(s: &mut Session, id: ThreadId, message: Message, cx: &mut Context<Session>) {
    let body = trim_trailing_empty_lines(&s.draft);
    remote::cancel_compose_context(s, cx);
    s.send_error = None;
    if body == message.text {
        return;
    }
    remote::run(s, cx, async move |job, cx| {
        let thread = id.clone();
        let result = job
            .call(cx, |client| async move {
                api(client).message_action(&thread, &message.id, InstagramAction::Edit(&body)).await
            })
            .await;
        if let Err(error) = result {
            return job.apply_in(&id, cx, |s, _| s.send_error = Some(error.to_string()));
        }
        reload(job, cx, &id).await
    });
}

pub(crate) fn send_quick_reaction(s: &mut Session, cx: &mut Context<Session>) {
    let Some(id) = accepted_thread(s) else { return };
    if has_uncertain_send(s, &id) {
        s.send_error = Some(uncertain_text());
        return cx.notify();
    }
    let reply_to = s.replying_to.take().map(|message| message.id);
    s.send_error = None;
    cx.notify();
    send_text(s, id, "❤️".into(), Vec::new(), reply_to, cx);
}

/// Idempotency key of one send.
pub(super) fn request_id() -> String {
    Uuid::new_v4().to_string()
}

// ---------------------------------------------------------------------------------------------
// Files

/// MIME type of the photos, videos and sounds Instagram accepts.
fn media_type(path: &Path) -> Option<&'static str> {
    let extension = path.extension()?.to_str()?.to_ascii_lowercase();
    Some(match extension.as_str() {
        "jpg" | "jpeg" | "jfif" => "image/jpeg",
        "png" => "image/png",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "bmp" => "image/bmp",
        "heic" => "image/heic",
        "heif" => "image/heif",
        "avif" => "image/avif",
        "tif" | "tiff" => "image/tiff",
        "mp4" | "m4v" => "video/mp4",
        "mov" | "qt" => "video/quicktime",
        "webm" => "video/webm",
        "mkv" => "video/x-matroska",
        "avi" => "video/x-msvideo",
        "3gp" => "video/3gpp",
        "mp3" => "audio/mpeg",
        "m4a" => "audio/mp4",
        "aac" => "audio/aac",
        "wav" => "audio/wav",
        "ogg" | "oga" | "opus" => "audio/ogg",
        "flac" => "audio/flac",
        _ => return None,
    })
}

fn read_media(path: &Path, reply_to: Option<MessageId>) -> Option<InstagramMedia> {
    let mime_type = media_type(path)?;
    let size = std::fs::metadata(path).ok().filter(|file| file.is_file())?.len();
    if size == 0 || size > MAX_MEDIA_SIZE as u64 {
        return None;
    }
    Some(InstagramMedia {
        request_id: request_id(),
        filename: path.file_name()?.to_string_lossy().into_owned(),
        mime_type: mime_type.into(),
        data: std::fs::read(path).ok()?.into(),
        reply_to,
    })
}

fn file_error() -> String {
    text(
        "Chọn tệp ảnh, video hoặc âm thanh tối đa 20 MB trong một đoạn chat đã có.",
        "Choose an image, video or audio file up to 20 MB in an existing chat.",
    )
}

/// Sends files one after another and stops at the first one that fails.
pub(crate) fn send_files(s: &mut Session, paths: Vec<PathBuf>, cx: &mut Context<Session>) {
    if paths.is_empty() || s.is_sending_file {
        return;
    }
    cx.notify();
    let Some(id) = accepted_thread(s) else {
        s.send_error = Some(file_error());
        return;
    };
    s.send_error = None;
    s.is_sending_file = true;
    let mut reply_to = s.replying_to.as_ref().map(|message| message.id.clone());
    remote::run(s, cx, async move |job, cx| {
        let mut error = None;
        for path in paths {
            let reply = reply_to.clone();
            let Some(media) = blocking::unblock(move || read_media(&path, reply)).await else {
                error = Some(file_error());
                break;
            };
            let thread = id.clone();
            let state = job.call(cx, |client| async move { api(client).send_media(&thread, media).await }).await;
            match state.as_deref() {
                Ok("sent") => {}
                Ok("upload_failed") => {
                    error = Some(text(
                        "Tải tệp lên không thành công. Bạn có thể thử lại.",
                        "Media upload failed. You can retry.",
                    ));
                    break;
                }
                _ => {
                    error = Some(uncertain_text());
                    break;
                }
            }
            let used = reply_to.take();
            job.apply(cx, |s, _| {
                s.send_revision += 1;
                if used.is_some() && is_open(s, &id) {
                    s.replying_to.take_if(|message| Some(&message.id) == used.as_ref());
                }
            })?;
            load_messages(job, cx, &id, true).await?;
        }
        job.apply(cx, |s, _| {
            s.is_sending_file = false;
            s.send_error = error;
        })?;
        refresh_outbox(job, cx).await?;
        refresh_inbox(job, cx).await
    });
}

// ---------------------------------------------------------------------------------------------
// Uncertain sends

pub(crate) fn resolve_uncertain(s: &mut Session, request_id: String, delivered: bool, cx: &mut Context<Session>) {
    let Some(item) = s.uncertain_sends.iter().find(|item| item.client_request_id == request_id).cloned() else {
        return;
    };
    s.send_error = None;
    cx.notify();
    remote::run(s, cx, async move |job, cx| {
        let id = item.client_request_id.clone();
        let result = job.call(cx, move |client| async move { api(client).resolve_send(&id, delivered).await }).await;
        job.apply(cx, |s, cx| {
            if let Err(error) = &result {
                s.send_error = Some(error.to_string());
                return;
            }
            settle(s, &item, delivered, cx);
        })?;
        result.ok()?;
        refresh_inbox(job, cx).await
    });
}

fn settle(s: &mut Session, item: &UncertainSend, delivered: bool, cx: &mut Context<Session>) {
    s.uncertain_sends.retain(|send| send.client_request_id != item.client_request_id);
    // The backend stores these words instead of a text for sends without one.
    let is_media = item.body == "Media";
    if is_media {
        let images = remote::pasted_images(s, &item.thread_id);
        images.retain(|image| image.request_id.to_string() != item.client_request_id);
    }
    if delivered && is_new(&item.thread_id) {
        super::close_if_open(s, &item.thread_id, cx);
        remove_unsent(s, &item.thread_id);
    } else if !delivered && !is_media && item.body != "Sticker" {
        restore_draft(s, &item.thread_id, (item.body.clone(), Vec::new()), cx);
    }
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;

    #[test]
    fn only_media_within_the_limit_is_read() {
        let dir = std::env::temp_dir().join(format!("mn-media-{}", Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = |name: &str, bytes: &[u8]| {
            let path = dir.join(name);
            std::fs::write(&path, bytes).unwrap();
            read_media(&path, None)
        };
        let media = file("Ảnh.JPG", b"x").unwrap();
        assert_eq!((media.mime_type.as_str(), media.filename.as_str()), ("image/jpeg", "Ảnh.JPG"));
        assert!(file("empty.png", b"").is_none());
        assert!(file("tool.exe", b"x").is_none());
        assert!(file("big.mp4", &vec![0; MAX_MEDIA_SIZE + 1]).is_none());
        assert!(read_media(&dir, None).is_none());
        std::fs::remove_dir_all(dir).unwrap();
    }
}
