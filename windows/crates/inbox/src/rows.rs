//! Rows of the inbox list, derived from the workspace for the current route.
use gpui_kit::App;
use gpui_kit::SharedString;
use messenger_core::model::*;
use messenger_store::{ConnectionState, Route, Session, Settings, Workspace};

#[derive(Clone, Debug, PartialEq)]
pub struct ThreadRow {
    /// Unique across providers; identifies the row's elements.
    pub key: SharedString,
    pub id: WorkspaceConversationId,
    pub conversation: Conversation,
    /// The row belongs to the unified inbox, which shows provider colours.
    pub is_unified: bool,
    pub is_selected: bool,
    pub is_pinned: bool,
    pub has_uncertain_send: bool,
}

impl ThreadRow {
    pub fn provider(&self) -> ProviderId {
        self.id.account.provider
    }

    pub fn item(&self) -> WorkspaceConversation {
        WorkspaceConversation { id: self.id.clone(), conversation: self.conversation.clone() }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum Row {
    Thread(Box<ThreadRow>),
    RemoteHeader,
    RemoteSkeleton(usize),
    Remote(RemoteSearchResult),
    LoadingMore(usize),
    LoadMore,
}

impl Row {
    pub fn height(&self, compact: bool) -> f32 {
        match self {
            Self::Thread(_) | Self::LoadingMore(_) => {
                if compact {
                    54.
                } else {
                    64.
                }
            }
            Self::RemoteHeader => 24.,
            Self::RemoteSkeleton(_) | Self::Remote(_) => 48.,
            Self::LoadMore => 44.,
        }
    }
}

/// Stable identity of a search result.
pub fn result_key(result: &RemoteSearchResult) -> String {
    match (&result.native_thread_id, &result.native_user_id) {
        (Some(thread), _) => format!("t:{thread}"),
        (None, Some(user)) => format!("u:{user}"),
        (None, None) => format!("i:{}", result.index),
    }
}

/// Separates what is remembered (scroll position) and reset (selection) per list.
pub fn list_key(workspace: &Workspace, cx: &App) -> String {
    match workspace.route {
        Route::Unified => "unified".into(),
        Route::Provider(provider) => {
            format!("{provider}:{}", workspace.session(provider).read(cx).selected_folder.as_str())
        }
    }
}

pub fn is_compact(cx: &App) -> bool {
    Settings::get(cx).bubble_density == "compact"
}

/// The unified list pages only when nothing is filtered, as filters act on loaded rows.
pub fn can_page_unified(workspace: &Workspace, cx: &App) -> bool {
    workspace.unified_search.is_empty() && !workspace.unified_unread_only && workspace.has_more_unified(cx)
}

pub fn build(workspace: &Workspace, cx: &App) -> Vec<Row> {
    match workspace.route {
        Route::Unified => unified_rows(workspace, cx),
        Route::Provider(provider) => provider_rows(workspace.session(provider).read(cx)),
    }
}

fn unified_rows(workspace: &Workspace, cx: &App) -> Vec<Row> {
    let selected = workspace.active_session().read(cx).selected_thread_id.as_ref();
    let mut rows: Vec<Row> = workspace
        .conversations(cx)
        .into_iter()
        .map(|item| {
            Row::Thread(Box::new(ThreadRow {
                key: item.id.storage_key().into(),
                is_unified: true,
                is_selected: item.id.account.provider == workspace.active && selected == Some(&item.id.value),
                is_pinned: workspace.is_pinned(&item),
                has_uncertain_send: false,
                id: item.id,
                conversation: item.conversation,
            }))
        })
        .collect();
    if !rows.is_empty() && can_page_unified(workspace, cx) {
        let loading =
            workspace.connected(cx).iter().any(|p| workspace.session(*p).read(cx).is_loading_more_threads);
        if loading {
            rows.extend((0..3).map(Row::LoadingMore));
        } else {
            rows.push(Row::LoadMore);
        }
    }
    rows
}

fn provider_rows(session: &Session) -> Vec<Row> {
    let mut rows = Vec::new();
    if !session.search_query.is_empty() {
        if !session.remote_results.is_empty() {
            rows.push(Row::RemoteHeader);
            rows.extend(session.remote_results.iter().cloned().map(Row::Remote));
        } else if session.is_searching_remote {
            rows.push(Row::RemoteHeader);
            rows.extend((0..3).map(Row::RemoteSkeleton));
        }
    }
    let account = AccountId {
        provider: session.provider,
        value: session.account_id.clone().unwrap_or_default(),
    };
    rows.extend(session.visible_threads().into_iter().map(|conversation| {
        let id = WorkspaceConversationId { account: account.clone(), value: conversation.id.clone() };
        Row::Thread(Box::new(ThreadRow {
            key: id.storage_key().into(),
            is_unified: false,
            is_selected: session.selected_thread_id.as_ref() == Some(&conversation.id),
            is_pinned: session.pinned_ids.contains(&conversation.id),
            has_uncertain_send: session.uncertain_sends.iter().any(|send| send.thread_id == conversation.id),
            id,
            conversation,
        }))
    }));
    if session.is_loading_more_threads {
        rows.extend((0..3).map(Row::LoadingMore));
    }
    rows
}

/// What the pane shows below its header.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Content {
    List,
    Loading,
    SignIn,
    /// Nothing loaded because the connection is down.
    Unreachable,
    Empty,
}

pub fn content(workspace: &Workspace, rows: &[Row], cx: &App) -> Content {
    let filtered;
    let sessions: Vec<&Session> = match workspace.route {
        Route::Unified => {
            filtered = !workspace.unified_search.is_empty() || workspace.unified_unread_only;
            workspace.connected(cx).iter().map(|p| workspace.session(*p).read(cx)).collect()
        }
        Route::Provider(provider) => {
            let session = workspace.session(provider).read(cx);
            filtered = !session.search_query.is_empty() || session.unread_only;
            vec![session]
        }
    };
    content_for(
        !rows.is_empty(),
        filtered,
        &sessions.iter().map(|s| (&s.auth, s.is_loading_threads, s.connection)).collect::<Vec<_>>(),
    )
}

fn content_for(has_rows: bool, filtered: bool, sessions: &[(&AuthState, bool, ConnectionState)]) -> Content {
    if has_rows {
        return Content::List;
    }
    if sessions.iter().any(|(auth, loading, _)| *loading || matches!(auth, AuthState::Loading)) {
        return Content::Loading;
    }
    if !sessions.is_empty() && sessions.iter().all(|(auth, ..)| matches!(auth, AuthState::NeedsAuth(_))) {
        return Content::SignIn;
    }
    let is_down = |state: &ConnectionState| matches!(state, ConnectionState::Failed | ConnectionState::Offline);
    if !filtered && sessions.iter().any(|(_, _, connection)| is_down(connection)) {
        return Content::Unreachable;
    }
    Content::Empty
}

/// Folders offered by the title menu.
pub fn folders(capabilities: Capabilities) -> Vec<InboxFolder> {
    let manages = capabilities.contains(Capabilities::CONVERSATION_MANAGEMENT);
    InboxFolder::ALL
        .into_iter()
        .filter(|folder| match folder {
            InboxFolder::Chats => true,
            InboxFolder::Marketplace => false,
            InboxFolder::Requests => manages || capabilities.contains(Capabilities::MESSAGE_REQUESTS),
            InboxFolder::Archive => manages,
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn folders_follow_capabilities() {
        use InboxFolder::*;
        assert_eq!(folders(Capabilities::MESSENGER), [Chats, Requests, Archive]);
        assert_eq!(folders(Capabilities::INSTAGRAM), [Chats, Requests]);
        assert_eq!(folders(Capabilities::ZALO), [Chats]);
    }

    #[test]
    fn placeholder_explains_why_the_list_is_empty() {
        let (ready, loading) = (AuthState::Ready, AuthState::Loading);
        let signed_out = AuthState::NeedsAuth(Default::default());
        let online = ConnectionState::Online;
        assert_eq!(content_for(true, false, &[(&ready, true, online)]), Content::List);
        assert_eq!(content_for(false, false, &[(&ready, true, online)]), Content::Loading);
        assert_eq!(content_for(false, false, &[(&loading, false, online)]), Content::Loading);
        assert_eq!(content_for(false, false, &[(&signed_out, false, online)]), Content::SignIn);
        assert_eq!(content_for(false, false, &[(&ready, false, ConnectionState::Offline)]), Content::Unreachable);
        assert_eq!(content_for(false, true, &[(&ready, false, ConnectionState::Offline)]), Content::Empty);
        assert_eq!(content_for(false, false, &[(&ready, false, online)]), Content::Empty);
        assert_eq!(content_for(false, false, &[]), Content::Empty);
    }

    #[test]
    fn search_results_are_identified_by_thread_then_user() {
        let mut result = RemoteSearchResult { index: 3, ..Default::default() };
        assert_eq!(result_key(&result), "i:3");
        result.native_user_id = Some("7".into());
        assert_eq!(result_key(&result), "u:7");
        result.native_thread_id = Some("9".into());
        assert_eq!(result_key(&result), "t:9");
    }
}
