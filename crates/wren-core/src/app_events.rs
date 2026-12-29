//! App data: custom events stored in rooms (tasks, calendar, docs).
//!
//! App events are normal Matrix timeline events with a type under
//! [`NS`](crate::NS). In encrypted rooms they are end-to-end encrypted like
//! every message. They are kept out of the chat timeline.

use std::collections::HashSet;

use matrix_sdk::{
    deserialized_responses::TimelineEvent,
    event_cache::{EventsOrigin, RoomEventCacheUpdate, TimelineVectorDiffs},
    room::MessagesOptions,
    ruma::{
        events::room::encrypted::OriginalSyncRoomEncryptedEvent, EventId, OwnedEventId,
        OwnedRoomId, UInt,
    },
    Room,
};
use matrix_sdk_ui::eyeball_im::VectorDiff;
use serde::Deserialize;
use serde_json::value::RawValue;
use tokio::sync::{broadcast, mpsc};
use tokio_stream::wrappers::UnboundedReceiverStream;

use crate::{
    app_type,
    convert::is_app_event_type,
    core::Session,
    error::{Result, WrenError},
    timeline::parse_event_id,
    types::*,
    WrenCore, WrenStream, NS,
};

/// How many events one history request asks for.
const PAGE_SIZE: u16 = 200;

/// Give up loading history after this many requests in a row that brought
/// nothing new (protects against a server that never says "that was all").
const MAX_EMPTY_PAGES: u32 = 20;

/// The deletion reason `redact_event` leaves behind. In an encrypted room a
/// deleted event has no type any more; this marker tells the chat timeline
/// that the leftover was app data and not a chat message.
pub(crate) fn app_redaction_reason() -> String {
    app_type("redacted")
}

pub(crate) fn is_app_redaction_reason(reason: &str) -> bool {
    reason == app_redaction_reason()
}

impl WrenCore {
    /// Store a custom event in a room and return its event id.
    ///
    /// `event_type` must be inside the Wren namespace (see
    /// [`app_type`](crate::app_type)), `content_json` must be a JSON object.
    /// In an encrypted room the event is end-to-end encrypted.
    pub async fn send_app_event(
        &self,
        room_id: &str,
        event_type: &str,
        content_json: &str,
    ) -> Result<String> {
        crate::boxed(async move {
            let session = self.session()?;
            if !is_app_event_type(event_type) || event_type.ends_with('.') {
                return Err(WrenError::invalid(format!(
                    "the event type must start with \"{NS}.\""
                )));
            }
            let content: serde_json::Value = serde_json::from_str(content_json)?;
            if !content.is_object() {
                return Err(WrenError::invalid(
                    "the event content must be a JSON object",
                ));
            }
            let room = session.room(room_id).await?;
            session.check_member_devices(&room).await;
            let result = room.send_raw(event_type, content).await?;
            let event_id = result.response.event_id;
            if let Ok(mut sent) = session.sent_app_events.lock() {
                sent.entry(room.room_id().to_owned())
                    .or_default()
                    .push(event_id.clone());
            }
            Ok(event_id.to_string())
        })
        .await
    }

    /// Load all app events of a room whose type starts with `type_prefix`,
    /// oldest first, decrypted. Deleted events are left out.
    ///
    /// Reads the whole room history. What the local cache already has is not
    /// downloaded again. On a new device this works once the keys are there
    /// (after [`recover`](WrenCore::recover) or a device check); events that
    /// still cannot be decrypted are left out.
    ///
    /// What this device sent itself is always in it, also when the sync has
    /// not brought it back yet.
    pub async fn load_app_events(&self, room_id: &str, type_prefix: &str) -> Result<Vec<AppEvent>> {
        crate::boxed(async move {
            let session = self.session()?;
            let prefix = check_prefix(type_prefix)?;
            let room = session.room(room_id).await?;
            session.subscribe_room(room.room_id()).await;

            // One history load at a time (the timeline loads pages too).
            let history = {
                let _guard = session.paginate_lock.lock().await;
                load_history_from_cache(&room).await
            };
            let mut events = match history {
                Ok(events) => events,
                Err(error) => {
                    tracing::warn!(%error, "event cache could not load the history, asking the server");
                    load_history_from_server(&room).await?
                }
            };

            // Newer than all of these: what this device sent a moment ago.
            events.extend(sent_but_not_synced(&session, &room, &events).await);

            // First pass: which events were deleted? Start with the ones
            // this device deleted itself a moment ago.
            let mut deleted: HashSet<String> = session
                .deleted_app_events
                .lock()
                .map(|deleted| deleted.clone())
                .unwrap_or_default();
            for event in &events {
                if let Some(Parsed::Redaction { redacts }) = parse_event(event) {
                    deleted.insert(redacts);
                }
            }

            let mut tried_backup = false;
            let mut seen: HashSet<String> = HashSet::new();
            let mut out = Vec::new();
            for event in events {
                let event = if event.kind.is_utd() {
                    if !tried_backup {
                        tried_backup = true;
                        fetch_room_keys(&room).await;
                    }
                    match decrypt_again(&room, &event).await {
                        Some(decrypted) => decrypted,
                        None => continue,
                    }
                } else {
                    event
                };
                let Some(Parsed::App(app)) = parse_event(&event) else { continue };
                if !app.event_type.starts_with(&prefix) || deleted.contains(&app.event_id) {
                    continue;
                }
                if seen.insert(app.event_id.clone()) {
                    out.push(app);
                }
            }
            Ok(out)
        })
        .await
    }

    /// New app events of a room as they arrive, for types starting with
    /// `type_prefix`. Includes the user's own events, also those sent from
    /// other devices. Events that were already in the room are not replayed:
    /// use [`load_app_events`](WrenCore::load_app_events) for those.
    ///
    /// An event that could not be decrypted at first is delivered when its
    /// key arrives, so the same event can show up here and in a later
    /// `load_app_events`: match by `event_id`.
    pub async fn watch_app_events(
        &self,
        room_id: &str,
        type_prefix: &str,
    ) -> Result<WrenStream<AppEvent>> {
        crate::boxed(async move {
            use futures::StreamExt;
            let updates = self.watch_app_event_updates(room_id, type_prefix).await?;
            let stream: WrenStream<_> = Box::pin(updates.filter_map(|update| async move {
                match update {
                    AppEventUpdate::Added(event) => Some(event),
                    AppEventUpdate::Redacted { .. } => None,
                }
            }));
            Ok(stream)
        })
        .await
    }

    /// Like [`watch_app_events`](WrenCore::watch_app_events) but also tells
    /// when an event of the room was deleted.
    pub async fn watch_app_event_updates(
        &self,
        room_id: &str,
        type_prefix: &str,
    ) -> Result<WrenStream<AppEventUpdate>> {
        crate::boxed(async move {
            let session = self.session()?;
            let prefix = check_prefix(type_prefix)?;
            let room = session.room(room_id).await?;
            session.subscribe_room(room.room_id()).await;

            let cache = session
                .client
                .event_cache()
                .ok_or_else(|| WrenError::other("the event cache is not set up"))?;
            let (room_cache, drop_handles) = cache.room(room.room_id()).await?;
            let (initial, mut subscriber) = room_cache.subscribe().await?;
            let mut watcher = Watcher::new(prefix, &initial);
            drop(initial);

            let (tx, rx) = mpsc::unbounded_channel();
            session.spawn(async move {
                let _keep_cache_alive = drop_handles;
                loop {
                    let updates = tokio::select! {
                        _ = tx.closed() => break,
                        update = subscriber.recv() => match update {
                            Ok(RoomEventCacheUpdate::UpdateTimelineEvents(diffs)) => {
                                watcher.handle(diffs)
                            }
                            Ok(_) => continue,
                            // We fell behind and lost updates: look at what the
                            // cache holds now and report what we have not seen.
                            Err(broadcast::error::RecvError::Lagged(_)) => {
                                match room_cache.events().await {
                                    Ok(events) => watcher.catch_up(&events),
                                    Err(_) => continue,
                                }
                            }
                            Err(broadcast::error::RecvError::Closed) => break,
                        },
                    };
                    for update in updates {
                        if tx.send(update).is_err() {
                            return;
                        }
                    }
                }
            });
            let stream: WrenStream<_> = Box::pin(UnboundedReceiverStream::new(rx));
            Ok(stream)
        })
        .await
    }

    /// Delete an app event for everyone.
    pub async fn redact_event(&self, room_id: &str, event_id: &str) -> Result<()> {
        crate::boxed(async move {
            let session = self.session()?;
            let room = session.room(room_id).await?;
            let event_id = parse_event_id(event_id)?;
            room.redact(&event_id, Some(&app_redaction_reason()), None)
                .await?;
            if let Ok(mut deleted) = session.deleted_app_events.lock() {
                deleted.insert(event_id.to_string());
            }
            Ok(())
        })
        .await
    }
}

/// A prefix must stay inside the namespace. Empty means "all app events".
fn check_prefix(type_prefix: &str) -> Result<String> {
    let prefix = type_prefix.trim();
    if prefix.is_empty() {
        return Ok(format!("{NS}."));
    }
    if is_app_event_type(prefix) {
        Ok(prefix.to_owned())
    } else {
        Err(WrenError::invalid(format!(
            "the type prefix must start with \"{NS}\""
        )))
    }
}

/// The whole history of a room through the event cache: what is on disk is
/// read from disk, the rest comes from the server and is kept for next time.
async fn load_history_from_cache(room: &Room) -> Result<Vec<TimelineEvent>> {
    let cache = room
        .client()
        .event_cache()
        .cloned()
        .ok_or_else(|| WrenError::other("the event cache is not set up"))?;
    let (room_cache, _drop_handles) = cache.room(room.room_id()).await?;
    // While somebody is subscribed the cache keeps everything it loaded in
    // memory, so `events()` below sees the whole history.
    let (_initial, _subscriber) = room_cache.subscribe().await?;

    let pagination = room_cache.pagination();
    let mut empty_pages = 0;
    loop {
        let outcome = pagination.run_backwards_once(PAGE_SIZE).await?;
        if outcome.reached_start {
            break;
        }
        if outcome.events.is_empty() {
            empty_pages += 1;
            if empty_pages >= MAX_EMPTY_PAGES {
                return Err(WrenError::other("the room history did not come to an end"));
            }
        } else {
            empty_pages = 0;
        }
    }
    Ok(room_cache.events().await?)
}

/// The app events this device sent that are not in `history` yet, oldest
/// first, straight from the server. Those that are in it are forgotten.
async fn sent_but_not_synced(
    session: &Session,
    room: &Room,
    history: &[TimelineEvent],
) -> Vec<TimelineEvent> {
    let missing = match session.sent_app_events.lock() {
        Ok(mut all) => {
            let Some(sent) = all.get_mut(room.room_id()) else {
                return Vec::new();
            };
            let known: HashSet<&EventId> = history
                .iter()
                .filter_map(|event| event.event_id())
                .collect();
            sent.retain(|id| !known.contains(&**id));
            let missing = sent.clone();
            if missing.is_empty() {
                all.remove(room.room_id());
            }
            missing
        }
        Err(_) => return Vec::new(),
    };
    let mut events = Vec::with_capacity(missing.len());
    for id in missing {
        match room.event(&id, None).await {
            Ok(event) => events.push(event),
            Err(error) => tracing::warn!(%error, "could not load an event sent a moment ago"),
        }
    }
    events
}

/// Plan B: the whole history straight from the server (`/messages`).
async fn load_history_from_server(room: &Room) -> Result<Vec<TimelineEvent>> {
    let mut newest_first = Vec::new();
    let mut from: Option<String> = None;
    loop {
        let mut options = MessagesOptions::backward();
        options.limit = UInt::from(u32::from(PAGE_SIZE));
        options.from = from.clone();
        let page = room.messages(options).await?;
        newest_first.extend(page.chunk);
        match page.end {
            Some(end) if Some(&end) != from.as_ref() => from = Some(end),
            _ => break,
        }
    }
    newest_first.reverse();
    Ok(newest_first)
}

/// Ask the key backup for all keys of this room (does nothing useful when
/// the backup is not connected on this device).
pub(crate) async fn fetch_room_keys(room: &Room) {
    let backups = room.client().encryption().backups();
    if !backups.are_enabled().await {
        return;
    }
    if let Err(error) = backups.download_room_keys_for_room(room.room_id()).await {
        tracing::debug!(%error, "could not download room keys from the backup");
    }
}

pub(crate) async fn decrypt_again(room: &Room, event: &TimelineEvent) -> Option<TimelineEvent> {
    let raw = event
        .raw()
        .cast_ref_unchecked::<OriginalSyncRoomEncryptedEvent>();
    match room.decrypt_event(raw, None).await {
        Ok(decrypted) if !decrypted.kind.is_utd() => Some(decrypted),
        _ => None,
    }
}

/// After the recovery key was entered: fetch the keys for the rooms the app
/// has open, so their old messages become readable right away.
pub(crate) async fn fetch_keys_for_rooms(client: &matrix_sdk::Client, room_ids: Vec<OwnedRoomId>) {
    for room_id in room_ids {
        if let Some(room) = client.get_room(&room_id) {
            fetch_room_keys(&room).await;
        }
    }
}

/// The few fields we need from an event, straight from its JSON.
#[derive(Deserialize)]
struct EventView<'a> {
    #[serde(rename = "type")]
    event_type: String,
    event_id: Option<String>,
    sender: Option<String>,
    origin_server_ts: Option<i64>,
    #[serde(borrow)]
    content: Option<&'a RawValue>,
    unsigned: Option<UnsignedView>,
    /// Where old room versions keep the target of a deletion.
    redacts: Option<String>,
}

#[derive(Deserialize)]
struct UnsignedView {
    redacted_because: Option<serde::de::IgnoredAny>,
}

#[derive(Deserialize)]
struct RedactionContentView {
    /// Where new room versions keep the target of a deletion.
    redacts: Option<String>,
}

#[derive(Debug, PartialEq)]
enum Parsed {
    /// A live (not deleted) app event.
    App(AppEvent),
    /// A deletion of the event `redacts`.
    Redaction { redacts: String },
}

fn parse_event(event: &TimelineEvent) -> Option<Parsed> {
    parse_event_json(event.raw().json().get())
}

fn parse_event_json(json: &str) -> Option<Parsed> {
    let view: EventView<'_> = serde_json::from_str(json).ok()?;

    if view.event_type == "m.room.redaction" {
        let in_content = view
            .content
            .and_then(|c| serde_json::from_str::<RedactionContentView>(c.get()).ok())
            .and_then(|c| c.redacts);
        return in_content
            .or(view.redacts)
            .map(|redacts| Parsed::Redaction { redacts });
    }

    if !is_app_event_type(&view.event_type) {
        return None;
    }
    if view.unsigned.is_some_and(|u| u.redacted_because.is_some()) {
        return None;
    }
    Some(Parsed::App(AppEvent {
        event_id: view.event_id?,
        sender_id: view.sender?,
        timestamp_ms: view.origin_server_ts.unwrap_or_default(),
        event_type: view.event_type,
        content_json: view.content?.get().to_owned(),
    }))
}

/// Turns event cache updates into app event updates.
struct Watcher {
    prefix: String,
    /// Every event id we have seen so far, to tell new from old.
    known: HashSet<OwnedEventId>,
    /// Events we could not decrypt yet. When their key shows up they are
    /// delivered late.
    waiting_for_key: HashSet<OwnedEventId>,
}

impl Watcher {
    fn new(prefix: String, initial: &[TimelineEvent]) -> Self {
        let mut watcher = Self {
            prefix,
            known: HashSet::new(),
            waiting_for_key: HashSet::new(),
        };
        for event in initial {
            watcher.remember(event);
        }
        watcher
    }

    /// Note an event without reporting it. Returns true when it is new.
    fn remember(&mut self, event: &TimelineEvent) -> bool {
        let Some(id) = event.event_id() else {
            return false;
        };
        if event.kind.is_utd() {
            self.waiting_for_key.insert(id.to_owned());
        }
        self.known.insert(id.to_owned())
    }

    fn handle(&mut self, update: TimelineVectorDiffs) -> Vec<AppEventUpdate> {
        // Only what the sync brings is "new". Old history that gets loaded
        // while we watch is not.
        let live = matches!(update.origin, EventsOrigin::Sync);
        let mut out = Vec::new();
        for diff in update.diffs {
            match diff {
                VectorDiff::Append { values } | VectorDiff::Reset { values } => {
                    for event in values.iter() {
                        self.arrived(event, live, &mut out);
                    }
                }
                VectorDiff::PushBack { value }
                | VectorDiff::PushFront { value }
                | VectorDiff::Insert { value, .. }
                | VectorDiff::Set { value, .. } => self.arrived(&value, live, &mut out),
                VectorDiff::Clear
                | VectorDiff::PopBack
                | VectorDiff::PopFront
                | VectorDiff::Remove { .. }
                | VectorDiff::Truncate { .. } => {}
            }
        }
        out
    }

    /// After lost updates: report everything in the cache we never saw.
    fn catch_up(&mut self, events: &[TimelineEvent]) -> Vec<AppEventUpdate> {
        let mut out = Vec::new();
        for event in events {
            self.arrived(event, true, &mut out);
        }
        out
    }

    fn arrived(&mut self, event: &TimelineEvent, live: bool, out: &mut Vec<AppEventUpdate>) {
        let Some(id) = event.event_id() else { return };
        if event.kind.is_utd() {
            self.remember(event);
            return;
        }
        let late_key = self.waiting_for_key.remove(id);
        let first_time = self.known.insert(id.to_owned());
        if !late_key && !(live && first_time) {
            return;
        }
        match parse_event(event) {
            Some(Parsed::App(app)) if app.event_type.starts_with(&self.prefix) => {
                out.push(AppEventUpdate::Added(app));
            }
            Some(Parsed::Redaction { redacts }) => {
                out.push(AppEventUpdate::Redacted { event_id: redacts });
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use matrix_sdk::{
        deserialized_responses::{UnableToDecryptInfo, UnableToDecryptReason},
        ruma::{events::AnySyncTimelineEvent, serde::Raw},
    };
    use matrix_sdk_ui::eyeball_im::Vector;
    use serde_json::json;

    use super::*;

    fn raw(value: serde_json::Value) -> Raw<AnySyncTimelineEvent> {
        serde_json::from_value(value).unwrap()
    }

    fn plain(value: serde_json::Value) -> TimelineEvent {
        TimelineEvent::from_plaintext(raw(value))
    }

    fn utd(event_id: &str) -> TimelineEvent {
        let value = json!({
            "type": "m.room.encrypted",
            "event_id": event_id,
            "sender": "@a:localhost",
            "origin_server_ts": 5,
            "content": { "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "x", "session_id": "s" },
        });
        TimelineEvent::from_utd(
            raw(value),
            UnableToDecryptInfo {
                session_id: None,
                reason: UnableToDecryptReason::MissingMegolmSession {
                    withheld_code: None,
                },
            },
        )
    }

    fn app(event_id: &str, kind: &str, content: serde_json::Value) -> TimelineEvent {
        plain(json!({
            "type": format!("{NS}.{kind}"),
            "event_id": event_id,
            "sender": "@a:localhost",
            "origin_server_ts": 7,
            "content": content,
        }))
    }

    fn sync(diffs: Vec<VectorDiff<TimelineEvent>>) -> TimelineVectorDiffs {
        TimelineVectorDiffs {
            diffs,
            origin: EventsOrigin::Sync,
        }
    }

    #[test]
    fn parses_app_events() {
        let parsed = parse_event(&app("$1", "task.item", json!({ "title": "x", "n": 1 })));
        let Some(Parsed::App(event)) = parsed else {
            panic!("not an app event")
        };
        assert_eq!(event.event_id, "$1");
        assert_eq!(event.sender_id, "@a:localhost");
        assert_eq!(event.timestamp_ms, 7);
        assert_eq!(event.event_type, format!("{NS}.task.item"));
        let content: serde_json::Value = serde_json::from_str(&event.content_json).unwrap();
        assert_eq!(content, json!({ "title": "x", "n": 1 }));
    }

    #[test]
    fn skips_other_and_deleted_events() {
        assert_eq!(
            parse_event_json(
                r#"{"type":"m.room.message","event_id":"$1","sender":"@a:b","content":{}}"#
            ),
            None
        );
        let deleted = json!({
            "type": format!("{NS}.task.item"),
            "event_id": "$1",
            "sender": "@a:localhost",
            "origin_server_ts": 7,
            "content": {},
            "unsigned": { "redacted_because": { "type": "m.room.redaction" } },
        });
        assert_eq!(parse_event_json(&deleted.to_string()), None);
        assert_eq!(parse_event_json("not json"), None);
    }

    #[test]
    fn finds_the_target_of_deletions_in_old_and_new_rooms() {
        let old =
            json!({ "type": "m.room.redaction", "event_id": "$r", "redacts": "$1", "content": {} });
        assert_eq!(
            parse_event_json(&old.to_string()),
            Some(Parsed::Redaction {
                redacts: "$1".into()
            })
        );
        let new =
            json!({ "type": "m.room.redaction", "event_id": "$r", "content": { "redacts": "$2" } });
        assert_eq!(
            parse_event_json(&new.to_string()),
            Some(Parsed::Redaction {
                redacts: "$2".into()
            })
        );
    }

    #[test]
    fn prefixes_must_stay_in_the_namespace() {
        assert_eq!(check_prefix("").unwrap(), format!("{NS}."));
        assert_eq!(
            check_prefix(&format!("{NS}.task.")).unwrap(),
            format!("{NS}.task.")
        );
        assert_eq!(check_prefix(NS).unwrap(), NS);
        assert!(check_prefix("m.room.").is_err());
        assert!(check_prefix("app.wrench").is_err());
    }

    #[test]
    fn watcher_reports_only_new_matching_events() {
        let old = app("$old", "task.item", json!({}));
        let mut watcher = Watcher::new(format!("{NS}.task."), std::slice::from_ref(&old));

        // Already there: silent, even when the cache hands it out again.
        assert!(watcher
            .handle(sync(vec![VectorDiff::PushBack { value: old }]))
            .is_empty());

        // New and matching: reported once.
        let new = app("$new", "task.item", json!({ "a": 1 }));
        let updates = watcher.handle(sync(vec![VectorDiff::Append {
            values: Vector::from(vec![new.clone(), app("$other", "cal.event", json!({}))]),
        }]));
        assert_eq!(updates.len(), 1);
        assert!(matches!(&updates[0], AppEventUpdate::Added(e) if e.event_id == "$new"));
        assert!(watcher
            .handle(sync(vec![VectorDiff::PushBack { value: new }]))
            .is_empty());

        // Old history loaded while watching is not "new".
        let paged = TimelineVectorDiffs {
            diffs: vec![VectorDiff::PushFront {
                value: app("$paged", "task.item", json!({})),
            }],
            origin: EventsOrigin::Pagination,
        };
        assert!(watcher.handle(paged).is_empty());
    }

    #[test]
    fn watcher_reports_deletions_and_late_keys() {
        let mut watcher = Watcher::new(format!("{NS}."), &[]);

        let deletion = plain(json!({
            "type": "m.room.redaction",
            "event_id": "$r",
            "sender": "@a:localhost",
            "origin_server_ts": 9,
            "content": { "redacts": "$gone" },
        }));
        let updates = watcher.handle(sync(vec![VectorDiff::PushBack { value: deletion }]));
        assert_eq!(
            updates,
            vec![AppEventUpdate::Redacted {
                event_id: "$gone".into()
            }]
        );

        // Cannot be read yet: nothing. Readable later: delivered.
        assert!(watcher
            .handle(sync(vec![VectorDiff::PushBack {
                value: utd("$late")
            }]))
            .is_empty());
        let now_readable = TimelineVectorDiffs {
            diffs: vec![VectorDiff::Set {
                index: 0,
                value: app("$late", "task.item", json!({})),
            }],
            origin: EventsOrigin::Cache,
        };
        let updates = watcher.handle(now_readable);
        assert!(matches!(&updates[..], [AppEventUpdate::Added(e)] if e.event_id == "$late"));
    }

    #[test]
    fn redaction_marker_comes_from_the_namespace() {
        assert_eq!(app_redaction_reason(), format!("{NS}.redacted"));
        assert!(is_app_redaction_reason(&app_redaction_reason()));
        assert!(!is_app_redaction_reason("spam"));
    }
}
