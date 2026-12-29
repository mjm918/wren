//! Room list, room actions, people.

use std::{
    collections::{BTreeSet, HashSet},
    sync::{Arc, Mutex as StdMutex},
    time::{Duration, Instant},
};

use futures::{pin_mut, FutureExt, StreamExt};
use matrix_sdk::{
    ruma::{
        api::{
            client::room::{
                create_room::v3::{CreationContent, Request as CreateRoomRequest, RoomPreset},
                Visibility,
            },
            error::ErrorKind,
        },
        assign,
        events::{
            room::{
                canonical_alias::RoomCanonicalAliasEventContent,
                encryption::RoomEncryptionEventContent,
                history_visibility::{HistoryVisibility, RoomHistoryVisibilityEventContent},
                join_rules::{JoinRule, RoomJoinRulesEventContent},
            },
            InitialStateEvent,
        },
        room::RoomType,
        serde::Raw,
        OwnedRoomId, OwnedUserId, RoomAliasId, RoomId, RoomOrAliasId, UserId,
    },
    Room, RoomMemberships, RoomState,
};
use matrix_sdk_ui::{
    eyeball_im::Vector,
    room_list_service::{
        filters::{new_filter_all, new_filter_deduplicate_versions, new_filter_non_left},
        RoomListItem, RoomListLoadingState,
    },
    timeline::{LatestEventValue, RoomExt},
};
use tokio::sync::watch;
use tokio_stream::wrappers::WatchStream;

use crate::{
    convert::{display_name_of, millis, preview_text},
    core::{Channels, Session},
    error::{Result, WrenError},
    types::*,
    WrenCore, WrenStream,
};

/// How long a call waits for the first sync when it asks for a room that is
/// not known yet.
const FIRST_SYNC_WAIT: Duration = Duration::from_secs(20);

/// Tuwunel looks whether an address is free and takes it in two steps. When
/// two people ask for the same new address at the same moment, both can be
/// told "yes", and the address stays with the last one. This long after our
/// "yes" that is over, and looking again tells which room it is. (Measured
/// on a busy server: 10 ms at most.)
const ADDRESS_SETTLE: Duration = Duration::from_millis(250);

/// More rooms than anyone has; the room list is never cut short.
const ROOM_LIST_PAGE_SIZE: usize = 100_000;

impl WrenCore {
    /// The room list, most recent activity first. Emits the whole list again
    /// every time something changes; the current list comes first.
    pub fn watch_rooms(&self) -> WrenStream<Vec<RoomSummary>> {
        Box::pin(WatchStream::new(self.inner.channels.rooms.subscribe()))
    }

    /// Make a private, invite-only, end-to-end encrypted room. Returns its id.
    ///
    /// `room_type` is written as `type` into the room's create event (for
    /// example a task list or a calendar room).
    pub async fn create_room(
        &self,
        name: &str,
        invite_user_ids: Vec<String>,
        room_type: Option<String>,
    ) -> Result<String> {
        crate::boxed(async move {
            let session = self.session()?;
            let invite = invite_user_ids
                .iter()
                .map(|id| parse_user_id(id))
                .collect::<Result<Vec<OwnedUserId>>>()?;

            let mut request = assign!(CreateRoomRequest::new(), {
                invite,
                preset: Some(RoomPreset::PrivateChat),
                visibility: Visibility::Private,
                initial_state: vec![encryption_state_event()],
            });
            let name = name.trim();
            if !name.is_empty() {
                request.name = Some(name.to_owned());
            }
            if let Some(room_type) = room_type.filter(|t| !t.is_empty()) {
                let mut creation_content = CreationContent::new();
                creation_content.room_type = Some(RoomType::from(room_type));
                request.creation_content = Some(Raw::new(&creation_content)?);
            }

            let room = session.client.create_room(request).await?;
            wait_until_synced(&session, room.room_id()).await;
            Ok(room.room_id().to_string())
        })
        .await
    }

    /// Open a room that the whole team shares, found by its address
    /// `#<alias_localpart>:<my server>`. Returns the room id.
    ///
    /// - Already in it: just returns the id.
    /// - It exists: joins it.
    /// - It does not exist: makes it, end-to-end encrypted, with that
    ///   address, `name`, and `room_type` as its type. Anyone on this server
    ///   can join it by the address ("public" join rule; the room is not put
    ///   in the server's room directory). History is "shared".
    ///
    /// Two people opening the same new address at the same moment end up in
    /// the same room: the one who loses the race joins the winner's room.
    ///
    /// Note: in an encrypted room a person who joins later cannot read what
    /// was sent before they joined.
    pub async fn open_shared_room(
        &self,
        alias_localpart: &str,
        name: &str,
        room_type: Option<String>,
    ) -> Result<String> {
        crate::boxed(async move {
            let session = self.session()?;
            let localpart = shared_room_localpart(alias_localpart)?;
            let alias =
                RoomAliasId::parse(format!("#{localpart}:{}", session.user_id.server_name()))
                    .map_err(|_| WrenError::invalid("this cannot be used as a room address"))?;

            // One at a time, so two quick calls never make two rooms.
            let _guard = session.shared_room_lock.lock().await;

            if let Some(room_id) = session.known_shared_room(&alias) {
                return Ok(room_id.to_string());
            }

            // Where does the address point? Only the server knows for sure.
            match session.client.resolve_room_alias(&alias).await {
                Ok(found) => {
                    let joined = session
                        .client
                        .get_room(&found.room_id)
                        .is_some_and(|room| room.state() == RoomState::Joined);
                    if joined {
                        session.remember_shared_room(&alias, &found.room_id).await;
                        return Ok(found.room_id.to_string());
                    }
                    return session.join_shared_room(&alias, None).await;
                }
                Err(error) if error.client_api_error_kind() == Some(&ErrorKind::NotFound) => {}
                Err(error) => {
                    // No answer (offline?): the room the server named for
                    // this address last time, if we are still in it. Not a
                    // room that only says it has the address: anyone can
                    // make a room say that.
                    if let Some(room_id) = session.saved_shared_room(&alias).await {
                        return Ok(room_id.to_string());
                    }
                    return Err(error.into());
                }
            }

            // Nobody made it yet: make it.
            //
            // The room is made without the address, and the address is put
            // on it in a second step. Asking the server to do both at once
            // looks simpler, but the server (Tuwunel) then checks "is the
            // address free?" long before it takes it, so two people who
            // open a new address at the same moment would each get a room
            // of their own. Taking the address is a quick step: nearly
            // always one of the two wins, and the other is told "taken".
            // For the rest see [ADDRESS_SETTLE].
            let mut request = assign!(CreateRoomRequest::new(), {
                preset: Some(RoomPreset::PublicChat),
                visibility: Visibility::Private,
                initial_state: vec![
                    encryption_state_event(),
                    InitialStateEvent::with_empty_state_key(RoomJoinRulesEventContent::new(
                        JoinRule::Public,
                    ))
                    .to_raw_any(),
                    InitialStateEvent::with_empty_state_key(RoomHistoryVisibilityEventContent::new(
                        HistoryVisibility::Shared,
                    ))
                    .to_raw_any(),
                ],
            });
            let name = name.trim();
            if !name.is_empty() {
                request.name = Some(name.to_owned());
            }
            if let Some(room_type) = room_type.filter(|t| !t.is_empty()) {
                let mut creation_content = CreationContent::new();
                creation_content.room_type = Some(RoomType::from(room_type));
                request.creation_content = Some(Raw::new(&creation_content)?);
            }
            let room = session.client.create_room(request).await?;

            let taken = session
                .client
                .create_room_alias(&alias, room.room_id())
                .await;
            let taken_at = Instant::now();
            // Whatever the answer was: the room the address points to now
            // is the shared room.
            let winner = session.client.resolve_room_alias(&alias).await;
            match (taken, winner) {
                (_, Ok(found)) if found.room_id == room.room_id() => {}
                (_, Ok(_)) => {
                    // Somebody else was a moment faster. Drop our room and
                    // join theirs.
                    tracing::debug!(%alias, "the shared room was just made by someone else");
                    discard_room(&room).await;
                    return session.join_shared_room(&alias, Some(taken_at)).await;
                }
                (Err(error), Err(_)) => {
                    discard_room(&room).await;
                    return Err(error.into());
                }
                (Ok(()), Err(error)) => {
                    // The address was taken for our room but could not be
                    // read back (network?). Keep the room.
                    tracing::debug!(%error, "could not read the new room address back");
                }
            }

            // Show the address in the room itself. Not vital: the address
            // works without it.
            let mut shown = RoomCanonicalAliasEventContent::new();
            shown.alias = Some(alias.clone());
            if let Err(error) = room.send_state_event(shown).await {
                tracing::warn!(%error, "could not show the address in the shared room");
            }

            wait_until_synced(&session, room.room_id()).await;
            session
                .settle_shared_room(&alias, room, Some(taken_at))
                .await
        })
        .await
    }

    /// Open the direct chat with a person. Uses the one that already exists,
    /// else makes a new encrypted one and invites them. Returns the room id.
    pub async fn create_dm(&self, user_id: &str) -> Result<String> {
        crate::boxed(async move {
            let session = self.session()?;
            let user_id = parse_user_id(user_id)?;
            if user_id == session.user_id {
                return Err(WrenError::invalid("you cannot start a chat with yourself"));
            }

            // One at a time, so two quick taps never make two rooms.
            let _guard = session.dm_lock.lock().await;

            if let Some(room_id) = session.known_dm(&user_id) {
                return Ok(room_id.to_string());
            }
            if let Some(room) = session.client.get_dm_room(&user_id) {
                session.remember_dm(&user_id, room.room_id());
                return Ok(room.room_id().to_string());
            }
            // They already invited us to a direct chat: take that one.
            for room in session.client.invited_rooms() {
                if !room.is_direct().await.unwrap_or(false) {
                    continue;
                }
                let Ok(invite) = room.invite_details().await else {
                    continue;
                };
                if invite.inviter_id == user_id {
                    room.join().await?;
                    session.remember_dm(&user_id, room.room_id());
                    return Ok(room.room_id().to_string());
                }
            }

            let room = session.client.create_dm(&user_id).await?;
            session.remember_dm(&user_id, room.room_id());
            wait_until_synced(&session, room.room_id()).await;
            Ok(room.room_id().to_string())
        })
        .await
    }

    /// Join a room by id (`!abc:server`) or alias (`#name:server`). Returns
    /// the room id.
    pub async fn join_room(&self, room_id_or_alias: &str) -> Result<String> {
        crate::boxed(async move {
            let session = self.session()?;
            let target = <&RoomOrAliasId>::try_from(room_id_or_alias.trim())
                .map_err(|_| WrenError::invalid("this is not a room id or room address"))?;
            let room = session.client.join_room_by_id_or_alias(target, &[]).await?;
            wait_until_synced(&session, room.room_id()).await;
            Ok(room.room_id().to_string())
        })
        .await
    }

    /// Say yes to an invite.
    pub async fn accept_invite(&self, room_id: &str) -> Result<()> {
        crate::boxed(async move {
            let session = self.session()?;
            let room_id = parse_room_id(room_id)?;
            session.client.join_room_by_id(&room_id).await?;
            wait_until_synced(&session, &room_id).await;
            Ok(())
        })
        .await
    }

    /// Leave a room, or say no to an invite.
    pub async fn leave_room(&self, room_id: &str) -> Result<()> {
        crate::boxed(async move {
            let session = self.session()?;
            let room = session.room(room_id).await?;
            room.leave().await?;
            session.timelines.lock().await.remove(room.room_id());
            session.forget_dm_room(room.room_id());
            forget_if_wanted(&room, &session.forget_types).await;
            Ok(())
        })
        .await
    }

    /// Rooms of these types are wiped from this device as soon as I am out
    /// of them, because someone took me out or because I left: everything of
    /// theirs in the local store goes, and the server is told to forget them
    /// for me, so it no longer gives me their history.
    ///
    /// Call once after signing in. Also wipes such rooms I am already out
    /// of, and returns their ids.
    pub async fn forget_rooms_when_left(&self, room_types: Vec<String>) -> Result<Vec<String>> {
        crate::boxed(async move {
            let session = self.session()?;
            if let Ok(mut types) = session.forget_types.lock() {
                *types = room_types.into_iter().filter(|t| !t.is_empty()).collect();
            }
            if !session
                .forget_watch
                .swap(true, std::sync::atomic::Ordering::SeqCst)
            {
                let client = session.client.clone();
                let types = session.forget_types.clone();
                let mut updates = client.subscribe_to_all_room_updates();
                session.spawn(async move {
                    loop {
                        match updates.recv().await {
                            Ok(update) => {
                                for room_id in update.left.keys() {
                                    if let Some(room) = client.get_room(room_id) {
                                        forget_if_wanted(&room, &types).await;
                                    }
                                }
                            }
                            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {
                                for room in left_rooms(&client) {
                                    forget_if_wanted(&room, &types).await;
                                }
                            }
                            Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                        }
                    }
                });
            }
            let mut wiped = Vec::new();
            for room in left_rooms(&session.client) {
                if forget_if_wanted(&room, &session.forget_types).await {
                    wiped.push(room.room_id().to_string());
                }
            }
            Ok(wiped)
        })
        .await
    }

    /// Invite a person to a room.
    pub async fn invite(&self, room_id: &str, user_id: &str) -> Result<()> {
        crate::boxed(async move {
            let session = self.session()?;
            let room = session.room(room_id).await?;
            let user_id = parse_user_id(user_id)?;
            room.invite_user_by_id(&user_id).await?;
            Ok(())
        })
        .await
    }

    /// Takes someone out of a room (or takes back their invite). They keep
    /// what they already have on their devices, but they get nothing new:
    /// the next messages use new keys that are not shared with them.
    pub async fn remove_member(&self, room_id: &str, user_id: &str) -> Result<()> {
        crate::boxed(async move {
            let session = self.session()?;
            let room = session.room(room_id).await?;
            let user_id = parse_user_id(user_id)?;
            room.kick_user(&user_id, None).await?;
            Ok(())
        })
        .await
    }

    /// Everyone who is in a room or invited to it.
    pub async fn room_members(&self, room_id: &str) -> Result<Vec<Member>> {
        crate::boxed(async move {
            let session = self.session()?;
            let room = session.room(room_id).await?;
            let members = room
                .members(RoomMemberships::JOIN | RoomMemberships::INVITE)
                .await?;
            let mut out: Vec<Member> = members
                .iter()
                .map(|member| {
                    let membership = member.membership();
                    Member {
                        user_id: member.user_id().to_string(),
                        display_name: member.display_name().map(ToOwned::to_owned),
                        avatar_mxc: member.avatar_url().map(|url| url.to_string()),
                        is_joined: *membership
                            == matrix_sdk::ruma::events::room::member::MembershipState::Join,
                        is_invited: *membership
                            == matrix_sdk::ruma::events::room::member::MembershipState::Invite,
                        power_level: power_level_number(member.power_level()),
                    }
                })
                .collect();
            out.sort_by(|a, b| a.user_id.cmp(&b.user_id));
            Ok(out)
        })
        .await
    }

    /// Look for people in the server's user directory.
    pub async fn search_users(&self, term: &str, limit: u32) -> Result<Vec<UserProfile>> {
        crate::boxed(async move {
            let session = self.session()?;
            let limit = if limit == 0 { 10 } else { limit };
            let response = session
                .client
                .search_users(term.trim(), u64::from(limit))
                .await?;
            Ok(response
                .results
                .into_iter()
                .map(|user| UserProfile {
                    user_id: user.user_id.to_string(),
                    display_name: user.display_name,
                    avatar_mxc: user.avatar_url.map(|url| url.to_string()),
                })
                .collect())
        })
        .await
    }

    /// Change the name other people see.
    pub async fn set_display_name(&self, name: &str) -> Result<()> {
        crate::boxed(async move {
            let session = self.session()?;
            let name = name.trim();
            let value = (!name.is_empty()).then_some(name);
            session.client.account().set_display_name(value).await?;
            self.set_account_display_name(value.map(ToOwned::to_owned));
            Ok(())
        })
        .await
    }

    /// Ask the server for a short-lived token that proves who the user is to
    /// another service (used to get meeting tokens).
    pub async fn request_openid_token(&self) -> Result<OpenIdToken> {
        crate::boxed(async move {
            let session = self.session()?;
            let response = session.client.account().request_openid_token().await?;
            Ok(OpenIdToken {
                access_token: response.access_token,
                token_type: response.token_type.to_string(),
                matrix_server_name: response.matrix_server_name.to_string(),
                expires_in_secs: response.expires_in.as_secs(),
            })
        })
        .await
    }
}

impl Session {
    /// A room this user knows (joined, invited or left).
    ///
    /// Right after sign-in on a new device the first sync may still be on
    /// its way. Then this waits a moment for the rooms to arrive instead of
    /// saying "not found" too early.
    pub(crate) async fn room(&self, room_id: &str) -> Result<Room> {
        let room_id = parse_room_id(room_id)?;
        if let Some(room) = self.client.get_room(&room_id) {
            return Ok(room);
        }
        let mut ready = self.rooms_ready.subscribe();
        let _ = tokio::time::timeout(FIRST_SYNC_WAIT, ready.wait_for(|ready| *ready)).await;
        self.client
            .get_room(&room_id)
            .ok_or_else(|| WrenError::not_found("the room"))
    }

    fn known_shared_room(&self, alias: &RoomAliasId) -> Option<OwnedRoomId> {
        let room_id = self
            .shared_rooms
            .lock()
            .ok()?
            .get(alias.as_str())
            .cloned()?;
        let room = self.client.get_room(&room_id)?;
        (room.state() == RoomState::Joined).then_some(room_id)
    }

    /// Only for a room the server named for [alias] (or that we made with
    /// it). Kept on disk too, for [Self::saved_shared_room].
    async fn remember_shared_room(&self, alias: &RoomAliasId, room_id: &RoomId) {
        if let Ok(mut map) = self.shared_rooms.lock() {
            map.insert(alias.as_str().to_owned(), room_id.to_owned());
        }
        let key = shared_room_key(alias);
        if let Err(error) = self
            .client
            .state_store()
            .set_custom_value(&key, room_id.as_str().as_bytes().to_vec())
            .await
        {
            tracing::debug!(%error, "could not save the shared room");
        }
    }

    /// A room we are in that says this is its address.
    /// The room the server named for [alias] before, if we are still in it.
    async fn saved_shared_room(&self, alias: &RoomAliasId) -> Option<OwnedRoomId> {
        let bytes = self
            .client
            .state_store()
            .get_custom_value(&shared_room_key(alias))
            .await
            .ok()??;
        let room_id = RoomId::parse(String::from_utf8(bytes).ok()?).ok()?;
        let room = self.client.get_room(&room_id)?;
        (room.state() == RoomState::Joined).then_some(room_id)
    }

    /// Joins the room [alias] points to. [taken_at] as in
    /// [Self::settle_shared_room].
    async fn join_shared_room(
        &self,
        alias: &RoomAliasId,
        taken_at: Option<Instant>,
    ) -> Result<String> {
        let room = self.join_by_alias(alias).await?;
        self.settle_shared_room(alias, room, taken_at).await
    }

    async fn join_by_alias(&self, alias: &RoomAliasId) -> Result<Room> {
        let target: &RoomOrAliasId = alias.into();
        let room = self.client.join_room_by_id_or_alias(target, &[]).await?;
        wait_until_synced(self, room.room_id()).await;
        Ok(room)
    }

    /// The last step of opening a shared room we are in now: looks once more
    /// where [alias] points to, and goes there when that is another room.
    /// [taken_at]: when the address was asked for, if it was new just now;
    /// then this waits until it cannot move any more.
    async fn settle_shared_room(
        &self,
        alias: &RoomAliasId,
        mut room: Room,
        taken_at: Option<Instant>,
    ) -> Result<String> {
        if let Some(taken_at) = taken_at {
            tokio::time::sleep(ADDRESS_SETTLE.saturating_sub(taken_at.elapsed())).await;
        }
        match self.client.resolve_room_alias(alias).await {
            Ok(found) if found.room_id != room.room_id() => {
                tracing::debug!(%alias, "the address moved to the room of someone else");
                let theirs = self.join_by_alias(alias).await?;
                if theirs.room_id() != room.room_id() {
                    discard_room(&room).await;
                }
                room = theirs;
            }
            Ok(_) => {}
            // Nothing says that the room is wrong. Keep it.
            Err(error) => tracing::debug!(%error, "could not look at the room address again"),
        }
        self.remember_shared_room(alias, room.room_id()).await;
        Ok(room.room_id().to_string())
    }

    fn known_dm(&self, user_id: &UserId) -> Option<OwnedRoomId> {
        let room_id = self.dm_rooms.lock().ok()?.get(user_id).cloned()?;
        let room = self.client.get_room(&room_id)?;
        (room.state() == RoomState::Joined).then_some(room_id)
    }

    fn remember_dm(&self, user_id: &UserId, room_id: &RoomId) {
        if let Ok(mut map) = self.dm_rooms.lock() {
            map.insert(user_id.to_owned(), room_id.to_owned());
        }
    }

    fn forget_dm_room(&self, room_id: &RoomId) {
        if let Ok(mut map) = self.dm_rooms.lock() {
            map.retain(|_, known| known != room_id);
        }
    }
}

/// Get rid of a room that was made a moment ago and is not needed: leave
/// it. (Not `forget`: in matrix-sdk 0.20 the sync breaks for good when the
/// server mentions a forgotten room once more, which it does right after a
/// leave.)
async fn discard_room(room: &Room) {
    if let Err(error) = room.leave().await {
        tracing::warn!(%error, room_id = %room.room_id(), "could not leave a spare room");
    }
}

/// The name part of a shared room's address: `team` in `#team:example.org`.
/// A leading `#` is fine. Only simple characters, so the address is the same
/// for everybody.
fn shared_room_localpart(alias_localpart: &str) -> Result<&str> {
    let localpart = alias_localpart.trim();
    let localpart = localpart.strip_prefix('#').unwrap_or(localpart);
    let simple = !localpart.is_empty()
        && localpart.len() <= 100
        && localpart
            .chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || matches!(c, '.' | '_' | '-'));
    if simple {
        Ok(localpart)
    } else {
        Err(WrenError::invalid(
            "a room address may only have small letters, numbers, dots, dashes and underscores",
        ))
    }
}

pub(crate) fn parse_room_id(room_id: &str) -> Result<OwnedRoomId> {
    RoomId::parse(room_id.trim()).map_err(|_| WrenError::invalid("this is not a room id"))
}

pub(crate) fn parse_user_id(user_id: &str) -> Result<OwnedUserId> {
    UserId::parse(user_id.trim())
        .map_err(|_| WrenError::invalid(format!("\"{user_id}\" is not a user id")))
}

fn encryption_state_event() -> Raw<matrix_sdk::ruma::events::AnyInitialStateEvent> {
    InitialStateEvent::with_empty_state_key(RoomEncryptionEventContent::with_recommended_defaults())
        .to_raw_any()
}

fn power_level_number(level: matrix_sdk::ruma::events::room::power_levels::UserPowerLevel) -> i64 {
    use matrix_sdk::ruma::events::room::power_levels::UserPowerLevel;
    match level {
        UserPowerLevel::Int(value) => value.into(),
        // Room creators of newer room versions stand above every number.
        UserPowerLevel::Infinite => i64::MAX,
        _ => 0,
    }
}

/// Wait (a short while) until the sync knows the room, so the caller can use
/// it right away.
async fn wait_until_synced(session: &Session, room_id: &RoomId) {
    let wait = session.client.await_room_remote_echo(room_id);
    if tokio::time::timeout(Duration::from_secs(10), wait)
        .await
        .is_err()
    {
        tracing::debug!(%room_id, "room did not show up in sync in time");
    }
}

/// Flip `ready` to true once the first sync has brought all rooms. Ends by
/// itself when the session (the only receiver side that matters) is gone.
async fn watch_rooms_ready(
    mut state: RoomListLoadingState,
    mut loading: impl futures::Stream<Item = RoomListLoadingState> + Unpin,
    client: matrix_sdk::Client,
    ready: watch::Sender<bool>,
) {
    loop {
        if let RoomListLoadingState::Loaded {
            maximum_number_of_rooms,
        } = state
        {
            let expected = usize::try_from(maximum_number_of_rooms.unwrap_or(0)).unwrap_or(0);
            if client.rooms().len() >= expected {
                ready.send_replace(true);
                return;
            }
        }
        tokio::select! {
            next = loading.next() => match next {
                Some(next) => state = next,
                None => return,
            },
            // The list fills in steps; look again shortly.
            _ = tokio::time::sleep(Duration::from_millis(250)) => {}
            _ = ready.closed() => return,
        }
    }
}

/// Keep `channels.rooms` equal to the current room list.
pub(crate) fn spawn_room_list_task(session: &Arc<Session>, channels: Arc<Channels>) {
    let service = session.sync_service.room_list_service();
    let client = session.client.clone();
    let me = session.user_id.clone();
    let session_ready = session.rooms_ready.clone();
    session.spawn(async move {
        // Rooms whose "latest message" the SDK already keeps fresh for us.
        let mut with_preview: HashSet<OwnedRoomId> = HashSet::new();
        let room_list = match service.all_rooms().await {
            Ok(list) => list,
            Err(error) => {
                tracing::error!(%error, "could not open the room list");
                return;
            }
        };
        let loading = room_list.loading_state();
        tokio::spawn(watch_rooms_ready(
            loading.get(),
            loading,
            client.clone(),
            session_ready.clone(),
        ));
        let (stream, controller) = room_list.entries_with_dynamic_adapters(ROOM_LIST_PAGE_SIZE);
        controller.set_filter(Box::new(new_filter_all(vec![
            Box::new(new_filter_non_left()),
            Box::new(new_filter_deduplicate_versions()),
        ])));
        pin_mut!(stream);

        let mut items: Vector<RoomListItem> = Vector::new();
        while let Some(diffs) = stream.next().await {
            for diff in diffs {
                diff.apply(&mut items);
            }
            // Take everything that is ready before doing the work once.
            while let Some(Some(more)) = stream.next().now_or_never() {
                for diff in more {
                    diff.apply(&mut items);
                }
            }

            // The SDK only works out the latest message of rooms it was
            // asked about. Ask once for every room in the list.
            for item in items.iter() {
                if with_preview.insert(item.room_id().to_owned()) {
                    if let Some(latest_events) = client.latest_events().await {
                        if let Err(error) = latest_events.listen_to_room(item.room_id()).await {
                            tracing::debug!(%error, "no latest message for a room");
                        }
                    }
                }
            }

            let mut summaries = Vec::with_capacity(items.len());
            for item in items.iter() {
                summaries.push(room_summary(item, &me).await);
            }
            channels.rooms.send_if_modified(|current| {
                if *current == summaries {
                    false
                } else {
                    *current = summaries;
                    true
                }
            });
        }
    });
}

async fn room_summary(room: &Room, me: &UserId) -> RoomSummary {
    let state = room.state();
    let is_invite = state == RoomState::Invited;
    let is_direct = room.is_direct().await.unwrap_or(false);

    // The name the room was given, else the name the SDK worked out from the
    // people in it. Never ask the SDK to work it out here (`display_name()`):
    // that writes its cache, and when it runs next to a sync it can put an
    // old answer over the new one, which then sticks.
    let name = room
        .name()
        .map(|name| name.trim().to_owned())
        .filter(|name| !name.is_empty())
        .or_else(|| room.cached_display_name().map(|name| name.to_string()))
        .unwrap_or_default();

    let mut dm_user_id = None;
    if is_direct {
        dm_user_id = room
            .direct_targets()
            .iter()
            .filter_map(|target| target.as_user_id())
            .find(|user| *user != me)
            .map(|user| user.to_string());
        if dm_user_id.is_none() && is_invite {
            dm_user_id = room
                .invite_details()
                .await
                .ok()
                .map(|invite| invite.inviter_id.to_string());
        }
    }

    RoomSummary {
        id: room.room_id().to_string(),
        name,
        room_type: room.room_type().map(|t| t.to_string()),
        is_direct,
        dm_user_id,
        is_encrypted: room.encryption_state().is_encrypted(),
        is_invite,
        joined_members: room.joined_members_count(),
        unread_messages: room.num_unread_messages(),
        unread_mentions: room.num_unread_mentions(),
        last_message: last_message(room).await,
        avatar_mxc: room.avatar_url().map(|url| url.to_string()),
    }
}

async fn last_message(room: &Room) -> Option<MessagePreview> {
    match room.latest_event().await {
        LatestEventValue::None | LatestEventValue::RemoteInvite { .. } => None,
        LatestEventValue::Remote {
            timestamp,
            sender,
            profile,
            content,
            ..
        }
        | LatestEventValue::Local {
            timestamp,
            sender,
            profile,
            content,
            ..
        } => {
            let text = preview_text(&content)?;
            Some(MessagePreview {
                sender_name: display_name_of(&profile, &sender),
                sender_id: sender.to_string(),
                text,
                timestamp_ms: millis(timestamp),
            })
        }
    }
}

fn left_rooms(client: &matrix_sdk::Client) -> Vec<Room> {
    client.rooms_filtered(
        matrix_sdk_base::RoomStateFilter::LEFT | matrix_sdk_base::RoomStateFilter::BANNED,
    )
}

/// Wipes a room I am out of when its type is one to wipe. True when wiped.
async fn forget_if_wanted(room: &Room, types: &StdMutex<BTreeSet<String>>) -> bool {
    if !matches!(room.state(), RoomState::Left | RoomState::Banned) {
        return false;
    }
    let Some(room_type) = room.room_type().map(|t| t.to_string()) else {
        return false;
    };
    if !types
        .lock()
        .map(|t| t.contains(&room_type))
        .unwrap_or(false)
    {
        return false;
    }
    match room.forget().await {
        Ok(()) => {
            tracing::info!(room_id = %room.room_id(), "wiped a room I am no longer in");
            true
        }
        Err(error) => {
            // Offline: the next start tries again.
            tracing::warn!(room_id = %room.room_id(), %error, "could not wipe a room I left");
            false
        }
    }
}

/// Where the room for a shared address is saved in the local store.
fn shared_room_key(alias: &RoomAliasId) -> Vec<u8> {
    format!("wren.shared_room.{alias}").into_bytes()
}
