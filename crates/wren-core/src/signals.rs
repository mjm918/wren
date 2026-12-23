//! Signals: short-lived messages to the people in a room, like where
//! someone's cursor is in a doc.
//!
//! A signal goes straight to each device of the people in the room,
//! end-to-end encrypted for that device (Olm). It is not stored in the room
//! and is not part of its history: the server only passes it on, once.
//!
//! On the wire a signal is a to-device event of the app's own type, with the
//! content `{room_id, body}`. When one arrives, the sender comes from the
//! encryption (not from the content), and the sender must be in the room.

use std::{
    collections::HashMap,
    sync::{Arc, Mutex as StdMutex},
    time::{Duration, Instant},
};

use matrix_sdk::{
    deserialized_responses::EncryptionInfo,
    ruma::{
        events::{AnyToDeviceEvent, AnyToDeviceEventContent},
        serde::Raw,
        OwnedDeviceId, OwnedUserId,
    },
    Client, RoomMemberships, RoomState,
};
use matrix_sdk_base::crypto::CollectStrategy;
use serde::Deserialize;
use serde_json::value::RawValue;
use tokio::sync::{broadcast, mpsc};
use tokio_stream::wrappers::UnboundedReceiverStream;

use crate::{
    convert::is_app_event_type,
    error::{Result, WrenError},
    types::Signal,
    WrenCore, WrenStream, NS,
};

/// A new watcher first gets the last signal of each person (and type) from
/// this long ago, so it does not wait for their next one.
const KEEP_RECENT: Duration = Duration::from_secs(60);

/// Biggest signal body. Signals are for small things.
const MAX_BODY: usize = 16 * 1024;

/// Whose signal it is: (room, type, sender, device).
type SignalKey = (String, String, String, String);

/// Signals that arrived on this device, for the watchers.
pub(crate) struct Signals {
    tx: broadcast::Sender<Signal>,
    /// The latest signal per (room, type, sender, device).
    recent: StdMutex<HashMap<SignalKey, (Signal, Instant)>>,
}

impl Signals {
    pub(crate) fn new() -> Arc<Self> {
        Arc::new(Self {
            tx: broadcast::channel(256).0,
            recent: StdMutex::new(HashMap::new()),
        })
    }

    fn arrived(&self, signal: Signal) {
        if let Ok(mut recent) = self.recent.lock() {
            recent.retain(|_, (_, at)| at.elapsed() < KEEP_RECENT);
            recent.insert(
                (
                    signal.room_id.clone(),
                    signal.event_type.clone(),
                    signal.sender_id.clone(),
                    signal.sender_device.clone(),
                ),
                (signal.clone(), Instant::now()),
            );
        }
        let _ = self.tx.send(signal);
    }

    fn recent(&self, room_id: &str, prefix: &str) -> Vec<Signal> {
        let Ok(recent) = self.recent.lock() else {
            return Vec::new();
        };
        let mut out: Vec<_> = recent
            .values()
            .filter(|(s, at)| {
                at.elapsed() < KEEP_RECENT
                    && s.room_id == room_id
                    && s.event_type.starts_with(prefix)
            })
            .map(|(s, at)| (s.clone(), *at))
            .collect();
        out.sort_by_key(|(_, at)| *at);
        out.into_iter().map(|(s, _)| s).collect()
    }
}

#[derive(Deserialize)]
struct Wire {
    #[serde(rename = "type")]
    event_type: String,
    content: WireContent,
}

#[derive(Deserialize)]
struct WireContent {
    room_id: String,
    body: Box<RawValue>,
}

/// Listen for signals for the whole session. Only signals that were
/// decrypted (so the sender is known for sure) are kept.
pub(crate) fn listen(client: &Client, signals: Arc<Signals>) {
    let my_device = client.device_id().map(ToOwned::to_owned);
    let me = client.user_id().map(ToOwned::to_owned);
    client.add_event_handler(
        move |raw: Raw<AnyToDeviceEvent>, info: Option<EncryptionInfo>| {
            let signals = signals.clone();
            let my_device = my_device.clone();
            let me = me.clone();
            async move {
                let Some(info) = info else { return };
                let Ok(wire) = raw.deserialize_as_unchecked::<Wire>() else {
                    return;
                };
                if !wire.event_type.starts_with(&format!("{NS}."))
                    || wire.content.body.get().len() > MAX_BODY
                {
                    return;
                }
                let device: Option<OwnedDeviceId> = info.sender_device.clone();
                if me.as_ref() == Some(&info.sender) && device.is_some() && device == my_device {
                    return;
                }
                tracing::debug!(from = %info.sender, kind = %wire.event_type, "a signal arrived");
                signals.arrived(Signal {
                    room_id: wire.content.room_id,
                    sender_id: info.sender.to_string(),
                    sender_device: device.map(|d| d.to_string()).unwrap_or_default(),
                    event_type: wire.event_type,
                    content_json: wire.content.body.get().to_owned(),
                });
            }
        },
    );
}

impl WrenCore {
    /// Send a short-lived message to everyone in a room (my other devices
    /// included), end-to-end encrypted, not stored in the room.
    ///
    /// `event_type` must be inside the Wren namespace, `content_json` must be
    /// JSON, at most 16 KB. Returns how many devices it was sent to. A device
    /// that cannot get it (no keys yet) is skipped.
    pub async fn send_signal(
        &self,
        room_id: &str,
        event_type: &str,
        content_json: &str,
    ) -> Result<u32> {
        crate::boxed(async move {
            let session = self.session()?;
            if !is_app_event_type(event_type) {
                return Err(WrenError::invalid(format!(
                    "the type must start with \"{NS}\""
                )));
            }
            if content_json.len() > MAX_BODY {
                return Err(WrenError::invalid("the signal is too big"));
            }
            let body: Box<RawValue> = serde_json::from_str(content_json)
                .map_err(|e| WrenError::invalid(format!("not JSON: {e}")))?;
            let room = session.room(room_id).await?;
            if room.state() != RoomState::Joined {
                return Err(WrenError::not_found("the room"));
            }
            let content = serde_json::json!({ "room_id": room.room_id(), "body": body });
            let content: Raw<AnyToDeviceEventContent> = Raw::from_json(
                serde_json::value::to_raw_value(&content)
                    .map_err(|e| WrenError::other(e.to_string()))?,
            );

            // People who just joined: make sure their devices are known.
            session.check_member_devices(&room).await;
            let encryption = session.client.encryption();
            let my_device = session.client.device_id().map(ToOwned::to_owned);
            let mut devices = Vec::new();
            for member in room.members(RoomMemberships::JOIN).await? {
                let user: OwnedUserId = member.user_id().to_owned();
                for device in encryption.get_user_devices(&user).await?.devices() {
                    let mine =
                        user == session.user_id && Some(device.device_id()) == my_device.as_deref();
                    if mine || device.is_deleted() || device.is_blacklisted() {
                        continue;
                    }
                    devices.push(device);
                }
            }
            if devices.is_empty() {
                tracing::debug!(room_id = %room.room_id(), "a signal with nobody to send it to");
                return Ok(0);
            }
            let failed = encryption
                .encrypt_and_send_raw_to_device(
                    devices.iter().collect(),
                    event_type,
                    content,
                    CollectStrategy::AllDevices,
                )
                .await?;
            if !failed.is_empty() {
                tracing::debug!(
                    failed = failed.len(),
                    of = devices.len(),
                    "a signal did not reach every device"
                );
            }
            Ok(u32::try_from(devices.len().saturating_sub(failed.len())).unwrap_or(u32::MAX))
        })
        .await
    }

    /// Signals of a room whose type starts with `type_prefix`, from people in
    /// the room. Starts with the last signal of each person from the past
    /// minute.
    pub async fn watch_signals(
        &self,
        room_id: &str,
        type_prefix: &str,
    ) -> Result<WrenStream<Signal>> {
        crate::boxed(async move {
            let session = self.session()?;
            let prefix = check_prefix(type_prefix)?;
            let room = session.room(room_id).await?;
            let room_id = room.room_id().to_string();
            let mut live = session.signals.tx.subscribe();
            let earlier = session.signals.recent(&room_id, &prefix);

            let (tx, rx) = mpsc::unbounded_channel();
            session.spawn(async move {
                let wanted = |s: &Signal| s.room_id == room_id && s.event_type.starts_with(&prefix);
                // Only people in the room right now.
                let allowed = |s: Signal| {
                    let room = room.clone();
                    async move {
                        let user: OwnedUserId = s.sender_id.as_str().try_into().ok()?;
                        // The member list may not be loaded yet: ask the server then.
                        let member = match room.get_member_no_sync(&user).await.ok().flatten() {
                            Some(member) => member,
                            None => room.get_member(&user).await.ok()??,
                        };
                        (*member.membership()
                            == matrix_sdk::ruma::events::room::member::MembershipState::Join)
                            .then_some(s)
                    }
                };
                for s in earlier {
                    if let Some(s) = allowed(s).await {
                        if tx.send(s).is_err() {
                            return;
                        }
                    }
                }
                loop {
                    let s = tokio::select! {
                        _ = tx.closed() => return,
                        s = live.recv() => match s {
                            Ok(s) => s,
                            Err(broadcast::error::RecvError::Lagged(_)) => continue,
                            Err(broadcast::error::RecvError::Closed) => return,
                        },
                    };
                    if !wanted(&s) {
                        continue;
                    }
                    if let Some(s) = allowed(s).await {
                        if tx.send(s).is_err() {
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
}

fn check_prefix(type_prefix: &str) -> Result<String> {
    let prefix = type_prefix.trim();
    if is_app_event_type(prefix) {
        Ok(prefix.to_owned())
    } else {
        Err(WrenError::invalid(format!(
            "the type prefix must start with \"{NS}\""
        )))
    }
}
