//! WhatsApp provider. Shared machinery is in [`crate::remote`].
mod conversation;
pub(crate) mod session;

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

use base64::Engine as _;
use gpui_kit::*;
use messenger_core::api::BackendClient;
use messenger_core::api::whatsapp::{WhatsAppApi, WhatsAppLabel, WhatsAppSendRequest};
use messenger_core::l10n::language;
use messenger_core::model::*;

use crate::driver::Driver;
use crate::remote::{self, Core, text};
use crate::{ForwardOutcome, GroupAction, MediaPick, RestoreRequest, Session, ThreadAction};

pub(crate) use crate::remote::cancel_compose_context;
pub(crate) use conversation::{
    create_poll, load_older, load_participants, react, retry_load, select_thread, send, set_draft,
    set_visible_message, shared_page, start_edit, start_reply, unsend, vote,
};
pub(crate) use session::{
    cancel_sign_in, force_sync, refresh_inbox, set_search, set_unread_only, sign_in, sign_out, start, stop,
    switch_folder, thread_action,
};

pub(crate) struct State {
    pub(crate) core: Core,
    live: Live,
}

impl Default for State {
    fn default() -> Self {
        Self { core: Core::new(ProviderId::WhatsApp), live: Live::default() }
    }
}

impl State {
    pub(crate) fn is_group(&self, thread_id: &str) -> bool {
        self.core.live.group_ids.contains(thread_id)
    }
}

const MAX_MEDIA_BYTES: u64 = 18 * 1024 * 1024;

/// Dropped when the account changes.
#[derive(Default)]
struct Live {
    revision: i64,
    inbox_filter: Option<&'static str>,
    labels: Vec<WhatsAppLabel>,
    selected_label_id: Option<String>,
    self_ids: Vec<String>,
    next_cursor: Option<String>,
    before_cursors: HashMap<ThreadId, (String, i64)>,
    exhausted: HashSet<ThreadId>,
    reads_running: HashSet<ThreadId>,
    qr_poll: Option<Task<()>>,
    typing: Option<Task<()>>,
    typing_thread: Option<ThreadId>,
    typing_sent: bool,
    inbox_requests: u64,
    is_syncing_history: bool,
}

pub(super) fn same_whatsapp_id(a: &str, b: &str) -> bool {
    let a = a.trim();
    let b = b.trim();
    if a.is_empty() || b.is_empty() {
        return false;
    }
    if a == b {
        return true;
    }
    fn bare(id: &str) -> &str {
        let Some((user, _)) = id.split_once('@') else {
            return id;
        };
        user.split_once(':').map_or(user, |(base, _)| base)
    }
    match (a.split_once('@'), b.split_once('@')) {
        (Some((_, server_a)), Some((_, server_b))) if server_a == server_b => bare(a) == bare(b),
        _ => false,
    }
}

pub(super) fn recompute_unread_total(s: &mut Session) {
    s.unread_total = s.threads.iter().filter(|t| t.unread_count > 0).map(|t| t.unread_count as usize).sum();
}

fn live(s: &Session) -> &Live {
    match &s.driver {
        Driver::WhatsApp(state) => &state.live,
        _ => unreachable!("a WhatsApp session always has the WhatsApp driver"),
    }
}

fn live_mut(s: &mut Session) -> &mut Live {
    match &mut s.driver {
        Driver::WhatsApp(state) => &mut state.live,
        _ => unreachable!("a WhatsApp session always has the WhatsApp driver"),
    }
}

fn api(client: BackendClient) -> WhatsAppApi {
    WhatsAppApi::new(client)
}

fn unsupported_text() -> String {
    text("WhatsApp không hỗ trợ thao tác này.", "This action is unavailable for WhatsApp.")
}

pub(crate) fn load_more_threads(s: &mut Session, cx: &mut Context<Session>) {
    if s.is_loading_more_threads || !s.has_more_threads {
        return;
    }
    let Some(cursor) = live(s).next_cursor.clone().filter(|c| !c.is_empty()) else {
        s.has_more_threads = false;
        return;
    };
    let filter = live(s).inbox_filter;
    let label_id = live(s).selected_label_id.clone();
    let request = live(s).inbox_requests;
    s.is_loading_more_threads = true;
    cx.notify();
    remote::run(s, cx, async move |job, cx| {
        let req_label_id = label_id.clone();
        let result = job
            .call(cx, move |client| async move {
                api(client).inbox(filter, req_label_id.as_deref(), Some(40), Some(&cursor)).await
            })
            .await;
        job.apply(cx, |s, _| {
            s.is_loading_more_threads = false;
            if request != live(s).inbox_requests
                || filter != live(s).inbox_filter
                || label_id != live(s).selected_label_id
            {
                return;
            }
            match result {
                Ok(page) => {
                    let lang = language();
                    for thread in &page.threads {
                        if thread.is_group() {
                            remote::core_mut(s).live.group_ids.insert(thread.id.clone());
                        }
                        if thread.is_pinned && !s.pinned_ids.contains(&thread.id) {
                            s.pinned_ids.push(thread.id.clone());
                        }
                        if !s.threads.iter().any(|existing| existing.id == thread.id) {
                            s.threads.push(thread.to_conversation(lang));
                        }
                    }
                    recompute_unread_total(s);
                    let l = live_mut(s);
                    l.next_cursor = page.next_cursor;
                    if !page.labels.is_empty() {
                        l.labels = page.labels;
                    }
                    s.has_more_threads = page.has_more;
                }
                Err(error) => s.thread_action_error = Some(error.to_string()),
            }
        })
    });
}

pub(crate) fn accept_request(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn restore_history(_: &mut Session, _: RestoreRequest, _: &mut Context<Session>) {}
pub(crate) fn load_reaction_details(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn load_forward_targets(s: &mut Session, _message_id: String, query: String, cx: &mut Context<Session>) {
    let source = s.selected_thread_id.as_deref();
    let needle = query.trim().to_lowercase();
    s.is_loading_forward_targets = false;
    s.forward_error = None;
    s.forward_targets = s
        .threads
        .iter()
        .filter(|thread| source != Some(thread.id.as_str()))
        .filter(|thread| needle.is_empty() || thread.title.to_lowercase().contains(&needle))
        .map(|thread| ForwardTarget {
            thread_id: thread.id.clone(),
            title: thread.title.clone(),
            snippet: thread.snippet.clone(),
            avatar_url: thread.avatar_url.clone(),
        })
        .collect();
    cx.notify();
}

pub(crate) fn forward(s: &mut Session, message_id: String, thread_ids: Vec<String>, cx: &mut Context<Session>) {
    let Some(from_thread_id) = s.selected_thread_id.clone() else { return };
    let ids = vec![message_id];
    s.is_forwarding = true;
    s.forward_error = None;
    s.forward_outcomes.clear();
    cx.notify();
    remote::run(s, cx, async move |job, cx| {
        let mut outcomes = HashMap::new();
        for target in thread_ids {
            let from_thread_id = from_thread_id.clone();
            let ids = ids.clone();
            let dest = target.clone();
            let outcome = job
                .call(cx, move |client| async move { api(client).forward(&dest, &from_thread_id, &ids).await })
                .await;
            outcomes.insert(
                target,
                if outcome.is_ok() { ForwardOutcome::Sent } else { ForwardOutcome::Failed },
            );
        }
        job.apply(cx, |s, _| {
            s.is_forwarding = false;
            s.forward_outcomes = outcomes;
        })
    });
}

pub(crate) fn send_quick_reaction(_: &mut Session, _: &mut Context<Session>) {}
pub(crate) fn add_pasted_images(_: &mut Session, _: Vec<PastedChatImage>, _: &mut Context<Session>) {}
pub(crate) fn remove_pasted_image(_: &mut Session, _: uuid::Uuid, _: &mut Context<Session>) {}

fn infer_media(path: &Path) -> (&'static str, &'static str) {
    let ext = path.extension().and_then(|e| e.to_str()).unwrap_or_default().to_ascii_lowercase();
    match ext.as_str() {
        "jpg" | "jpeg" | "jfif" => ("image", "image/jpeg"),
        "png" => ("image", "image/png"),
        "gif" => ("image", "image/gif"),
        "webp" => ("image", "image/webp"),
        "bmp" => ("image", "image/bmp"),
        "heic" => ("image", "image/heic"),
        "heif" => ("image", "image/heif"),
        "mp4" | "m4v" => ("video", "video/mp4"),
        "mov" | "qt" => ("video", "video/quicktime"),
        "webm" => ("video", "video/webm"),
        "3gp" => ("video", "video/3gpp"),
        "mp3" => ("audio", "audio/mpeg"),
        "m4a" => ("audio", "audio/mp4"),
        "aac" => ("audio", "audio/aac"),
        "wav" => ("audio", "audio/wav"),
        "ogg" | "oga" | "opus" => ("audio", "audio/ogg"),
        "flac" => ("audio", "audio/flac"),
        "pdf" => ("document", "application/pdf"),
        "txt" | "log" | "md" => ("document", "text/plain"),
        "csv" => ("document", "text/csv"),
        "json" => ("document", "application/json"),
        "zip" => ("document", "application/zip"),
        "doc" => ("document", "application/msword"),
        "docx" => ("document", "application/vnd.openxmlformats-officedocument.wordprocessingml.document"),
        "xls" => ("document", "application/vnd.ms-excel"),
        "xlsx" => ("document", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"),
        "ppt" => ("document", "application/vnd.ms-powerpoint"),
        "pptx" => ("document", "application/vnd.openxmlformats-officedocument.presentationml.presentation"),
        _ => ("document", "application/octet-stream"),
    }
}

fn read_media_request(path: &Path, reply_to_id: Option<String>) -> Result<WhatsAppSendRequest, String> {
    let meta = std::fs::metadata(path).map_err(|e| e.to_string())?;
    if !meta.is_file() || meta.len() == 0 || meta.len() > MAX_MEDIA_BYTES {
        return Err(text(
            "Chọn tệp hợp lệ tối đa 18 MB.",
            "Choose a non-empty file up to 18 MB.",
        ));
    }
    let bytes = std::fs::read(path).map_err(|e| e.to_string())?;
    let (media_type, mime_type) = infer_media(path);
    let file_name = path.file_name().map(|n| n.to_string_lossy().into_owned());
    Ok(WhatsAppSendRequest {
        reply_to_id,
        media_type: Some(media_type.into()),
        media_base64: Some(base64::engine::general_purpose::STANDARD.encode(bytes)),
        mime_type: Some(mime_type.into()),
        file_name,
        ..Default::default()
    })
}

pub(crate) fn send_files(s: &mut Session, paths: Vec<PathBuf>, cx: &mut Context<Session>) {
    if paths.is_empty() || s.is_sending_file {
        return;
    }
    let Some(thread_id) = s.selected_thread_id.clone() else {
        s.send_error = Some(unsupported_text());
        cx.notify();
        return;
    };
    s.send_error = None;
    s.is_sending_file = true;
    let mut reply_to = s.replying_to.as_ref().map(|m| m.id.clone());
    cx.notify();
    remote::run(s, cx, async move |job, cx| {
        let mut error = None;
        let mut sent_any = false;
        for path in paths {
            let reply = reply_to.clone();
            let request = match blocking::unblock(move || read_media_request(&path, reply)).await {
                Ok(req) => req,
                Err(msg) => {
                    error = Some(msg);
                    break;
                }
            };
            let id = thread_id.clone();
            match job.call(cx, move |client| async move { api(client).send(&id, &request).await }).await {
                Ok(_) => {
                    sent_any = true;
                    let used = reply_to.take();
                    job.apply(cx, |s, _| {
                        s.send_revision = s.send_revision.wrapping_add(1);
                        if used.is_some() && remote::is_open(s, &thread_id) {
                            s.replying_to.take_if(|m| Some(&m.id) == used.as_ref());
                        }
                    });
                }
                Err(err) => {
                    error = Some(err.to_string());
                    break;
                }
            }
        }
        job.apply(cx, |s, _| {
            s.is_sending_file = false;
            if let Some(msg) = error {
                s.send_error = Some(msg);
            }
        });
        if sent_any {
            conversation::load_messages(job, cx, &thread_id, true).await;
        }
        Some(())
    });
}

pub(crate) fn retry_failed(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn delete_failed(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn resolve_uncertain(_: &mut Session, _: String, _: bool, _: &mut Context<Session>) {}
pub(crate) fn load_stickers(s: &mut Session, cx: &mut Context<Session>) {
    s.is_loading_media = false;
    s.stickers.clear();
    s.sticker_packs.clear();
    s.media_error = Some(text(
        "WhatsApp chưa hỗ trợ bộ nhãn dán trong ứng dụng này.",
        "Sticker packs are not available for WhatsApp yet.",
    ));
    cx.notify();
}
pub(crate) fn load_sticker_pack(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn search_stickers(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn load_gifs(_: &mut Session, _: &mut Context<Session>) {}
pub(crate) fn search_gifs(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn send_media(_: &mut Session, _: MediaPick, _: &mut Context<Session>) {}
pub(crate) fn search_participants(s: &mut Session, query: String, cx: &mut Context<Session>) {
    let needle = query.trim().to_lowercase();
    if needle.is_empty() {
        s.participant_results.clear();
        cx.notify();
        return;
    }
    let existing: HashSet<&str> = s.participants.iter().map(|p| p.contact_id.as_str()).collect();
    let mut seen: HashSet<String> = HashSet::new();
    let mut results = Vec::new();
    for thread in &s.threads {
        if remote::core(s).live.group_ids.contains(&thread.id) {
            continue;
        }
        if existing.contains(thread.id.as_str()) || !seen.insert(thread.id.clone()) {
            continue;
        }
        if thread.title.to_lowercase().contains(&needle) || thread.id.to_lowercase().contains(&needle) {
            let index = results.len();
            results.push(RemoteSearchResult {
                index,
                title: thread.title.clone(),
                avatar_url: thread.avatar_url.clone(),
                native_thread_id: Some(thread.id.clone()),
                native_user_id: Some(thread.id.clone()),
            });
        }
    }
    s.participant_results = results;
    cx.notify();
}

pub(crate) fn group_action(s: &mut Session, action: GroupAction, cx: &mut Context<Session>) {
    let Some(group_id) = s.selected_thread_id.clone() else { return };
    s.participant_error = None;
    cx.notify();
    remote::run(s, cx, async move |job, cx| {
        let result = job
            .call(cx, move |client| async move {
                let api = api(client);
                match action {
                    GroupAction::Add(user_id) => api.update_group_participants(&group_id, &[user_id], "add").await,
                    GroupAction::Remove(user_id) => {
                        api.update_group_participants(&group_id, &[user_id], "remove").await
                    }
                    GroupAction::Rename(name) => api.set_group_topic(&group_id, &name).await,
                    GroupAction::SetAdmin(user_id, admin) => {
                        let act = if admin { "promote" } else { "demote" };
                        api.update_group_participants(&group_id, &[user_id], act).await
                    }
                }
            })
            .await;
        job.apply(cx, |s, cx| match result {
            Ok(()) => {
                load_participants(s, cx);
                refresh_inbox(s, cx);
            }
            Err(error) => s.participant_error = Some(error.to_string()),
        })
    });
}

pub(crate) fn set_nickname(_: &mut Session, _: String, _: String, _: &mut Context<Session>) {}
pub(crate) fn set_thread_emoji(_: &mut Session, _: String, _: &mut Context<Session>) {}

pub(crate) fn search_new_chat(s: &mut Session, query: String, cx: &mut Context<Session>) {
    let trimmed = query.trim().to_owned();
    if trimmed.is_empty() {
        s.new_chat_results.clear();
        s.is_searching_new_chat = false;
        s.new_chat_error = None;
        cx.notify();
        return;
    }
    s.is_searching_new_chat = true;
    s.new_chat_error = None;
    cx.notify();
    let task = remote::spawn(s, cx, async move |job, cx| {
        let result = job
            .call(cx, move |client| async move { api(client).check_numbers(&[trimmed]).await })
            .await;
        job.apply(cx, |s, _| {
            s.is_searching_new_chat = false;
            match result {
                Ok(checks) => {
                    s.new_chat_results = checks
                        .into_iter()
                        .filter(|c| c.is_in)
                        .enumerate()
                        .map(|(index, c)| RemoteSearchResult {
                            index,
                            title: c.phone_number.filter(|s| !s.is_empty()).unwrap_or(c.query),
                            avatar_url: None,
                            native_thread_id: c.jid.clone(),
                            native_user_id: c.jid,
                        })
                        .collect();
                }
                Err(error) => s.new_chat_error = Some(error.to_string()),
            }
        })
    });
    remote::live_mut(s).new_chat_search = task;
}

pub(crate) fn toggle_group_member(s: &mut Session, result: RemoteSearchResult, cx: &mut Context<Session>) {
    let key = result.native_user_id.as_deref().or(result.native_thread_id.as_deref());
    if let Some(pos) = s
        .group_selection
        .iter()
        .position(|existing| existing.native_user_id.as_deref().or(existing.native_thread_id.as_deref()) == key)
    {
        s.group_selection.remove(pos);
    } else {
        s.group_selection.push(result);
    }
    cx.notify();
}

pub(crate) fn open_chat_with(s: &mut Session, result: RemoteSearchResult, cx: &mut Context<Session>) {
    if let Some(thread_id) = result.native_thread_id.or(result.native_user_id) {
        select_thread(s, thread_id, cx);
    }
}

pub(crate) fn create_group(s: &mut Session, cx: &mut Context<Session>) {
    let participants: Vec<String> = s
        .group_selection
        .iter()
        .filter_map(|item| item.native_user_id.clone().or_else(|| item.native_thread_id.clone()))
        .collect();
    if participants.is_empty() {
        return;
    }
    let name = text("Nhóm mới", "New group");
    s.is_creating_group = true;
    s.new_chat_error = None;
    cx.notify();
    remote::run(s, cx, async move |job, cx| {
        let result = job
            .call(cx, move |client| async move { api(client).create_group(&name, &participants).await })
            .await;
        job.apply(cx, |s, cx| {
            s.is_creating_group = false;
            match result {
                Ok(thread) => {
                    s.group_selection.clear();
                    remote::core_mut(s).live.group_ids.insert(thread.id.clone());
                    let id = thread.id.clone();
                    refresh_inbox(s, cx);
                    select_thread(s, id, cx);
                }
                Err(error) => s.new_chat_error = Some(error.to_string()),
            }
        })
    });
}
