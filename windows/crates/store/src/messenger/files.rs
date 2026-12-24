//! File sends, one at a time, and what all media sends share.

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use gpui_kit::*;
use messenger_core::api::messenger::{FileSource, SendFile, SendResult};
use messenger_core::model::*;
use messenger_core::transport::BackendError;

use super::composer::{Delivery, reload_uncertain};
use super::conversation::{edit_messages, is_local, load_latest};
use super::*;
use crate::Session;

/// Larger images are sent without a preview.
pub(super) const MAX_IMAGE_SIZE: usize = 50 * 1024 * 1024;

pub(super) struct PendingFile {
    thread_id: ThreadId,
    path: PathBuf,
}

pub(crate) fn send_files(s: &mut Session, paths: Vec<PathBuf>, cx: &mut Context<Session>) {
    if state(s).client.is_none() {
        s.send_error = Some(not_connected());
    } else if let Some(thread_id) = s.selected_thread_id.clone() {
        let files = paths.into_iter().map(|path| PendingFile { thread_id: thread_id.clone(), path });
        live_mut(s).files.extend(files);
        s.send_error = None;
        send_next(s, cx);
    } else {
        s.send_error =
            Some(text("Hãy mở một đoạn chat trước khi gửi tệp.", "Open a conversation before sending a file."));
    }
    cx.notify();
}

/// Starts the next queued file. Its task ends by starting the one after it.
fn send_next(s: &mut Session, cx: &mut Context<Session>) {
    if s.is_sending_file {
        return;
    }
    let Some(file) = live_mut(s).files.pop_front() else { return };
    let staging = state(s).process.staging_dir();
    let task = spawn_job(s, cx, async move |job, cx| {
        let result = match staging {
            Ok(staging) => send_file(&job, &file, staging, cx).await,
            Err(error) => Err(error.to_string()),
        };
        if result.is_ok() {
            load_latest(&job, &file.thread_id, cx).await.ok();
        }
        job.apply(cx, |s, cx| {
            s.is_sending_file = false;
            if let Err(error) = result {
                s.send_error = Some(error);
            }
            send_next(s, cx);
        });
    });
    s.is_sending_file = task.is_some();
    live_mut(s).file_send = task;
}

async fn send_file(job: &Job, file: &PendingFile, staging: PathBuf, cx: &mut AsyncApp) -> Result<(), String> {
    let request_id = uuid::Uuid::new_v4().to_string();
    let mime_type = mime_type(&file.path);
    let filename = file.path.file_name().unwrap_or_default().to_string_lossy().into_owned();
    let is_image = mime_type.starts_with("image/");
    let preview = if is_image { read_preview(&file.path, cx).await } else { None };
    let url = if is_image { media_url(&request_id) } else { file.path.display().to_string() };
    if let Some(preview) = &preview {
        crate::media::seed(&url, preview.clone());
    }
    let attachment = MessageAttachment {
        id: request_id.clone(),
        kind: if is_image { "image" } else { "file" }.into(),
        url,
        title: Some(filename.clone()),
        mime_type: Some(mime_type.into()),
        ..Default::default()
    };
    let local_id = format!("opt_media_{request_id}");
    job.apply_in(&file.thread_id, cx, |s, _| add_pending(s, &file.thread_id, &local_id, attachment));

    let message = SendFile {
        client_request_id: request_id.clone(),
        thread_id: file.thread_id.clone(),
        source: FileSource::Path(file.path.clone()),
        filename,
        mime_type: mime_type.into(),
    };
    let result = job.call(cx, move |api| async move { api.send_file(message, staging).await }).await;
    let sent_id = result.as_ref().ok().and_then(|result| result.attachment_id.clone());
    let delivery = media_delivery(job, &request_id, result, cx).await;
    job.apply(cx, |s, _| remove_pending(s, &file.thread_id, &local_id));
    if let (Delivery::Sent(_), Some(preview), Some(id)) = (&delivery, preview, sent_id) {
        // The sent message shows without downloading the image again.
        let is_plain = |byte: u8| byte.is_ascii_alphanumeric() || b"-._~".contains(&byte);
        if !id.is_empty() && id.bytes().all(is_plain) {
            crate::media::seed(&media_url(&id), preview);
        }
    }
    report(job, delivery, cx).await
}

async fn read_preview(path: &Path, cx: &mut AsyncApp) -> Option<Arc<[u8]>> {
    let path = path.to_owned();
    cx.background_spawn(async move {
        let size = std::fs::metadata(&path).ok()?.len();
        (size <= MAX_IMAGE_SIZE as u64).then(|| std::fs::read(&path).ok()).flatten().map(Arc::from)
    })
    .await
}

pub(super) fn mime_type(path: &Path) -> &'static str {
    let extension = path.extension().unwrap_or_default().to_string_lossy().to_lowercase();
    match extension.as_str() {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "pdf" => "application/pdf",
        _ => "application/octet-stream",
    }
}

pub(super) fn media_url(id: &str) -> String {
    format!("messengernative-media://media/{id}")
}

/// Adds a message that shows `attachment` until the send is settled.
pub(super) fn add_pending(s: &mut Session, thread_id: &str, local_id: &str, attachment: MessageAttachment) {
    s.messages.entry(thread_id.to_owned()).or_default();
    edit_messages(s, thread_id, |list| {
        // The reconciler matches echoes by text, which is empty for every media message, so it
        // must know how many of the newest rows look the same already.
        let newest = list.iter().filter(|message| !is_local(message)).rev().take(10);
        let baseline = newest.filter(|message| message.is_outgoing && message.text.trim().is_empty()).count();
        let pending = list.iter().filter(|message| message.is_optimistic && message.text.is_empty()).count();
        let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_millis();
        list.push(Message {
            id: local_id.to_owned(),
            sender_name: "You".into(),
            is_outgoing: true,
            timestamp_ms: i64::try_from(now).ok(),
            attachments: vec![attachment],
            delivery_status: Some("sending".into()),
            is_optimistic: true,
            optimistic_baseline_count: Some(baseline + pending),
            ..Default::default()
        });
    });
    s.send_revision += 1;
}

pub(super) fn remove_pending(s: &mut Session, thread_id: &str, local_id: &str) {
    edit_messages(s, thread_id, |list| list.retain(|message| message.id != local_id));
}

/// Settles a media send, asking the backend's outbox when the answer was lost.
pub(super) async fn media_delivery(
    job: &Job,
    request_id: &str,
    result: Result<SendResult, BackendError>,
    cx: &mut AsyncApp,
) -> Delivery {
    let error = match result {
        Ok(result) if result.client_request_id == request_id && result.state == "sent" => {
            return Delivery::Sent(result.message_id.unwrap_or_default());
        }
        Ok(result) if result.client_request_id == request_id && result.state == "failed" => {
            return Delivery::Failed(None);
        }
        Ok(_) => None,
        Err(error) => Some(error),
    };
    let id = request_id.to_owned();
    let known = job.call(cx, move |api| async move { api.outbox_state(&id).await }).await;
    match (known.as_deref(), error) {
        (Ok("sent"), _) => Delivery::Sent(String::new()),
        (Ok("failed"), error) => Delivery::Failed(error),
        (_, Some(error)) if !error.is_ambiguous() => Delivery::Failed(Some(error)),
        _ => Delivery::Uncertain,
    }
}

/// Text to show for a media send that did not work out.
pub(super) async fn report(job: &Job, delivery: Delivery, cx: &mut AsyncApp) -> Result<(), String> {
    match delivery {
        Delivery::Sent(_) => Ok(()),
        Delivery::Failed(Some(error)) => Err(error.to_string()),
        Delivery::Failed(None) => Err(text("Gửi thất bại. Bạn có thể thử lại.", "Sending failed. You can retry.")),
        Delivery::Uncertain => {
            reload_uncertain(job, cx).await;
            Err(BackendError::FileSendUncertain.to_string())
        }
    }
}
