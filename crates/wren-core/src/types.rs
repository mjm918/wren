//! Plain data types of the public API.
//!
//! Everything here is "FFI friendly": public fields, only strings, bools,
//! numbers, `Option`, `Vec` and nested plain structs and enums. No Matrix SDK
//! types, no lifetimes, no generics. Ids are strings. Times are milliseconds
//! since the Unix epoch.

use std::path::PathBuf;

/// How to set up a [`WrenCore`](crate::WrenCore).
#[derive(Debug, Clone, PartialEq)]
pub struct CoreConfig {
    /// Folder that holds everything for one signed-in user on this device:
    /// the saved session, the encrypted databases and the media cache.
    pub data_dir: PathBuf,
    /// Name of this device as other people and devices see it.
    pub device_name: String,
}

/// The signed-in user on this device.
#[derive(Debug, Clone, PartialEq)]
pub struct Account {
    pub user_id: String,
    pub display_name: Option<String>,
    pub device_id: String,
    pub homeserver: String,
}

/// How people can sign in on a server.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct LoginMethods {
    /// Name and password sign-in is offered.
    pub password: bool,
    /// Single sign-on (`m.login.sso`) is offered.
    pub sso: bool,
    /// The identity providers behind single sign-on. May be empty even when
    /// `sso` is true (then the server has one default provider).
    pub sso_providers: Vec<SsoProvider>,
}

/// One identity provider for single sign-on.
#[derive(Debug, Clone, PartialEq)]
pub struct SsoProvider {
    pub id: String,
    pub name: String,
}

/// What the background sync is doing.
#[derive(Debug, Clone, PartialEq)]
pub enum SyncState {
    /// Not syncing (signed out, or stopped).
    Idle,
    /// Syncing fine.
    Running,
    /// The server cannot be reached. Sync starts again by itself.
    Offline,
    /// Sync stopped because of an error.
    Error(String),
}

/// One row of the room list.
#[derive(Debug, Clone, PartialEq)]
pub struct RoomSummary {
    pub id: String,
    /// The room's name, or one made from the people in it. Can be empty for
    /// a moment right after a room or an invite shows up; the next list has
    /// it.
    pub name: String,
    /// The `type` of the `m.room.create` event, if any.
    pub room_type: Option<String>,
    pub is_direct: bool,
    /// For a direct chat: the other person.
    pub dm_user_id: Option<String>,
    pub is_encrypted: bool,
    /// True while this is an invite the user has not answered yet.
    pub is_invite: bool,
    pub joined_members: u64,
    pub unread_messages: u64,
    pub unread_mentions: u64,
    pub last_message: Option<MessagePreview>,
    pub avatar_mxc: Option<String>,
}

/// Short preview of the newest message of a room.
#[derive(Debug, Clone, PartialEq)]
pub struct MessagePreview {
    pub sender_id: String,
    pub sender_name: String,
    /// Plain text, for example the body, "Voice message", "Photo",
    /// "File: name".
    pub text: String,
    pub timestamp_ms: i64,
}

/// A person in a room.
#[derive(Debug, Clone, PartialEq)]
pub struct Member {
    pub user_id: String,
    pub display_name: Option<String>,
    pub avatar_mxc: Option<String>,
    pub is_joined: bool,
    pub is_invited: bool,
    pub power_level: i64,
}

/// A person found in the server's user directory.
#[derive(Debug, Clone, PartialEq)]
pub struct UserProfile {
    pub user_id: String,
    pub display_name: Option<String>,
    pub avatar_mxc: Option<String>,
}

/// One row of a room's timeline.
#[derive(Debug, Clone, PartialEq)]
// The message is kept inline (no `Box`) on purpose: the type stays plain
// data for the FFI bridge.
#[allow(clippy::large_enum_variant)]
pub enum TimelineEntry {
    Message(MessageItem),
    /// A new day starts here.
    DayDivider {
        timestamp_ms: i64,
    },
    /// Everything below this line is new for the user.
    ReadMarker,
    /// A small line such as "Ana joined." or "Ben changed the room name".
    Notice {
        id: String,
        text: String,
        timestamp_ms: i64,
    },
}

/// A message in the timeline.
#[derive(Debug, Clone, PartialEq)]
pub struct MessageItem {
    /// Stays the same while a message goes from "sending" to "sent". Use it
    /// as the list key and for `edit_text`, `redact` and `toggle_reaction`.
    /// It is only valid while this `WrenCore` lives; keep `event_id` if you
    /// need something that lasts.
    pub id: String,
    /// The server's id. `None` while the message is still being sent.
    pub event_id: Option<String>,
    pub sender_id: String,
    pub sender_name: String,
    pub timestamp_ms: i64,
    pub is_own: bool,
    pub content: MessageContent,
    pub reactions: Vec<Reaction>,
    pub send_state: SendState,
    pub is_edited: bool,
    /// Users whose read receipt sits on this message, without the user
    /// themself.
    pub read_by: Vec<String>,
    pub reply_to: Option<ReplyPreview>,
}

/// What a message holds.
#[derive(Debug, Clone, PartialEq)]
pub enum MessageContent {
    Text {
        body: String,
        html: Option<String>,
    },
    Emote {
        body: String,
    },
    Image {
        /// File name.
        name: String,
        /// Text sent along with the picture, if any.
        caption: Option<String>,
        /// Opaque string for `download_media`.
        mxc_or_source_json: String,
        width: Option<u32>,
        height: Option<u32>,
        size: Option<u64>,
    },
    File {
        /// File name.
        name: String,
        /// Text sent along with the file, if any.
        caption: Option<String>,
        mime: Option<String>,
        size: Option<u64>,
        /// Opaque string for `download_media`.
        source_json: String,
    },
    /// A voice message, also used for plain audio files.
    Voice {
        duration_ms: u64,
        /// Loudness samples, each from 0 to 1024.
        waveform: Vec<u16>,
        /// True for a recorded voice message, false for a plain audio file.
        is_voice_message: bool,
        /// File name.
        name: String,
        /// Opaque string for `download_media`.
        source_json: String,
        mime: Option<String>,
    },
    Video {
        /// File name.
        name: String,
        /// Text sent along with the video, if any.
        caption: Option<String>,
        duration_ms: Option<u64>,
        width: Option<u32>,
        height: Option<u32>,
        size: Option<u64>,
        mime: Option<String>,
        /// Opaque string for `download_media`.
        source_json: String,
    },
    /// The message was deleted.
    Redacted,
    /// The message cannot be read on this device (yet).
    UnableToDecrypt,
    /// A kind of message this app does not show.
    Unsupported {
        kind: String,
    },
}

/// One emoji reaction under a message.
#[derive(Debug, Clone, PartialEq)]
pub struct Reaction {
    pub key: String,
    pub count: u32,
    pub by_me: bool,
}

/// Where a message is on its way to the server.
#[derive(Debug, Clone, PartialEq)]
pub enum SendState {
    Sending,
    Sent,
    Failed { reason: String },
}

/// The message another message answers to.
#[derive(Debug, Clone, PartialEq)]
pub struct ReplyPreview {
    pub event_id: String,
    pub sender_name: String,
    pub text: String,
}

/// A short-lived message from someone in a room: sent device to device,
/// end-to-end encrypted, never stored in the room. See
/// [`send_signal`](crate::WrenCore::send_signal).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Signal {
    pub room_id: String,
    /// Checked: the message was encrypted by a device of this person, and
    /// they are in the room.
    pub sender_id: String,
    pub sender_device: String,
    pub event_type: String,
    /// What was sent, as JSON text.
    pub content_json: String,
}

/// A custom app event stored in a room (Tasks, Calendar, Docs data).
#[derive(Debug, Clone, PartialEq)]
pub struct AppEvent {
    pub event_id: String,
    pub sender_id: String,
    pub timestamp_ms: i64,
    pub event_type: String,
    /// The event content as JSON text, exactly as it was sent.
    pub content_json: String,
}

/// A live change of app data in a room.
#[derive(Debug, Clone, PartialEq)]
pub enum AppEventUpdate {
    /// A new app event arrived.
    Added(AppEvent),
    /// An event of the room was deleted. Drop it if you hold it.
    Redacted { event_id: String },
}

/// Is the recovery key set up?
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecoveryState {
    /// Not known yet (still loading).
    Unknown,
    /// No recovery key exists for this account.
    Disabled,
    /// Recovery is set up and this device has everything.
    Enabled,
    /// Recovery exists but this device still misses secrets. Ask for the
    /// recovery key.
    Incomplete,
}

/// Is this device trusted by the user's own account?
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VerificationState {
    Unknown,
    Verified,
    Unverified,
}

/// One step of a device check (emoji compare).
#[derive(Debug, Clone, PartialEq)]
pub enum VerificationEvent {
    /// Another device asks to be checked. Answer with `accept_verification`
    /// or `cancel_verification`.
    Requested {
        flow_id: String,
        from_device: String,
    },
    /// Show these emojis. If they match on both devices call
    /// `confirm_emojis`, else `cancel_verification`.
    Emojis {
        flow_id: String,
        emojis: Vec<VerificationEmoji>,
    },
    /// The check worked.
    Done { flow_id: String },
    /// The check was stopped.
    Cancelled { flow_id: String, reason: String },
}

/// One of the seven emojis of a device check.
#[derive(Debug, Clone, PartialEq)]
pub struct VerificationEmoji {
    pub symbol: String,
    pub description: String,
}

/// A short-lived token that proves to other services who the user is.
#[derive(Debug, Clone, PartialEq)]
pub struct OpenIdToken {
    pub access_token: String,
    pub token_type: String,
    pub matrix_server_name: String,
    pub expires_in_secs: u64,
}

/// What a device needs to join the call of a room: where the call server
/// is and a token that lets this user in. The token is good for about an
/// hour; ask for a new ticket for every call.
#[derive(Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct CallTicket {
    /// Address of the call (LiveKit) server, for example `wss://call.example.org`.
    pub url: String,
    /// The pass for this user and this room. Keep it out of logs.
    pub token: String,
}

impl std::fmt::Debug for CallTicket {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // Never print the token.
        f.debug_struct("CallTicket")
            .field("url", &self.url)
            .field("token", &"<hidden>")
            .finish()
    }
}
