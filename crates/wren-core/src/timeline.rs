//! Timelines: watching, sending, editing, reactions, receipts, typing.

use std::{collections::HashSet, sync::Arc, time::Duration};

use futures::{stream, StreamExt};
use matrix_sdk::{
    room::{edit::EditedContent, Receipts},
    ruma::{
        events::{
            room::message::{RoomMessageEventContent, RoomMessageEventContentWithoutRelation},
            AnySyncMessageLikeEvent, AnySyncTimelineEvent, StateEventType, SyncMessageLikeEvent,
        },
        room_version_rules::RoomVersionRules,
        EventId, OwnedEventId, OwnedUserId, RoomId, UserId,
    },
    Room,
};
use matrix_sdk_ui::{
    eyeball_im::{Vector, VectorDiff},
    timeline::{
        default_event_filter, RoomExt, Timeline, TimelineEventItemId, TimelineItem,
        TimelineReadReceiptTracking,
    },
};
use tokio::sync::broadcast;

use crate::{
    app_events::is_app_redaction_reason,
    convert::{is_app_event_type, reply_needs_details, timeline_entry},
    core::Session,
    error::{Result, WrenError},
    types::*,
    WrenCore, WrenStream,
};

/// How many older events are loaded when a room is opened for the first time.
const FIRST_PAGE_EVENTS: u16 = 20;
/// How long that first load may hold up other loads of older messages.
const FIRST_PAGE_TIMEOUT: Duration = Duration::from_secs(15);

impl WrenCore {
    /// The messages of a room, oldest first. Emits the whole list again every
    /// time something changes; the current list comes first.
    ///
    /// The first time a room is opened, one page of older messages is loaded
    /// in the background, so the list may start short and grow a moment
    /// later. Use [`paginate_back`](WrenCore::paginate_back) for more.
    ///
    /// App data events (types under [`NS`](crate::NS)) never show up here.
    pub async fn watch_timeline(&self, room_id: &str) -> Result<WrenStream<Vec<TimelineEntry>>> {
        crate::boxed(async move {
            let session = self.session()?;
            let timeline = session.timeline(room_id).await?;
            let (items, diffs) = timeline.subscribe().await;

            let state = SnapshotState {
                timeline,
                me: session.user_id.clone(),
                items,
                diffs: diffs.boxed(),
                started: false,
                last: None,
                asked_details: HashSet::new(),
            };
            let stream: WrenStream<_> = Box::pin(stream::unfold(state, |mut state| async move {
                loop {
                    if state.started {
                        let batch = state.diffs.next().await?;
                        for diff in batch {
                            diff.apply(&mut state.items);
                        }
                    } else {
                        state.started = true;
                    }
                    state.fetch_reply_details();
                    let snapshot: Vec<TimelineEntry> = state
                        .items
                        .iter()
                        .filter_map(|item| timeline_entry(item, &state.me))
                        .collect();
                    if state.last.as_ref() != Some(&snapshot) {
                        state.last = Some(snapshot.clone());
                        return Some((snapshot, state));
                    }
                }
            }));
            Ok(stream)
        })
        .await
    }

    /// Load older messages into the timeline. Returns `true` when there may
    /// be even older ones, `false` at the very start of the room.
    pub async fn paginate_back(&self, room_id: &str, count: u16) -> Result<bool> {
        crate::boxed(async move {
            let session = self.session()?;
            let timeline = session.timeline(room_id).await?;
            let _guard = session.paginate_lock.lock().await;
            let hit_start = timeline.paginate_backwards(count.max(1)).await?;
            Ok(!hit_start)
        })
        .await
    }

    /// Send a plain text message. It shows up in the timeline at once as
    /// "sending" and is sent in the background (also after a reconnect).
    pub async fn send_text(&self, room_id: &str, body: &str) -> Result<()> {
        crate::boxed(async move {
            let body = non_empty(body)?;
            let session = self.session()?;
            let timeline = session.timeline(room_id).await?;
            session.check_member_devices(timeline.room()).await;
            timeline
                .send(RoomMessageEventContent::text_plain(body).into())
                .await?;
            Ok(())
        })
        .await
    }

    /// Send a text message as an answer to another message.
    pub async fn send_reply(
        &self,
        room_id: &str,
        reply_to_event_id: &str,
        body: &str,
    ) -> Result<()> {
        crate::boxed(async move {
            let body = non_empty(body)?;
            let event_id = parse_event_id(reply_to_event_id)?;
            let session = self.session()?;
            let timeline = session.timeline(room_id).await?;
            session.check_member_devices(timeline.room()).await;
            timeline
                .send_reply(
                    RoomMessageEventContentWithoutRelation::text_plain(body),
                    event_id,
                )
                .await?;
            Ok(())
        })
        .await
    }

    /// Change the text of one of the user's own messages. `item_id` is
    /// [`MessageItem::id`] (an event id works too).
    pub async fn edit_text(&self, room_id: &str, item_id: &str, new_body: &str) -> Result<()> {
        crate::boxed(async move {
            let body = non_empty(new_body)?;
            let session = self.session()?;
            let timeline = session.timeline(room_id).await?;
            session.check_member_devices(timeline.room()).await;
            let id = find_item(&timeline, item_id).await?;
            timeline
                .edit(
                    &id,
                    EditedContent::RoomMessage(RoomMessageEventContentWithoutRelation::text_plain(
                        body,
                    )),
                )
                .await?;
            Ok(())
        })
        .await
    }

    /// Delete a message for everyone. `item_id` is [`MessageItem::id`] (an
    /// event id works too).
    pub async fn redact(&self, room_id: &str, item_id: &str, reason: Option<String>) -> Result<()> {
        crate::boxed(async move {
            let session = self.session()?;
            let timeline = session.timeline(room_id).await?;
            let reason = reason.as_deref().map(str::trim).filter(|r| !r.is_empty());
            match find_item(&timeline, item_id).await {
                Ok(id) => timeline.redact(&id, reason).await?,
                // Not loaded in the timeline, but a real event id: ask the server.
                Err(error) => {
                    let Ok(event_id) = EventId::parse(item_id) else {
                        return Err(error);
                    };
                    timeline.room().redact(&event_id, reason, None).await?;
                }
            }
            Ok(())
        })
        .await
    }

    /// Add the user's reaction to a message, or take it away when it is
    /// already there. `item_id` is [`MessageItem::id`] (an event id works
    /// too).
    pub async fn toggle_reaction(&self, room_id: &str, item_id: &str, key: &str) -> Result<()> {
        crate::boxed(async move {
            if key.is_empty() {
                return Err(WrenError::invalid("the reaction is empty"));
            }
            let session = self.session()?;
            let timeline = session.timeline(room_id).await?;
            session.check_member_devices(timeline.room()).await;
            let id = find_item(&timeline, item_id).await?;
            timeline.toggle_reaction(&id, key).await?;
            Ok(())
        })
        .await
    }

    /// Tell the server the user has read everything in the room: sends a read
    /// receipt others can see and moves the "read up to here" marker.
    pub async fn mark_read(&self, room_id: &str) -> Result<()> {
        crate::boxed(async move {
            let timeline = self.session()?.timeline(room_id).await?;
            if let Some(event_id) = timeline.latest_event_id().await {
                let receipts = Receipts::new()
                    .fully_read_marker(event_id.clone())
                    .public_read_receipt(event_id);
                timeline.send_multiple_receipts(receipts).await?;
            }
            Ok(())
        })
        .await
    }

    /// Show or hide "is typing" for the user in a room.
    pub async fn set_typing(&self, room_id: &str, typing: bool) -> Result<()> {
        crate::boxed(async move {
            let room = self.session()?.room(room_id).await?;
            room.typing_notice(typing).await?;
            Ok(())
        })
        .await
    }

    /// The names of the other people who are typing right now. Emits the
    /// whole list on every change; starts with an empty list.
    pub async fn watch_typing(&self, room_id: &str) -> Result<WrenStream<Vec<String>>> {
        crate::boxed(async move {
            let session = self.session()?;
            let room = session.room(room_id).await?;
            session.subscribe_room(room.room_id()).await;
            let (guard, receiver) = room.subscribe_to_typing_notifications();

            let state = TypingState {
                room,
                me: session.user_id.clone(),
                guard,
                receiver,
                first: true,
            };
            let stream: WrenStream<_> = Box::pin(stream::unfold(state, |mut state| async move {
                if state.first {
                    state.first = false;
                    return Some((Vec::new(), state));
                }
                loop {
                    match state.receiver.recv().await {
                        Ok(user_ids) => {
                            let names = typing_names(&state.room, &state.me, &user_ids).await;
                            return Some((names, state));
                        }
                        Err(broadcast::error::RecvError::Lagged(_)) => continue,
                        Err(broadcast::error::RecvError::Closed) => return None,
                    }
                }
            }));
            Ok(stream)
        })
        .await
    }
}

struct SnapshotState {
    timeline: Arc<Timeline>,
    me: OwnedUserId,
    items: Vector<Arc<TimelineItem>>,
    diffs: stream::BoxStream<'static, Vec<VectorDiff<Arc<TimelineItem>>>>,
    started: bool,
    last: Option<Vec<TimelineEntry>>,
    /// Replies whose quoted message we already asked the server for.
    asked_details: HashSet<OwnedEventId>,
}

impl SnapshotState {
    /// A reply to a message that is not loaded has no preview yet. Ask for
    /// it once, in the background; the answer comes as a timeline update.
    fn fetch_reply_details(&mut self) {
        for item in self.items.iter() {
            if !reply_needs_details(item) {
                continue;
            }
            let Some(event_id) = item.as_event().and_then(|e| e.event_id()) else {
                continue;
            };
            if !self.asked_details.insert(event_id.to_owned()) {
                continue;
            }
            let timeline = self.timeline.clone();
            let event_id = event_id.to_owned();
            tokio::spawn(async move {
                if let Err(error) = timeline.fetch_details_for_event(&event_id).await {
                    tracing::debug!(%error, %event_id, "could not load the replied-to message");
                }
            });
        }
    }
}

struct TypingState {
    room: Room,
    me: OwnedUserId,
    /// Keeps the SDK's typing handler alive as long as the stream lives.
    #[allow(dead_code)]
    guard: matrix_sdk::event_handler::EventHandlerDropGuard,
    receiver: broadcast::Receiver<Vec<OwnedUserId>>,
    first: bool,
}

async fn typing_names(room: &Room, me: &UserId, user_ids: &[OwnedUserId]) -> Vec<String> {
    let mut names = Vec::new();
    for user_id in user_ids.iter().filter(|user| *user != me) {
        let name = match room.get_member_no_sync(user_id).await {
            Ok(Some(member)) => member.display_name().map(ToOwned::to_owned),
            _ => None,
        };
        names.push(name.unwrap_or_else(|| user_id.localpart().to_owned()));
    }
    names
}

impl Session {
    /// The live timeline of a room. Made on first use, then shared.
    pub(crate) async fn timeline(&self, room_id: &str) -> Result<Arc<Timeline>> {
        let room = self.room(room_id).await?;
        let mut timelines = self.timelines.lock().await;
        if let Some(timeline) = timelines.get(room.room_id()) {
            return Ok(timeline.clone());
        }
        self.subscribe_room(room.room_id()).await;
        let timeline = room
            .timeline_builder()
            .track_read_marker_and_receipts(TimelineReadReceiptTracking::MessageLikeEvents)
            .event_filter(timeline_event_filter)
            .build()
            .await?;
        let timeline = Arc::new(timeline);
        timelines.insert(room.room_id().to_owned(), timeline.clone());

        // Fill the first screen. The room list only keeps the newest message
        // of a room up to date, so a room that is opened for the first time
        // may know just that one. Load a page of older ones in the
        // background.
        let first_page = timeline.clone();
        let lock = self.paginate_lock.clone();
        self.spawn(async move {
            let _guard = lock.lock().await;
            let load = first_page.paginate_backwards(FIRST_PAGE_EVENTS);
            match tokio::time::timeout(FIRST_PAGE_TIMEOUT, load).await {
                Ok(Ok(_)) => {}
                Ok(Err(error)) => tracing::debug!(%error, "could not load the first page"),
                Err(_) => tracing::debug!("loading the first page took too long"),
            }
        });
        Ok(timeline)
    }

    /// Make the sync keep this room fully up to date (all new events, typing,
    /// receipts), not only its room list row.
    pub(crate) async fn subscribe_room(&self, room_id: &RoomId) {
        let rooms: Vec<_> = {
            let Ok(mut subscribed) = self.subscribed_rooms.lock() else {
                return;
            };
            if !subscribed.insert(room_id.to_owned()) {
                return;
            }
            subscribed.iter().cloned().collect()
        };
        let refs: Vec<&RoomId> = rooms.iter().map(|id| id.as_ref()).collect();
        self.sync_service
            .room_list_service()
            .set_room_subscriptions(&refs)
            .await;
    }
}

/// What the timeline shows: messages and a few kinds of room changes. App
/// data is hidden, also after it was deleted.
fn timeline_event_filter(event: &AnySyncTimelineEvent, rules: &RoomVersionRules) -> bool {
    if is_app_event_type(&event.event_type().to_string()) {
        return false;
    }
    if is_deleted_app_event(event) {
        return false;
    }
    if !default_event_filter(event, rules) {
        return false;
    }
    match event {
        AnySyncTimelineEvent::MessageLike(_) => true,
        AnySyncTimelineEvent::State(state) => matches!(
            state.event_type(),
            StateEventType::RoomMember
                | StateEventType::RoomName
                | StateEventType::RoomTopic
                | StateEventType::RoomAvatar
                | StateEventType::RoomCreate
                | StateEventType::RoomEncryption
        ),
    }
}

/// In an encrypted room a deleted event has lost its content, and with it
/// its real type. `redact_event` leaves a marker in the deletion reason so
/// such leftovers can still be told apart from deleted chat messages.
fn is_deleted_app_event(event: &AnySyncTimelineEvent) -> bool {
    let AnySyncTimelineEvent::MessageLike(AnySyncMessageLikeEvent::RoomEncrypted(
        SyncMessageLikeEvent::Redacted(redacted),
    )) = event
    else {
        return false;
    };
    redacted
        .unsigned
        .redacted_because
        .get_field::<serde_json::Value>("content")
        .ok()
        .flatten()
        .and_then(|content| {
            content
                .get("reason")
                .and_then(|r| r.as_str())
                .map(ToOwned::to_owned)
        })
        .is_some_and(|reason| is_app_redaction_reason(&reason))
}

fn non_empty(body: &str) -> Result<&str> {
    if body.trim().is_empty() {
        Err(WrenError::invalid("the message is empty"))
    } else {
        Ok(body)
    }
}

pub(crate) fn parse_event_id(event_id: &str) -> Result<OwnedEventId> {
    EventId::parse(event_id.trim()).map_err(|_| WrenError::invalid("this is not an event id"))
}

/// Find a timeline item by `MessageItem::id` or by event id.
async fn find_item(timeline: &Timeline, item_id: &str) -> Result<TimelineEventItemId> {
    let items = timeline.items().await;
    for item in items.iter().rev() {
        let Some(event) = item.as_event() else {
            continue;
        };
        if item.unique_id().0 == item_id
            || event.event_id().is_some_and(|id| id.as_str() == item_id)
        {
            return Ok(event.identifier());
        }
    }
    Err(WrenError::not_found("the message"))
}

#[cfg(test)]
mod tests {
    use matrix_sdk::ruma::{room_version_rules::RoomVersionRules, serde::Raw};
    use serde_json::json;

    use super::*;
    use crate::NS;

    fn event(value: serde_json::Value) -> AnySyncTimelineEvent {
        serde_json::from_value::<Raw<AnySyncTimelineEvent>>(value)
            .unwrap()
            .deserialize()
            .unwrap()
    }

    fn shown(value: serde_json::Value) -> bool {
        timeline_event_filter(&event(value), &RoomVersionRules::V11)
    }

    #[test]
    fn chat_messages_are_shown() {
        assert!(shown(json!({
            "type": "m.room.message",
            "event_id": "$1",
            "sender": "@a:localhost",
            "origin_server_ts": 1,
            "content": { "msgtype": "m.text", "body": "hi" },
        })));
    }

    #[test]
    fn app_events_are_hidden() {
        assert!(!shown(json!({
            "type": format!("{NS}.task.item"),
            "event_id": "$1",
            "sender": "@a:localhost",
            "origin_server_ts": 1,
            "content": { "title": "x" },
        })));
        // Other custom events are hidden too (the SDK does not draw them).
        assert!(!shown(json!({
            "type": "com.example.thing",
            "event_id": "$2",
            "sender": "@a:localhost",
            "origin_server_ts": 1,
            "content": { "a": 1 },
        })));
    }

    #[test]
    fn deleted_app_events_stay_hidden_in_encrypted_rooms() {
        let redacted = |reason: Option<String>| {
            let mut because = json!({
                "type": "m.room.redaction",
                "event_id": "$r",
                "sender": "@a:localhost",
                "origin_server_ts": 2,
                "content": {},
            });
            if let Some(reason) = reason {
                because["content"]["reason"] = json!(reason);
            }
            json!({
                "type": "m.room.encrypted",
                "event_id": "$1",
                "sender": "@a:localhost",
                "origin_server_ts": 1,
                "content": {},
                "unsigned": { "redacted_because": because },
            })
        };
        // A deleted chat message still shows as "deleted".
        assert!(shown(redacted(None)));
        assert!(shown(redacted(Some("spam".into()))));
        // A deleted app event does not.
        assert!(!shown(redacted(Some(
            crate::app_events::app_redaction_reason()
        ))));
    }

    #[test]
    fn only_some_room_changes_are_shown() {
        assert!(shown(json!({
            "type": "m.room.name",
            "event_id": "$1",
            "sender": "@a:localhost",
            "origin_server_ts": 1,
            "state_key": "",
            "content": { "name": "Team" },
        })));
        assert!(!shown(json!({
            "type": "m.room.power_levels",
            "event_id": "$2",
            "sender": "@a:localhost",
            "origin_server_ts": 1,
            "state_key": "",
            "content": {},
        })));
    }

    #[test]
    fn empty_text_is_rejected() {
        assert!(non_empty("  ").is_err());
        assert_eq!(non_empty(" hi ").unwrap(), " hi ");
        assert!(parse_event_id("nope").is_err());
        assert!(parse_event_id("$abc").is_ok());
    }
}
