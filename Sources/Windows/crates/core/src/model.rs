//! Data types shared by every provider. Field names are the snake_case form of the JSON keys.

use std::time::SystemTime;

use serde::{Deserialize, Deserializer, Serialize};
use unicode_properties::UnicodeEmoji;
use unicode_segmentation::UnicodeSegmentation;

/// Opaque thread identifier, as sent by the backend.
pub type ThreadId = String;
/// Opaque message identifier, as sent by the backend.
pub type MessageId = String;
/// Opaque user or contact identifier, as sent by the backend.
pub type UserId = String;

/// Reads a missing or `null` value as the type's default. Go encodes nil slices as `null`.
pub(crate) fn null_default<'de, D, T>(deserializer: D) -> Result<T, D::Error>
where
    D: Deserializer<'de>,
    T: Deserialize<'de> + Default,
{
    Ok(Option::<T>::deserialize(deserializer)?.unwrap_or_default())
}

fn ratio(width: i64, height: i64) -> Option<f64> {
    (width > 0 && height > 0).then(|| width as f64 / height as f64)
}

// ---------------------------------------------------------------------------------------------
// Identity and capabilities

/// A chat network. The lowercase name is also the backend's `-provider` value.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ProviderId {
    #[default]
    Messenger,
    Instagram,
    Zalo,
    Telegram,
    WhatsApp,
}

impl ProviderId {
    /// Every provider, in navigation order.
    pub const ALL: [Self; 5] = [Self::Messenger, Self::Instagram, Self::Zalo, Self::Telegram, Self::WhatsApp];

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Messenger => "messenger",
            Self::Instagram => "instagram",
            Self::Zalo => "zalo",
            Self::Telegram => "telegram",
            Self::WhatsApp => "whatsapp",
        }
    }

    /// Brand name; not localized.
    pub fn title(self) -> &'static str {
        match self {
            Self::Messenger => "Messenger",
            Self::Instagram => "Instagram",
            Self::Zalo => "Zalo",
            Self::Telegram => "Telegram",
            Self::WhatsApp => "WhatsApp",
        }
    }

    pub fn capabilities(self) -> Capabilities {
        match self {
            Self::Messenger => Capabilities::MESSENGER,
            Self::Instagram => Capabilities::INSTAGRAM,
            Self::Zalo => Capabilities::ZALO,
            Self::Telegram => Capabilities::TELEGRAM,
            Self::WhatsApp => Capabilities::WHATSAPP,
        }
    }
}

impl std::fmt::Display for ProviderId {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.as_str())
    }
}

bitflags::bitflags! {
    /// What a provider supports; the UI hides everything else.
    #[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
    pub struct Capabilities: u64 {
        const ATTACHMENTS = 1 << 0;
        const STICKERS = 1 << 1;
        const GIFS = 1 << 2;
        const REPLIES = 1 << 3;
        const REACTIONS = 1 << 4;
        const EDITING = 1 << 5;
        const UNSENDING = 1 << 6;
        const FORWARDING = 1 << 7;
        const POLLS = 1 << 8;
        const CONVERSATION_MANAGEMENT = 1 << 9;
        const GROUPS = 1 << 10;
        const PINNING = 1 << 11;
        const GROUP_MANAGEMENT = 1 << 12;
        const MESSAGE_REQUESTS = 1 << 13;
        const DELETION = 1 << 14;
        const BLOCKING = 1 << 15;
        const OUTBOX_RESOLUTION = 1 << 16;
        /// Replies may only quote text messages.
        const TEXT_REPLIES_ONLY = 1 << 17;
        const MENTIONS = 1 << 18;
        // Telegram-exclusive capabilities.
        const CHANNELS = 1 << 19;
        const FORUM_TOPICS = 1 << 20;
        const CHAT_FOLDERS = 1 << 21;
        const SCHEDULED_MESSAGES = 1 << 22;
        const SILENT_MESSAGES = 1 << 23;
        const SPOILERS = 1 << 24;
        const VIDEO_NOTES = 1 << 25;
        const SAVED_MESSAGES = 1 << 26;
        const BOT_COMMANDS = 1 << 27;
        const AUTO_DELETE_TIMER = 1 << 28;
        const QUIZ_POLLS = 1 << 29;
        const CHANNEL_COMMENTS = 1 << 30;
        const CONTACTS = 1 << 31;
        // WhatsApp-exclusive capabilities.
        const PAIR_PHONE = 1 << 32;
        const HISTORY_SYNC = 1 << 33;
        const COMMUNITIES = 1 << 34;
        const NEWSLETTERS = 1 << 35;
        const STATUS_STORIES = 1 << 36;
        const BROADCAST_LISTS = 1 << 37;
        const VIEW_ONCE = 1 << 38;
        const DISAPPEARING_MESSAGES = 1 << 39;
        const STARRED_MESSAGES = 1 << 40;
        const KEEP_IN_CHAT = 1 << 41;
        const GROUP_SAFETY_CONTROLS = 1 << 42;
        const LOCATION_MESSAGES = 1 << 43;
        const CONTACT_CARDS = 1 << 44;
        const PLAYED_RECEIPTS = 1 << 45;
        const NUMBER_LOOKUP = 1 << 46;
        const PRIVACY_CONTROLS = 1 << 47;
        const LABELS = 1 << 48;
        const LID_RESOLUTION = 1 << 49;

        const MESSENGER = Self::ATTACHMENTS.bits() | Self::STICKERS.bits() | Self::GIFS.bits()
            | Self::REPLIES.bits() | Self::REACTIONS.bits() | Self::EDITING.bits()
            | Self::UNSENDING.bits() | Self::FORWARDING.bits() | Self::POLLS.bits()
            | Self::CONVERSATION_MANAGEMENT.bits() | Self::GROUPS.bits() | Self::PINNING.bits()
            | Self::GROUP_MANAGEMENT.bits() | Self::MESSAGE_REQUESTS.bits() | Self::DELETION.bits()
            | Self::BLOCKING.bits() | Self::MENTIONS.bits();
        const INSTAGRAM = Self::ATTACHMENTS.bits() | Self::STICKERS.bits() | Self::REPLIES.bits()
            | Self::REACTIONS.bits() | Self::EDITING.bits() | Self::UNSENDING.bits()
            | Self::FORWARDING.bits() | Self::GROUPS.bits() | Self::PINNING.bits()
            | Self::GROUP_MANAGEMENT.bits() | Self::MESSAGE_REQUESTS.bits() | Self::DELETION.bits()
            | Self::BLOCKING.bits() | Self::OUTBOX_RESOLUTION.bits() | Self::MENTIONS.bits();
        const ZALO = Self::PINNING.bits() | Self::OUTBOX_RESOLUTION.bits() | Self::REPLIES.bits()
            | Self::TEXT_REPLIES_ONLY.bits() | Self::MENTIONS.bits();
        const TELEGRAM = Self::ATTACHMENTS.bits() | Self::STICKERS.bits() | Self::GIFS.bits()
            | Self::REPLIES.bits() | Self::REACTIONS.bits() | Self::EDITING.bits()
            | Self::UNSENDING.bits() | Self::FORWARDING.bits() | Self::POLLS.bits()
            | Self::CONVERSATION_MANAGEMENT.bits() | Self::GROUPS.bits() | Self::PINNING.bits()
            | Self::GROUP_MANAGEMENT.bits() | Self::DELETION.bits() | Self::BLOCKING.bits()
            | Self::MENTIONS.bits() | Self::CHANNELS.bits() | Self::FORUM_TOPICS.bits()
            | Self::CHAT_FOLDERS.bits() | Self::SCHEDULED_MESSAGES.bits()
            | Self::SILENT_MESSAGES.bits() | Self::SPOILERS.bits() | Self::VIDEO_NOTES.bits()
            | Self::SAVED_MESSAGES.bits() | Self::BOT_COMMANDS.bits()
            | Self::AUTO_DELETE_TIMER.bits() | Self::QUIZ_POLLS.bits()
            | Self::CHANNEL_COMMENTS.bits();
        const WHATSAPP = Self::ATTACHMENTS.bits() | Self::STICKERS.bits()
            | Self::REPLIES.bits() | Self::REACTIONS.bits() | Self::EDITING.bits()
            | Self::UNSENDING.bits() | Self::FORWARDING.bits() | Self::POLLS.bits()
            | Self::CONVERSATION_MANAGEMENT.bits() | Self::GROUPS.bits() | Self::PINNING.bits()
            | Self::GROUP_MANAGEMENT.bits() | Self::DELETION.bits() | Self::BLOCKING.bits()
            | Self::MENTIONS.bits() | Self::CONTACTS.bits()
            | Self::PAIR_PHONE.bits() | Self::HISTORY_SYNC.bits() | Self::COMMUNITIES.bits()
            | Self::NEWSLETTERS.bits() | Self::STATUS_STORIES.bits() | Self::BROADCAST_LISTS.bits()
            | Self::VIEW_ONCE.bits() | Self::DISAPPEARING_MESSAGES.bits()
            | Self::STARRED_MESSAGES.bits() | Self::KEEP_IN_CHAT.bits()
            | Self::GROUP_SAFETY_CONTROLS.bits() | Self::LOCATION_MESSAGES.bits()
            | Self::CONTACT_CARDS.bits() | Self::PLAYED_RECEIPTS.bits()
            | Self::NUMBER_LOOKUP.bits() | Self::PRIVACY_CONTROLS.bits()
            | Self::LABELS.bits() | Self::LID_RESOLUTION.bits();
    }
}

/// A signed-in account on one provider.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct AccountId {
    pub provider: ProviderId,
    pub value: String,
}

/// A conversation id that is unique across accounts and providers.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct WorkspaceConversationId {
    pub account: AccountId,
    pub value: ThreadId,
}

impl WorkspaceConversationId {
    /// Stable key for saved preferences: `provider:account:thread`.
    pub fn storage_key(&self) -> String {
        format!("{}:{}:{}", self.account.provider, self.account.value, self.value)
    }
}

/// A conversation together with the account it belongs to.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct WorkspaceConversation {
    pub id: WorkspaceConversationId,
    pub conversation: Conversation,
}

/// Which inbox the window shows.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum WorkspaceRoute {
    #[default]
    Unified,
    Provider(ProviderId),
}

impl WorkspaceRoute {
    /// 0 for the unified inbox, then the providers in [`ProviderId::ALL`] order.
    pub fn navigation_index(self) -> usize {
        match self {
            Self::Unified => 0,
            Self::Provider(provider) => provider as usize + 1,
        }
    }
}

/// Context-menu actions on a sidebar row.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SidebarAction {
    Read,
    Mute(bool),
    Archive,
    Delete,
    Block(bool),
    Profile,
}

// ---------------------------------------------------------------------------------------------
// Conversations

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum InboxFolder {
    #[default]
    Chats,
    Marketplace,
    Requests,
    Archive,
}

impl InboxFolder {
    pub const ALL: [Self; 4] = [Self::Chats, Self::Marketplace, Self::Requests, Self::Archive];

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Chats => "chats",
            Self::Marketplace => "marketplace",
            Self::Requests => "requests",
            Self::Archive => "archive",
        }
    }
}

/// One face in a group's composed avatar.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct ConversationAvatarMember {
    pub id: UserId,
    #[serde(default)]
    pub name: String,
    #[serde(rename = "avatarURL", default)]
    pub avatar_url: String,
}

/// One row of an inbox.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", remote = "Self")]
pub struct Conversation {
    pub id: ThreadId,
    /// Web link or `/t/<id>/`; empty for Zalo.
    pub href: String,
    pub title: String,
    #[serde(default, deserialize_with = "null_default")]
    pub snippet: String,
    /// Already formatted for display.
    #[serde(default, deserialize_with = "null_default")]
    pub timestamp_text: String,
    #[serde(rename = "avatarURL")]
    pub avatar_url: Option<String>,
    /// Set for groups only.
    pub avatar_members: Option<Vec<ConversationAvatarMember>>,
    #[serde(default, deserialize_with = "null_default")]
    pub is_unread: bool,
    #[serde(default, deserialize_with = "null_default")]
    pub is_active: bool,
    #[serde(rename = "isE2EE", default, deserialize_with = "null_default")]
    pub is_e2ee: bool,
    pub custom_emoji: Option<String>,
    #[serde(rename = "customEmojiImageURL")]
    pub custom_emoji_image_url: Option<String>,
    #[serde(default, deserialize_with = "null_default")]
    pub is_muted: bool,
    pub last_activity_timestamp_ms: Option<i64>,
    /// Defaults to 1 when the row is unread and the count is missing.
    #[serde(default = "missing_count", deserialize_with = "count_or_missing")]
    pub unread_count: i64,
    pub mute_expire_time_ms: Option<i64>,
    #[serde(rename = "participantIDs", default, deserialize_with = "null_default")]
    pub participant_ids: Vec<UserId>,
    pub folder: Option<String>,
    pub data_source: Option<String>,
    pub last_message_kind: Option<String>,
    pub last_attachment_name: Option<String>,
}

fn missing_count() -> i64 {
    i64::MIN
}

fn count_or_missing<'de, D: Deserializer<'de>>(deserializer: D) -> Result<i64, D::Error> {
    Ok(Option::<i64>::deserialize(deserializer)?.unwrap_or(i64::MIN))
}

impl Serialize for Conversation {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        Self::serialize(self, serializer)
    }
}

impl<'de> Deserialize<'de> for Conversation {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let mut value = Self::deserialize(deserializer)?;
        if value.unread_count == i64::MIN {
            value.unread_count = i64::from(value.is_unread);
        }
        Ok(value)
    }
}

/// Colors and wallpaper of a chat. Colors are `#RRGGBB` or `#AARRGGBB` strings from Meta.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct ConversationTheme {
    pub theme_id: Option<i64>,
    pub name: Option<String>,
    pub app_color_mode: Option<String>,
    /// Unchecked URL; load [`ConversationTheme::wallpaper_url`] instead.
    pub wallpaper: Option<String>,
    pub outgoing: Option<String>,
    pub incoming: Option<String>,
    pub outgoing_text: Option<String>,
    pub incoming_text: Option<String>,
    pub admin_text: Option<String>,
    pub quoted_incoming: Option<String>,
    pub composer: Option<String>,
    pub input: Option<String>,
    pub controls: Option<String>,
    pub composer_secondary_button: Option<String>,
    pub placeholder: Option<String>,
    pub header: Option<String>,
    pub title: Option<String>,
    pub subtitle: Option<String>,
    pub tertiary_text: Option<String>,
    pub header_buttons: Option<String>,
    pub background: Option<String>,
    pub delivery_receipt: Option<String>,
    pub primary_button: Option<String>,
    pub hot_like: Option<String>,
    pub gradient: Option<Vec<String>>,
}

impl ConversationTheme {
    /// The wallpaper URL, only when it points at Meta's CDN over HTTPS.
    pub fn wallpaper_url(&self) -> Option<&str> {
        let url = self.wallpaper.as_deref()?;
        let (host, port) = crate::usecase::media_url::https_host(url)?;
        (host.ends_with(".fbcdn.net") && port.is_none()).then_some(url)
    }
}

/// Header of the open conversation.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActiveThreadHeader {
    pub thread_id: ThreadId,
    pub href: String,
    pub title: String,
    #[serde(default)]
    pub subtitle: String,
    #[serde(rename = "avatarURL")]
    pub avatar_url: Option<String>,
    pub is_group: Option<bool>,
    #[serde(rename = "isE2EE", default)]
    pub is_e2ee: bool,
    pub custom_emoji: Option<String>,
    #[serde(rename = "customEmojiImageURL")]
    pub custom_emoji_image_url: Option<String>,
    pub theme: Option<ConversationTheme>,
}

/// Someone currently typing in a conversation.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TypingSender {
    pub id: UserId,
    #[serde(default, deserialize_with = "null_default")]
    pub name: String,
    #[serde(rename = "avatarURL", default)]
    pub avatar_url: Option<String>,
}

/// Fills missing typing sender metadata from cached messages, and avoids showing
/// a group title/avatar as if it were the person typing.
pub fn resolve_typing_senders(
    senders: &[TypingSender],
    messages: &[Message],
    is_group: bool,
    fallback_avatar_url: Option<&str>,
    fallback_title: &str,
) -> Vec<TypingSender> {
    let enriched: Vec<TypingSender> = senders
        .iter()
        .map(|sender| {
            let name = sender.name.trim();
            let avatar = sender.avatar_url.as_deref().map(str::trim).filter(|s| !s.is_empty());
            let needs_name = name.is_empty() || name == sender.id;
            let needs_avatar = avatar.is_none();
            if needs_name || needs_avatar {
                if let Some(found) = messages
                    .iter()
                    .rev()
                    .find(|m| !m.is_outgoing && m.sender_id.as_deref() == Some(sender.id.as_str()))
                {
                    let resolved_name = if needs_name && !found.sender_name.trim().is_empty() {
                        found.sender_name.trim().to_owned()
                    } else if name.is_empty() {
                        sender.id.clone()
                    } else {
                        name.to_owned()
                    };
                    let resolved_avatar = if needs_avatar {
                        found.sender_avatar_url.as_deref().map(str::trim).filter(|s| !s.is_empty()).map(str::to_owned)
                    } else {
                        avatar.map(str::to_owned)
                    };
                    return TypingSender { id: sender.id.clone(), name: resolved_name, avatar_url: resolved_avatar };
                }
            }
            TypingSender {
                id: sender.id.clone(),
                name: if name.is_empty() { sender.id.clone() } else { name.to_owned() },
                avatar_url: avatar.map(str::to_owned),
            }
        })
        .collect();
    if !enriched.is_empty() {
        return enriched;
    }
    if is_group {
        return Vec::new();
    }
    vec![TypingSender {
        id: String::new(),
        name: fallback_title.to_owned(),
        avatar_url: fallback_avatar_url.filter(|s| !s.is_empty()).map(str::to_owned),
    }]
}

/// Formats the typing subtitle for the header or accessibility label.
pub fn typing_subtitle(
    senders: &[TypingSender],
    is_group: bool,
    is_vietnamese: bool,
    default_label: &str,
) -> String {
    if !is_group {
        return default_label.to_owned();
    }
    let names: Vec<&str> = senders.iter().map(|s| s.name.trim()).filter(|s| !s.is_empty()).collect();
    match names.as_slice() {
        [] => default_label.to_owned(),
        [one] => {
            if is_vietnamese {
                format!("{one} đang nhập…")
            } else {
                format!("{one} is typing…")
            }
        }
        [first, second] => {
            if is_vietnamese {
                format!("{first}, {second} đang nhập…")
            } else {
                format!("{first}, {second} are typing…")
            }
        }
        [first, second, rest @ ..] => {
            let extra = rest.len();
            if is_vietnamese {
                format!("{first}, {second} và {extra} người khác đang nhập…")
            } else if extra == 1 {
                format!("{first}, {second} and 1 other are typing…")
            } else {
                format!("{first}, {second} and {extra} others are typing…")
            }
        }
    }
}

/// A group member, or the other person in a direct chat.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ThreadParticipant {
    #[serde(rename = "contactID")]
    pub contact_id: UserId,
    #[serde(default, deserialize_with = "null_default")]
    pub name: String,
    #[serde(default, deserialize_with = "null_default")]
    pub nickname: String,
    #[serde(rename = "avatarURL", default, deserialize_with = "null_default")]
    pub avatar_url: String,
    /// `None` means the provider has not reported the role yet; do not guess.
    pub is_admin: Option<bool>,
    #[serde(default, deserialize_with = "null_default")]
    pub is_self: bool,
    /// Account name when it differs from `name` (Messenger).
    pub profile_name: Option<String>,
    /// Whether the nickname can be edited (Zalo).
    pub can_edit_nickname: Option<bool>,
    /// The member list is incomplete (Zalo).
    pub partial: Option<bool>,
}

impl ThreadParticipant {
    /// Nickname, else name, else id.
    pub fn display_name(&self) -> &str {
        [&self.nickname, &self.name].into_iter().find(|s| !s.is_empty()).unwrap_or(&self.contact_id)
    }

    /// Account name for lists that show the nickname separately.
    pub fn primary_name(&self) -> &str {
        let profile = self.profile_name.as_deref().unwrap_or(&self.name).trim();
        if profile.is_empty() { self.display_name() } else { profile }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct ThreadNicknames {
    /// Whether nicknames can be changed in this thread.
    pub supported: bool,
    #[serde(default, deserialize_with = "null_default")]
    pub participants: Vec<ThreadParticipant>,
}

/// A conversation a message can be forwarded to; also a thread search result.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct ForwardTarget {
    #[serde(rename = "threadID")]
    pub thread_id: ThreadId,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub snippet: String,
    #[serde(rename = "avatarURL")]
    pub avatar_url: Option<String>,
}

// ---------------------------------------------------------------------------------------------
// Messages

/// A photo, video, file, link or sticker on a message.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MessageAttachment {
    pub id: String,
    /// `image`, `link`, `file`, `sticker`, `video`, `audio` or `gif`.
    pub kind: String,
    /// `https://…`, or `messengernative-media://media/<id>` for media the backend serves.
    #[serde(default, deserialize_with = "null_default")]
    pub url: String,
    pub aspect_ratio: Option<f64>,
    pub title: Option<String>,
    #[serde(rename = "previewURL")]
    pub preview_url: Option<String>,
    pub preview_description: Option<String>,
    pub mime_type: Option<String>,
    pub file_size: Option<i64>,
    pub duration_ms: Option<i64>,
    #[serde(rename = "playableURL")]
    pub playable_url: Option<String>,
}

fn one() -> i64 {
    1
}

/// All reactions with the same emoji.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct MessageReaction {
    pub emoji: String,
    #[serde(default = "one")]
    pub count: i64,
    /// Who reacted, when known.
    #[serde(rename = "actorIDs", default, deserialize_with = "null_default")]
    pub actor_ids: Vec<UserId>,
}

/// One person's reaction, for the details window.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MessageReactionDetail {
    pub id: String,
    pub reactor_name: String,
    #[serde(rename = "avatarURL")]
    pub avatar_url: Option<String>,
    pub emoji: String,
    pub subtitle: Option<String>,
    pub profile_href: Option<String>,
    #[serde(default)]
    pub can_remove: bool,
}

/// The newest message a person has read.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MessageReadReceipt {
    #[serde(rename = "userID")]
    pub user_id: UserId,
    pub name: Option<String>,
    pub read_timestamp_ms: Option<i64>,
    #[serde(rename = "avatarURL")]
    pub avatar_url: Option<String>,
}

/// The quoted message above a reply.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReplyPreview {
    #[serde(default, deserialize_with = "null_default")]
    pub sender_name: String,
    #[serde(rename = "targetID")]
    pub target_id: Option<MessageId>,
    #[serde(default, deserialize_with = "null_default")]
    pub snippet: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PollOptionContent {
    #[serde(rename = "optionID")]
    pub option_id: i64,
    pub text: String,
    #[serde(default)]
    pub vote_count: i64,
    /// The signed-in user voted for this option.
    #[serde(default)]
    pub voted: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct PollContent {
    #[serde(rename = "pollID")]
    pub poll_id: i64,
    pub question: String,
    #[serde(default, deserialize_with = "null_default")]
    pub options: Vec<PollOptionContent>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum MentionKind {
    Everyone,
    /// Also used for kinds this version does not know.
    #[default]
    #[serde(other)]
    Person,
}

/// A mention inside a message body. `offset` and `length` count UTF-16 code units; use
/// [`crate::usecase::mentions::mention_byte_range`] to slice a Rust string.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct MessageMention {
    #[serde(rename = "userID")]
    pub user_id: UserId,
    pub offset: i64,
    pub length: i64,
    #[serde(rename = "type", default)]
    pub kind: MentionKind,
}

/// One message bubble.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Message {
    /// Server id, or a local id starting with `opt_`, `failed_` or `uncertain_`.
    pub id: MessageId,
    pub sender_name: String,
    #[serde(rename = "senderID")]
    pub sender_id: Option<UserId>,
    #[serde(rename = "senderAvatarURL")]
    pub sender_avatar_url: Option<String>,
    pub is_outgoing: bool,
    #[serde(deserialize_with = "deserialize_trimmed_message_text")]
    pub text: String,
    /// Already formatted for display.
    #[serde(default, deserialize_with = "null_default")]
    pub timestamp_text: String,
    pub timestamp_ms: Option<i64>,
    #[serde(rename = "offlineThreadingID")]
    pub offline_threading_id: Option<String>,
    /// Text of the time divider above this message, if it starts a section.
    pub section_timestamp: Option<String>,
    #[serde(default, deserialize_with = "null_default")]
    pub attachments: Vec<MessageAttachment>,
    #[serde(default, deserialize_with = "null_default")]
    pub reactions: Vec<MessageReaction>,
    pub reply_to: Option<ReplyPreview>,
    /// Raw status; show it through [`crate::usecase::grouping::delivery_status_text`].
    pub delivery_status: Option<String>,
    #[serde(default, deserialize_with = "null_default")]
    pub seen_by_avatars: Vec<String>,
    #[serde(default, deserialize_with = "null_default")]
    pub read_receipts: Vec<MessageReadReceipt>,
    pub data_source: Option<String>,
    /// Shown before the backend confirmed the send.
    #[serde(default, deserialize_with = "null_default")]
    pub is_optimistic: bool,
    #[serde(default, deserialize_with = "null_default")]
    pub is_edited: bool,
    #[serde(default, deserialize_with = "null_default")]
    pub is_pinned: bool,
    #[serde(default, deserialize_with = "null_default")]
    pub can_forward: bool,
    #[serde(default, deserialize_with = "null_default")]
    pub is_admin: bool,
    pub poll: Option<PollContent>,
    pub mentions: Option<Vec<MessageMention>>,
    /// When a local send was created. Never serialized.
    #[serde(skip)]
    pub optimistic_created_at: Option<SystemTime>,
    /// How many identical outgoing messages existed before a local send. Never serialized.
    #[serde(skip)]
    pub optimistic_baseline_count: Option<usize>,
}

/// Removes trailing empty or whitespace-only lines while preserving
/// middle blank lines and non-empty line content.
pub fn trim_trailing_empty_lines(text: &str) -> String {
    let mut end = text.len();
    loop {
        let slice = &text[..end];
        let line_start = slice.rfind(['\n', '\r']).map_or(0, |idx| idx + 1);
        if slice[line_start..].trim().is_empty() {
            if line_start == 0 {
                return String::new();
            }
            let mut prev_end = line_start - 1;
            if prev_end > 0 && slice.as_bytes()[prev_end] == b'\n' && slice.as_bytes()[prev_end - 1] == b'\r' {
                prev_end -= 1;
            }
            end = prev_end;
        } else {
            return slice.to_owned();
        }
    }
}

fn deserialize_trimmed_message_text<'de, D>(deserializer: D) -> Result<String, D::Error>
where
    D: serde::Deserializer<'de>,
{
    String::deserialize(deserializer).map(|text| trim_trailing_empty_lines(&text))
}

impl Message {
    /// Whether this row is a centered Messenger system/admin notice rather than a chat bubble.
    pub fn is_system_message(&self) -> bool {
        self.is_admin && self.poll.is_none()
    }

    /// Quote text: the message text, or a label for attachment-only messages.
    pub fn reply_quote_snippet(&self) -> &str {
        if !self.text.is_empty() {
            return &self.text;
        }
        match self.attachments.first().map(|a| a.kind.as_str()) {
            Some("image") => "[Photo]",
            Some("sticker") => "[Sticker]",
            Some("video") => "[Video]",
            Some("gif") => "[GIF]",
            Some("audio") => "[Audio]",
            _ => "[File]",
        }
    }

    /// One to three emoji with nothing else, drawn large without a bubble.
    pub fn is_standalone_big_emoji(&self) -> bool {
        let text = self.text.trim();
        if text.is_empty() || !self.attachments.is_empty() || self.reply_to.is_some() {
            return false;
        }
        let mut count = 0;
        text.graphemes(true).all(|g| {
            count += 1;
            count <= 3 && !g.is_ascii() && g.chars().any(|c| c.is_emoji_char())
        })
    }
}

/// A send whose result is unknown; the user must confirm or discard it.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UncertainSend {
    #[serde(rename = "clientRequestID")]
    pub client_request_id: String,
    #[serde(rename = "threadID")]
    pub thread_id: ThreadId,
    #[serde(default)]
    pub body: String,
    /// Milliseconds since the epoch; 0 for Zalo, which does not report it.
    #[serde(default)]
    pub created_at: i64,
}

/// State of an image waiting in the composer.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum PastedImageState {
    #[default]
    Ready,
    Sending,
    Uncertain,
}

/// An image pasted into the composer.
#[derive(Clone, Debug, PartialEq)]
pub struct PastedChatImage {
    pub id: uuid::Uuid,
    pub data: std::sync::Arc<[u8]>,
    pub mime_type: String,
    pub filename: String,
    pub state: PastedImageState,
    /// Idempotency key; keep it when retrying the same image.
    pub request_id: uuid::Uuid,
}

impl PastedChatImage {
    pub fn new(data: Vec<u8>, mime_type: impl Into<String>, filename: impl Into<String>) -> Self {
        Self {
            id: uuid::Uuid::new_v4(),
            data: data.into(),
            mime_type: mime_type.into(),
            filename: filename.into(),
            state: PastedImageState::Ready,
            request_id: uuid::Uuid::new_v4(),
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Stickers and GIFs

/// A recently used Messenger sticker.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StickerItem {
    #[serde(rename = "stickerID")]
    pub sticker_id: String,
    #[serde(rename = "attachmentID")]
    pub attachment_id: String,
    pub mime_type: Option<String>,
    pub width: Option<i64>,
    pub height: Option<i64>,
    pub updated_at: Option<i64>,
}

impl StickerItem {
    pub fn aspect_ratio(&self) -> Option<f64> {
        ratio(self.width?, self.height?)
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct StickerPack {
    pub id: String,
    pub name: String,
}

/// A sticker inside a pack.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct PackSticker {
    #[serde(rename = "packID")]
    pub pack_id: String,
    #[serde(rename = "stickerID")]
    pub sticker_id: String,
    #[serde(default)]
    pub label: String,
    pub url: String,
    #[serde(default)]
    pub width: i64,
    #[serde(default)]
    pub height: i64,
}

impl PackSticker {
    pub fn aspect_ratio(&self) -> Option<f64> {
        ratio(self.width, self.height)
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct StickerSearchResult {
    #[serde(default, deserialize_with = "null_default")]
    pub items: Vec<PackSticker>,
    /// Some packs could not be searched.
    #[serde(default)]
    pub partial: bool,
}

/// A GIPHY search result.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct RemoteGif {
    pub id: String,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub width: i64,
    #[serde(default)]
    pub height: i64,
}

impl RemoteGif {
    pub fn aspect_ratio(&self) -> Option<f64> {
        ratio(self.width, self.height)
    }

    /// Internal URL the media loader resolves through the backend.
    pub fn preview_url(&self) -> String {
        format!("messengernative-giphy://gif/{}", self.id)
    }
}

/// A GIF seen in the user's conversations.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RecentGif {
    #[serde(rename = "attachmentID")]
    pub attachment_id: String,
    pub filename: Option<String>,
    pub mime_type: Option<String>,
    pub width: Option<i64>,
    pub height: Option<i64>,
    pub file_size: Option<i64>,
    pub has_local_data: Option<bool>,
    pub updated_at: Option<i64>,
}

impl RecentGif {
    pub fn aspect_ratio(&self) -> Option<f64> {
        ratio(self.width?, self.height?)
    }
}

// ---------------------------------------------------------------------------------------------
// Profile, search and authentication

/// The signed-in user's profile.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct MessagingProfile {
    pub name: String,
    #[serde(rename = "avatarURL")]
    pub avatar_url: Option<String>,
    pub username: Option<String>,
    pub nickname: Option<String>,
}

/// A person or thread found on the provider's servers.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct RemoteSearchResult {
    pub index: usize,
    pub title: String,
    #[serde(rename = "avatarURL")]
    pub avatar_url: Option<String>,
    #[serde(rename = "nativeThreadID")]
    pub native_thread_id: Option<ThreadId>,
    #[serde(rename = "nativeUserID")]
    pub native_user_id: Option<UserId>,
}

/// What the sign-in screen should show.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AuthPromptInfo {
    pub stage: String,
    pub title: String,
    pub message: String,
    pub error_message: Option<String>,
    pub continue_as_name: Option<String>,
    #[serde(default)]
    pub requires_code_input: bool,
    #[serde(default)]
    pub can_switch_account: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub enum AuthState {
    #[default]
    Loading,
    NeedsAuth(AuthPromptInfo),
    Ready,
}

// ---------------------------------------------------------------------------------------------
// Calls

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum CallKind {
    Audio,
    Video,
}

/// Where a call opens in the web view.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CallDestination {
    pub account: AccountId,
    pub thread_id: ThreadId,
    pub title: String,
    pub url: String,
    pub avatar_url: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum CallPhase {
    Preparing,
    SignIn,
    Listening,
    Opening,
    Incoming,
    InCall,
    Unconfirmed,
    Failed(String),
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn conversation_defaults_match_swift() {
        let base = r#""id":"1","href":"/t/1/","title":"A""#;
        let row: Conversation = serde_json::from_str(&format!("{{{base}}}")).unwrap();
        assert_eq!((row.unread_count, row.is_unread, row.snippet.as_str()), (0, false, ""));
        let row: Conversation =
            serde_json::from_str(&format!(r#"{{{base},"isUnread":true,"participantIDs":null}}"#)).unwrap();
        assert_eq!((row.unread_count, row.participant_ids.len()), (1, 0));
        let row: Conversation =
            serde_json::from_str(&format!(r#"{{{base},"isUnread":true,"unreadCount":7}}"#)).unwrap();
        assert_eq!(row.unread_count, 7);
        let round: Conversation = serde_json::from_str(&serde_json::to_string(&row).unwrap()).unwrap();
        assert_eq!(round, row);
        assert!(serde_json::from_str::<Conversation>(r#"{"id":"1"}"#).is_err());
    }

    #[test]
    fn message_uses_exact_json_keys() {
        let json = r#"{"id":"m","senderName":"Ada","senderID":"7","senderAvatarURL":"u","isOutgoing":false,
            "text":"@Ada","offlineThreadingID":"9","reactions":[{"emoji":"👍"}],
            "mentions":[{"userID":"7","offset":0,"length":4,"type":"future"},
                        {"userID":"-1","offset":0,"length":4,"type":"everyone"}],
            "poll":{"pollID":1,"question":"?","options":null}}"#;
        let message: Message = serde_json::from_str(json).unwrap();
        assert_eq!(message.sender_id.as_deref(), Some("7"));
        assert_eq!(message.offline_threading_id.as_deref(), Some("9"));
        assert_eq!(message.reactions[0].count, 1);
        let mentions = message.mentions.as_ref().unwrap();
        assert_eq!((mentions[0].kind, mentions[1].kind), (MentionKind::Person, MentionKind::Everyone));
        let value = serde_json::to_value(&message).unwrap();
        for key in ["senderID", "senderAvatarURL", "timestampMs", "offlineThreadingID", "readReceipts", "canForward"] {
            assert!(value.get(key).is_some(), "{key}");
        }
        assert_eq!(value["mentions"][1]["type"], "everyone");
        assert!(serde_json::from_str::<Message>(r#"{"id":"m"}"#).is_err());
    }

    #[test]
    fn standalone_emoji() {
        let emoji = |text: &str| Message { text: text.into(), ..Default::default() }.is_standalone_big_emoji();
        assert!(emoji("👍"));
        assert!(emoji(" ❤️👨‍👩‍👧🇻🇳 "));
        assert!(emoji("1️⃣"));
        assert!(!emoji("👍👍👍👍"));
        assert!(!emoji("123"));
        assert!(!emoji("👍a"));
        assert!(!emoji(""));
        let reply = Message { text: "👍".into(), reply_to: Some(ReplyPreview::default()), ..Default::default() };
        assert!(!reply.is_standalone_big_emoji());
    }

    #[test]
    fn reply_quote_names_the_first_attachment() {
        let quote = |kind: &str| {
            let attachments = vec![MessageAttachment { kind: kind.into(), ..Default::default() }];
            Message { attachments, ..Default::default() }.reply_quote_snippet().to_owned()
        };
        assert_eq!(quote("image"), "[Photo]");
        assert_eq!(quote("gif"), "[GIF]");
        assert_eq!(quote("other"), "[File]");
        assert_eq!(Message { text: "hi".into(), ..Default::default() }.reply_quote_snippet(), "hi");
    }

    #[test]
    fn wallpaper_only_from_meta_cdn() {
        let theme = |url: &str| ConversationTheme { wallpaper: Some(url.into()), ..Default::default() };
        assert!(theme("https://scontent.xx.fbcdn.net/a.jpg?x=1").wallpaper_url().is_some());
        for bad in [
            "http://a.fbcdn.net/",
            "https://fbcdn.net.evil.com/",
            "https://u:p@a.fbcdn.net/",
            "https://a.fbcdn.net:444/",
            "https://evil.com\\.fbcdn.net/",
            "",
        ] {
            assert!(theme(bad).wallpaper_url().is_none(), "{bad}");
        }
    }

    #[test]
    fn participant_names() {
        let mut member = ThreadParticipant { contact_id: "8".into(), ..Default::default() };
        assert_eq!((member.display_name(), member.primary_name()), ("8", "8"));
        member.name = "Alice".into();
        member.nickname = "Bee".into();
        assert_eq!((member.display_name(), member.primary_name()), ("Bee", "Alice"));
        member.profile_name = Some("Alice Doe".into());
        assert_eq!(member.primary_name(), "Alice Doe");
    }

    #[test]
    fn trim_trailing_empty_lines_preserves_middle_and_non_empty_lines() {
        assert_eq!(trim_trailing_empty_lines(""), "");
        assert_eq!(trim_trailing_empty_lines("   \n\t\r\n "), "");
        assert_eq!(trim_trailing_empty_lines("hello "), "hello ");
        assert_eq!(trim_trailing_empty_lines("  hello\nworld"), "  hello\nworld");
        assert_eq!(trim_trailing_empty_lines("hello\n"), "hello");
        assert_eq!(trim_trailing_empty_lines("hello\r\n   "), "hello");
        assert_eq!(trim_trailing_empty_lines("a\n\nb\n\n  \t"), "a\n\nb");
    }

    #[test]
    fn message_deserialization_trims_trailing_empty_lines() {
        let json = r#"{"id":"m1","senderName":"Alice","isOutgoing":false,"text":"line 1\n\nline 2\n  "}"#;
        let msg: Message = serde_json::from_str(json).expect("deserialize message");
        assert_eq!(msg.text, "line 1\n\nline 2");
    }
}
