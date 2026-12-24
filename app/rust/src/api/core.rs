//! The Matrix side of Wren for the Flutter app: sign-in, rooms, messages,
//! app data, recovery and device checks. A thin layer over `wren-core`.

use std::path::PathBuf;
use std::sync::RwLock;

use flutter_rust_bridge::{frb, DartFnFuture};
use futures::StreamExt;
pub use wren_core::{
    Account, AppEvent, AppEventUpdate, LoginMethods, Signal, Member, MessageContent, MessageItem, MessagePreview, OpenIdToken,
    Reaction, RecoveryState, ReplyPreview, RoomSummary, SendState, SsoProvider, SyncState, TimelineEntry, UserProfile,
    VerificationEmoji, VerificationEvent, VerificationState,
};
use wren_core::{CoreConfig, WrenCore, WrenError, WrenStream};

use crate::frb_generated::{SseEncode, StreamSink};

/// The running core and the folder it was started on.
static CORE: RwLock<Option<(PathBuf, WrenCore)>> = RwLock::new(None);

fn current() -> Option<WrenCore> {
    CORE.read().ok().and_then(|c| c.as_ref().map(|(_, core)| core.clone()))
}

/// A problem, with a message a normal person can read.
#[derive(Debug, Clone)]
pub struct Failure {
    /// A short machine name, like "WrongCredentials" or "Network".
    pub kind: String,
    pub message: String,
}

impl From<WrenError> for Failure {
    fn from(e: WrenError) -> Self {
        let debug = format!("{e:?}");
        let kind = debug.split(|c: char| !c.is_alphanumeric()).next().unwrap_or("Other").to_owned();
        Failure { kind, message: e.to_string() }
    }
}

type Res<T> = Result<T, Failure>;

pub(crate) fn core() -> Res<WrenCore> {
    current().ok_or(Failure { kind: "NotStarted".into(), message: "The app is still starting. Try again in a moment.".into() })
}

/// The data folder the running core was started on.
pub(crate) fn core_dir() -> Option<PathBuf> {
    CORE.read().ok().and_then(|c| c.as_ref().map(|(dir, _)| dir.clone()))
}

/// Sends every item of a stream to Dart until Dart stops listening.
fn pump<T>(mut stream: WrenStream<T>, sink: StreamSink<T>)
where
    T: SseEncode + Send + 'static,
{
    flutter_rust_bridge::spawn(async move {
        while let Some(item) = stream.next().await {
            if sink.add(item).is_err() {
                break;
            }
        }
    });
}

/// Like `pump`, for a stream whose items are changed on the way to Dart.
pub(crate) fn pump_map<T, U>(mut stream: WrenStream<T>, sink: StreamSink<U>, change: impl Fn(T) -> U + Send + 'static)
where
    T: Send + 'static,
    U: SseEncode + Send + 'static,
{
    flutter_rust_bridge::spawn(async move {
        while let Some(item) = stream.next().await {
            if sink.add(change(item)).is_err() {
                break;
            }
        }
    });
}

// ---------------------------------------------------------------- start, sign-in

/// Call at app start. `data_dir` is where this device keeps its data.
///
/// Calling it again with the same folder does nothing. With another folder
/// it stops the running core first and starts on the new one (another
/// account on the same computer).
pub async fn core_start(data_dir: String, device_name: String) -> Res<()> {
    let dir = PathBuf::from(data_dir);
    let old = {
        let guard = CORE.read().map_err(|_| Failure { kind: "Other".into(), message: "The app could not start.".into() })?;
        match guard.as_ref() {
            Some((running, _)) if *running == dir => return Ok(()),
            Some((_, core)) => Some(core.clone()),
            None => None,
        }
    };
    if let Some(old) = old {
        old.shutdown().await;
    }
    // The sign-in is kept in the vault of the app folder (the one above the
    // core's folder), with the key in the system keychain.
    let vault_dir = dir.parent().map(PathBuf::from).unwrap_or_else(|| dir.clone());
    let vault = tokio::task::spawn_blocking(move || super::vault::vault_at(&vault_dir))
        .await
        .map_err(|_| Failure { kind: "Other".into(), message: "The app could not start.".into() })??;
    let secrets = std::sync::Arc::new(super::vault::VaultSecretStore::new(vault, &dir));
    let core = WrenCore::with_secret_store(CoreConfig { data_dir: dir.clone(), device_name }, secrets)?;
    if let Ok(mut guard) = CORE.write() {
        *guard = Some((dir, core));
    }
    Ok(())
}

/// Brings back the last session on this device, if there is one.
pub async fn restore() -> Res<Option<Account>> {
    Ok(core()?.restore().await?)
}

#[frb(sync)]
pub fn account() -> Option<Account> {
    current().and_then(|c| c.account())
}

pub async fn login_methods(homeserver: String) -> Res<LoginMethods> {
    Ok(core()?.login_methods(&homeserver).await?)
}

pub async fn login_password(homeserver: String, username: String, password: String) -> Res<Account> {
    Ok(core()?.login_password(&homeserver, &username, &password).await?)
}

pub async fn register_with_token(homeserver: String, username: String, password: String, registration_token: String) -> Res<Account> {
    Ok(core()?.register_with_token(&homeserver, &username, &password, &registration_token).await?)
}

/// Sign in through the team's sign-in page. `open_url` gets the address to
/// open in the browser.
pub async fn sso_login(
    homeserver: String,
    idp_id: Option<String>,
    open_url: impl Fn(String) -> DartFnFuture<()> + Send + Sync + 'static,
) -> Res<Account> {
    let open = move |url: String| {
        flutter_rust_bridge::spawn(async move {
            open_url(url).await;
        });
    };
    Ok(core()?.sso_login(&homeserver, idp_id, open).await?)
}

/// Signs out. Nothing of the account stays on this device: the core
/// deletes its data and the search index, and the key of the index leaves
/// the vault.
pub async fn logout() -> Res<()> {
    let result = core()?.logout().await;
    if let Some(dir) = core_dir() {
        super::index::forget_index_key(&dir).await;
    }
    Ok(result?)
}

/// Stops syncing and closes the data folder. `core_start` starts it again.
pub async fn shutdown() {
    let old = CORE.write().ok().and_then(|mut guard| guard.take());
    if let Some((_, core)) = old {
        core.shutdown().await;
    }
}

pub async fn watch_sync_state(sink: StreamSink<SyncState>) -> Res<()> {
    pump(core()?.sync_state(), sink);
    Ok(())
}

// ---------------------------------------------------------------- rooms

pub async fn watch_rooms(sink: StreamSink<Vec<RoomSummary>>) -> Res<()> {
    pump(core()?.watch_rooms(), sink);
    Ok(())
}

pub async fn create_room(name: String, invite_user_ids: Vec<String>, room_type: Option<String>) -> Res<String> {
    Ok(core()?.create_room(&name, invite_user_ids, room_type).await?)
}

pub async fn create_dm(user_id: String) -> Res<String> {
    Ok(core()?.create_dm(&user_id).await?)
}

/// Opens the room the whole team shares under `#<alias_localpart>:<server>`:
/// joins it, or makes it (encrypted) when it is not there yet. Returns its id.
pub async fn open_shared_room(alias_localpart: String, name: String, room_type: Option<String>) -> Res<String> {
    Ok(core()?.open_shared_room(&alias_localpart, &name, room_type).await?)
}

/// Where the call server is, and a pass for this person into a room's call.
pub struct CallPass {
    pub url: String,
    pub token: String,
}

/// Ask again for every call: the pass stops working after about an hour.
pub async fn call_ticket(room_id: String) -> Res<CallPass> {
    let ticket = core()?.call_ticket(&room_id).await?;
    Ok(CallPass { url: ticket.url, token: ticket.token })
}

pub async fn join_room(room_id_or_alias: String) -> Res<String> {
    Ok(core()?.join_room(&room_id_or_alias).await?)
}

pub async fn accept_invite(room_id: String) -> Res<()> {
    Ok(core()?.accept_invite(&room_id).await?)
}

pub async fn leave_room(room_id: String) -> Res<()> {
    Ok(core()?.leave_room(&room_id).await?)
}

pub async fn invite(room_id: String, user_id: String) -> Res<()> {
    Ok(core()?.invite(&room_id, &user_id).await?)
}

/// Takes someone out of a room, or takes back their invite.
pub async fn remove_member(room_id: String, user_id: String) -> Res<()> {
    Ok(core()?.remove_member(&room_id, &user_id).await?)
}

pub async fn room_members(room_id: String) -> Res<Vec<Member>> {
    Ok(core()?.room_members(&room_id).await?)
}

pub async fn search_users(term: String, limit: u32) -> Res<Vec<UserProfile>> {
    Ok(core()?.search_users(&term, limit).await?)
}

pub async fn set_display_name(name: String) -> Res<()> {
    Ok(core()?.set_display_name(&name).await?)
}

pub async fn request_openid_token() -> Res<OpenIdToken> {
    Ok(core()?.request_openid_token().await?)
}

// ---------------------------------------------------------------- messages

pub async fn watch_timeline(room_id: String, sink: StreamSink<Vec<TimelineEntry>>) -> Res<()> {
    pump(core()?.watch_timeline(&room_id).await?, sink);
    Ok(())
}

/// Loads older messages. False when there are no more.
pub async fn paginate_back(room_id: String, count: u16) -> Res<bool> {
    Ok(core()?.paginate_back(&room_id, count).await?)
}

/// Loads older messages until one message is in the timeline, so the app
/// can scroll to it. `message_id` is the event id of the message or its
/// `MessageItem::id`. False: it was deleted, or it is too far back.
pub async fn load_until(room_id: String, message_id: String) -> Res<bool> {
    Ok(core()?.load_until(&room_id, &message_id).await?)
}

/// Lets the older messages go that `load_until` loaded into a chat. Call it
/// when the person leaves that chat. True: the chat was long; its
/// `watch_timeline` streams have ended, so watch again for the short list.
/// False: nothing to do.
pub async fn shorten_timeline(room_id: String) -> Res<bool> {
    Ok(core()?.shorten_timeline(&room_id).await?)
}

pub async fn send_text(room_id: String, body: String) -> Res<()> {
    Ok(core()?.send_text(&room_id, &body).await?)
}

pub async fn send_reply(room_id: String, reply_to_event_id: String, body: String) -> Res<()> {
    Ok(core()?.send_reply(&room_id, &reply_to_event_id, &body).await?)
}

pub async fn edit_text(room_id: String, item_id: String, new_body: String) -> Res<()> {
    Ok(core()?.edit_text(&room_id, &item_id, &new_body).await?)
}

pub async fn redact(room_id: String, item_id: String, reason: Option<String>) -> Res<()> {
    Ok(core()?.redact(&room_id, &item_id, reason).await?)
}

pub async fn toggle_reaction(room_id: String, item_id: String, key: String) -> Res<()> {
    Ok(core()?.toggle_reaction(&room_id, &item_id, &key).await?)
}

pub async fn send_file(room_id: String, path: String, caption: Option<String>) -> Res<()> {
    Ok(core()?.send_file(&room_id, &path, caption).await?)
}

pub async fn send_voice(room_id: String, path: String, duration_ms: u64, waveform: Vec<u16>) -> Res<()> {
    Ok(core()?.send_voice(&room_id, &path, duration_ms, waveform).await?)
}

/// Downloads and decrypts a file. Returns where it is on disk.
pub async fn download_media(source_json: String, file_name_hint: Option<String>) -> Res<String> {
    Ok(core()?.download_media(&source_json, file_name_hint).await?)
}

pub async fn mark_read(room_id: String) -> Res<()> {
    Ok(core()?.mark_read(&room_id).await?)
}

pub async fn set_typing(room_id: String, typing: bool) -> Res<()> {
    Ok(core()?.set_typing(&room_id, typing).await?)
}

pub async fn watch_typing(room_id: String, sink: StreamSink<Vec<String>>) -> Res<()> {
    pump(core()?.watch_typing(&room_id).await?, sink);
    Ok(())
}

// ---------------------------------------------------------------- app data (tasks, calendar, docs...)

/// The prefix of every Wren event type, like "app.wren".
#[frb(sync)]
pub fn app_namespace() -> String {
    wren_core::NS.to_owned()
}

pub async fn send_app_event(room_id: String, event_type: String, content_json: String) -> Res<String> {
    Ok(core()?.send_app_event(&room_id, &event_type, &content_json).await?)
}

pub async fn load_app_events(room_id: String, type_prefix: String) -> Res<Vec<AppEvent>> {
    Ok(core()?.load_app_events(&room_id, &type_prefix).await?)
}

pub async fn watch_app_events(room_id: String, type_prefix: String, sink: StreamSink<AppEventUpdate>) -> Res<()> {
    pump(core()?.watch_app_event_updates(&room_id, &type_prefix).await?, sink);
    Ok(())
}

pub async fn redact_event(room_id: String, event_id: String) -> Res<()> {
    Ok(core()?.redact_event(&room_id, &event_id).await?)
}

// ---------------------------------------------------------------- signals and wiping

/// A short encrypted message to the devices of a room's people (like where
/// my cursor is). Not stored in the room. Returns how many devices got it.
pub async fn send_signal(room_id: String, event_type: String, content_json: String) -> Res<u32> {
    Ok(core()?.send_signal(&room_id, &event_type, &content_json).await?)
}

pub async fn watch_signals(room_id: String, type_prefix: String, sink: StreamSink<Signal>) -> Res<()> {
    pump(core()?.watch_signals(&room_id, &type_prefix).await?, sink);
    Ok(())
}

/// Rooms of these types are wiped from this device once I am out of them.
/// Returns the ones wiped right away.
pub async fn forget_rooms_when_left(room_types: Vec<String>) -> Res<Vec<String>> {
    Ok(core()?.forget_rooms_when_left(room_types).await?)
}

// ---------------------------------------------------------------- recovery and device checks

/// Turns on backup and returns the new recovery key. Show it once.
pub async fn enable_recovery() -> Res<String> {
    Ok(core()?.enable_recovery().await?)
}

pub async fn recover(recovery_key: String) -> Res<()> {
    Ok(core()?.recover(&recovery_key).await?)
}

pub async fn watch_recovery_state(sink: StreamSink<RecoveryState>) -> Res<()> {
    pump(core()?.recovery_state(), sink);
    Ok(())
}

pub async fn watch_verification_state(sink: StreamSink<VerificationState>) -> Res<()> {
    pump(core()?.verification_state(), sink);
    Ok(())
}

pub async fn watch_verification_events(sink: StreamSink<VerificationEvent>) -> Res<()> {
    pump(core()?.verification_events(), sink);
    Ok(())
}

/// Asks the person's other devices to check this one. Returns the flow id.
pub async fn request_self_verification() -> Res<String> {
    Ok(core()?.request_self_verification().await?)
}

pub async fn accept_verification(flow_id: String) -> Res<()> {
    Ok(core()?.accept_verification(&flow_id).await?)
}

pub async fn confirm_emojis(flow_id: String) -> Res<()> {
    Ok(core()?.confirm_emojis(&flow_id).await?)
}

pub async fn cancel_verification(flow_id: String) -> Res<()> {
    Ok(core()?.cancel_verification(&flow_id).await?)
}

// ---------------------------------------------------------------- the same types, for Dart

#[frb(mirror(Account))]
pub struct _Account {
    pub user_id: String,
    pub display_name: Option<String>,
    pub device_id: String,
    pub homeserver: String,
}

#[frb(mirror(LoginMethods))]
pub struct _LoginMethods {
    pub password: bool,
    pub sso: bool,
    pub sso_providers: Vec<SsoProvider>,
}

#[frb(mirror(SsoProvider))]
pub struct _SsoProvider {
    pub id: String,
    pub name: String,
}

#[frb(mirror(SyncState))]
pub enum _SyncState {
    Idle,
    Running,
    Offline,
    Error(String),
}

#[frb(mirror(RoomSummary))]
pub struct _RoomSummary {
    pub id: String,
    pub name: String,
    pub room_type: Option<String>,
    pub is_direct: bool,
    pub dm_user_id: Option<String>,
    pub is_encrypted: bool,
    pub is_invite: bool,
    pub joined_members: u64,
    pub unread_messages: u64,
    pub unread_mentions: u64,
    pub last_message: Option<MessagePreview>,
    pub avatar_mxc: Option<String>,
}

#[frb(mirror(MessagePreview))]
pub struct _MessagePreview {
    pub sender_id: String,
    pub sender_name: String,
    pub text: String,
    pub timestamp_ms: i64,
}

#[frb(mirror(Member))]
pub struct _Member {
    pub user_id: String,
    pub display_name: Option<String>,
    pub avatar_mxc: Option<String>,
    pub is_joined: bool,
    pub is_invited: bool,
    pub power_level: i64,
}

#[frb(mirror(UserProfile))]
pub struct _UserProfile {
    pub user_id: String,
    pub display_name: Option<String>,
    pub avatar_mxc: Option<String>,
}

#[frb(mirror(TimelineEntry))]
pub enum _TimelineEntry {
    Message(MessageItem),
    DayDivider { timestamp_ms: i64 },
    ReadMarker,
    Notice { id: String, text: String, timestamp_ms: i64 },
}

#[frb(mirror(MessageItem))]
pub struct _MessageItem {
    pub id: String,
    pub event_id: Option<String>,
    pub sender_id: String,
    pub sender_name: String,
    pub timestamp_ms: i64,
    pub is_own: bool,
    pub content: MessageContent,
    pub reactions: Vec<Reaction>,
    pub send_state: SendState,
    pub is_edited: bool,
    pub read_by: Vec<String>,
    pub reply_to: Option<ReplyPreview>,
}

#[frb(mirror(MessageContent))]
pub enum _MessageContent {
    Text { body: String, html: Option<String> },
    Emote { body: String },
    Image { name: String, caption: Option<String>, mxc_or_source_json: String, width: Option<u32>, height: Option<u32>, size: Option<u64> },
    File { name: String, caption: Option<String>, mime: Option<String>, size: Option<u64>, source_json: String },
    Voice { duration_ms: u64, waveform: Vec<u16>, is_voice_message: bool, name: String, source_json: String, mime: Option<String> },
    Video {
        name: String,
        caption: Option<String>,
        duration_ms: Option<u64>,
        width: Option<u32>,
        height: Option<u32>,
        size: Option<u64>,
        mime: Option<String>,
        source_json: String,
    },
    Redacted,
    UnableToDecrypt,
    Unsupported { kind: String },
}

#[frb(mirror(Reaction))]
pub struct _Reaction {
    pub key: String,
    pub count: u32,
    pub by_me: bool,
}

#[frb(mirror(SendState))]
pub enum _SendState {
    Sending,
    Sent,
    Failed { reason: String },
}

#[frb(mirror(ReplyPreview))]
pub struct _ReplyPreview {
    pub event_id: String,
    pub sender_name: String,
    pub text: String,
}

#[frb(mirror(AppEvent))]
pub struct _AppEvent {
    pub event_id: String,
    pub sender_id: String,
    pub timestamp_ms: i64,
    pub event_type: String,
    pub content_json: String,
}

#[frb(mirror(Signal))]
pub struct _Signal {
    pub room_id: String,
    pub sender_id: String,
    pub sender_device: String,
    pub event_type: String,
    pub content_json: String,
}

#[frb(mirror(AppEventUpdate))]
pub enum _AppEventUpdate {
    Added(AppEvent),
    Redacted { event_id: String },
}

#[frb(mirror(RecoveryState))]
pub enum _RecoveryState {
    Unknown,
    Disabled,
    Enabled,
    Incomplete,
}

#[frb(mirror(VerificationState))]
pub enum _VerificationState {
    Unknown,
    Verified,
    Unverified,
}

#[frb(mirror(VerificationEvent))]
pub enum _VerificationEvent {
    Requested { flow_id: String, from_device: String },
    Emojis { flow_id: String, emojis: Vec<VerificationEmoji> },
    Done { flow_id: String },
    Cancelled { flow_id: String, reason: String },
}

#[frb(mirror(VerificationEmoji))]
pub struct _VerificationEmoji {
    pub symbol: String,
    pub description: String,
}

#[frb(mirror(OpenIdToken))]
pub struct _OpenIdToken {
    pub access_token: String,
    pub token_type: String,
    pub matrix_server_name: String,
    pub expires_in_secs: u64,
}
