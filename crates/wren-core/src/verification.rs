//! Encryption upkeep: the recovery key and device checks (emoji compare).

use std::{
    sync::{Arc, Weak},
    time::Duration,
};

use futures::StreamExt;
use matrix_sdk::{
    encryption::{
        recovery::RecoveryState as SdkRecoveryState,
        verification::{
            CancelInfo, SasState, SasVerification, VerificationRequest, VerificationRequestState,
        },
        VerificationState as SdkVerificationState,
    },
    ruma::events::key::verification::{
        request::ToDeviceKeyVerificationRequestEvent, VerificationMethod,
    },
    Client,
};
use tokio_stream::wrappers::{BroadcastStream, WatchStream};

use crate::{
    core::{Channels, Session},
    error::{Result, WrenError},
    types::*,
    WrenCore, WrenStream,
};

/// One device check that is going on.
pub(crate) struct VerificationFlow {
    request: VerificationRequest,
    /// Set once both sides agreed to compare emojis.
    sas: Option<SasVerification>,
}

impl WrenCore {
    /// Set up the recovery key: creates the secret storage and the key
    /// backup, uploads the keys this device has, and returns the recovery
    /// key. Show it to the user once; it is not stored anywhere.
    pub async fn enable_recovery(&self) -> Result<String> {
        crate::boxed(async move {
            let session = self.session()?;
            let encryption = session.client.encryption();
            // Cross-signing keys are made in the background right after sign-in.
            wait_for_set_up(&encryption).await;
            let key = encryption
                .recovery()
                .enable()
                .wait_for_backups_to_upload()
                .await?;
            Ok(key)
        })
        .await
    }

    /// Enter the recovery key on a new device: brings back the encryption
    /// identity and the key backup, so old messages can be read and this
    /// device counts as verified.
    pub async fn recover(&self, recovery_key: &str) -> Result<()> {
        crate::boxed(async move {
            let session = self.session()?;
            let key = recovery_key.trim();
            if key.is_empty() {
                return Err(WrenError::WrongRecoveryKey);
            }
            let encryption = session.client.encryption();
            wait_for_set_up(&encryption).await;
            encryption.recovery().recover(key).await?;

            // Rooms that are open right now may show unreadable messages. Get
            // their keys from the backup straight away.
            let rooms: Vec<matrix_sdk::ruma::OwnedRoomId> = session
                .subscribed_rooms
                .lock()
                .map(|rooms| rooms.iter().cloned().collect())
                .unwrap_or_default();
            let client = session.client.clone();
            session.spawn(async move {
                crate::app_events::fetch_keys_for_rooms(&client, rooms).await;
            });
            Ok(())
        })
        .await
    }

    /// Is a recovery key set up, and does this device have everything? The
    /// current state comes first.
    pub fn recovery_state(&self) -> WrenStream<RecoveryState> {
        Box::pin(WatchStream::new(self.inner.channels.recovery.subscribe()))
    }

    /// Is this device trusted by the user's own account? The current state
    /// comes first.
    pub fn verification_state(&self) -> WrenStream<VerificationState> {
        Box::pin(WatchStream::new(
            self.inner.channels.verification.subscribe(),
        ))
    }

    /// The steps of device checks, for checks this device started and for
    /// checks other devices ask for. Only events from now on.
    pub fn verification_events(&self) -> WrenStream<VerificationEvent> {
        let receiver = self.inner.channels.verification_events.subscribe();
        Box::pin(BroadcastStream::new(receiver).filter_map(|event| async move { event.ok() }))
    }

    /// Ask the user's other devices to check this one. Returns the flow id.
    ///
    /// Next: the other device gets [`VerificationEvent::Requested`] and
    /// accepts; then both get [`VerificationEvent::Emojis`], both call
    /// [`confirm_emojis`](WrenCore::confirm_emojis), both get
    /// [`VerificationEvent::Done`].
    pub async fn request_self_verification(&self) -> Result<String> {
        crate::boxed(async move {
            let session = self.session()?;
            let request = new_self_request(&session.client, &session.user_id).await?;

            let flow_id = request.flow_id().to_owned();
            track_request(&session, self.inner.channels.clone(), request);
            Ok(flow_id)
        })
        .await
    }

    /// Say yes to a check another device asked for.
    pub async fn accept_verification(&self, flow_id: &str) -> Result<()> {
        crate::boxed(async move {
            let request = self.session()?.flow_request(flow_id)?;
            request
                .accept_with_methods(vec![VerificationMethod::SasV1])
                .await
                .map_err(verification_error)
        })
        .await
    }

    /// The emojis are the same on both devices.
    pub async fn confirm_emojis(&self, flow_id: &str) -> Result<()> {
        crate::boxed(async move {
            let sas =
                self.session()?
                    .flow_sas(flow_id)?
                    .ok_or_else(|| WrenError::Verification {
                        details: "there are no emojis to confirm yet".to_owned(),
                    })?;
            sas.confirm().await.map_err(verification_error)
        })
        .await
    }

    /// Stop a check (also the way to say "the emojis do not match").
    pub async fn cancel_verification(&self, flow_id: &str) -> Result<()> {
        crate::boxed(async move {
            let session = self.session()?;
            match session.flow_sas(flow_id)? {
                Some(sas) => sas.cancel().await.map_err(verification_error),
                None => session
                    .flow_request(flow_id)?
                    .cancel()
                    .await
                    .map_err(verification_error),
            }
        })
        .await
    }
}

fn verification_error(error: matrix_sdk::Error) -> WrenError {
    WrenError::Verification {
        details: WrenError::from(error).to_string(),
    }
}

impl Session {
    fn flow_request(&self, flow_id: &str) -> Result<VerificationRequest> {
        self.verifications
            .lock()
            .ok()
            .and_then(|flows| flows.get(flow_id).map(|flow| flow.request.clone()))
            .ok_or_else(|| WrenError::not_found("this device check"))
    }

    fn flow_sas(&self, flow_id: &str) -> Result<Option<SasVerification>> {
        self.verifications
            .lock()
            .ok()
            .and_then(|flows| flows.get(flow_id).map(|flow| flow.sas.clone()))
            .ok_or_else(|| WrenError::not_found("this device check"))
    }
}

/// Start the background jobs for recovery state, verification state and
/// incoming device checks.
pub(crate) fn spawn_encryption_tasks(session: &Arc<Session>, channels: Arc<Channels>) {
    let client = session.client.clone();

    // Recovery state.
    {
        let channels = channels.clone();
        let recovery = client.encryption().recovery();
        channels
            .recovery
            .send_replace(map_recovery_state(recovery.state()));
        let mut states = Box::pin(recovery.state_stream());
        session.spawn(async move {
            while let Some(state) = states.next().await {
                channels.recovery.send_replace(map_recovery_state(state));
            }
        });
    }

    // Is this device verified?
    {
        let channels = channels.clone();
        let mut states = client.encryption().verification_state();
        channels
            .verification
            .send_replace(map_verification_state(states.get()));
        session.spawn(async move {
            while let Some(state) = states.next().await {
                channels
                    .verification
                    .send_replace(map_verification_state(state));
            }
        });
    }

    // Somebody joined, left or was invited: look at the devices of that
    // room again before the next message goes out.
    {
        let weak: Weak<Session> = Arc::downgrade(session);
        let handle = client.add_event_handler(
            move |_: matrix_sdk::ruma::events::room::member::SyncRoomMemberEvent,
                  room: matrix_sdk::Room| {
                let weak = weak.clone();
                async move {
                    if let Some(session) = weak.upgrade() {
                        if let Ok(mut checks) = session.device_checks.lock() {
                            checks.remove(room.room_id());
                        }
                    }
                }
            },
        );
        drop(handle);
    }

    // Another device of this user asks for a check.
    {
        let weak: Weak<Session> = Arc::downgrade(session);
        let handle = client.add_event_handler(
            move |event: ToDeviceKeyVerificationRequestEvent, client: Client| {
                let weak = weak.clone();
                let channels = channels.clone();
                async move {
                    let Some(session) = weak.upgrade() else {
                        return;
                    };
                    let flow_id = event.content.transaction_id.to_string();
                    let Some(request) = client
                        .encryption()
                        .get_verification_request(&event.sender, &flow_id)
                        .await
                    else {
                        // The SDK drops a request from a device it has not
                        // heard of yet (one that signed in a moment ago).
                        if event.sender == session.user_id {
                            ask_to_retry(&client, &event).await;
                        }
                        return;
                    };
                    // Only checks between the user's own devices are handled.
                    if !request.is_self_verification() {
                        return;
                    }
                    let _ = channels
                        .verification_events
                        .send(VerificationEvent::Requested {
                            flow_id,
                            from_device: event.content.from_device.to_string(),
                        });
                    track_request(&session, channels, request);
                }
            },
        );
        // The handler lives as long as the client; nothing to clean up.
        drop(handle);
    }
}

/// Wait until the SDK has finished setting up encryption after a sign-in,
/// but not forever.
async fn wait_for_set_up(encryption: &matrix_sdk::encryption::Encryption) {
    let set_up = encryption.wait_for_e2ee_initialization_tasks();
    if tokio::time::timeout(crate::core::E2EE_SETUP_WAIT, set_up)
        .await
        .is_err()
    {
        tracing::warn!("the encryption set-up is slow, going on without waiting");
    }
}

/// How long a message may wait for the device look-up below.
const DEVICE_CHECK_TIMEOUT: Duration = Duration::from_secs(8);
/// How many people without a known device are looked up in one go.
const DEVICE_CHECK_MAX_USERS: usize = 20;

impl Session {
    /// Call before sending into a room. Makes sure we know the devices of
    /// the people in an encrypted room, so the new message can be read by
    /// all of them.
    ///
    /// The Matrix SDK asks the server for somebody's devices once and then
    /// trusts the server to report changes. One case slips through: a
    /// person was invited before they had any device (a new account that
    /// has not signed in yet). They sign in, they join, and the first
    /// messages sent to them cannot be read, because the SDK still thinks
    /// they have no device. So: for people in the room for whom we know no
    /// device at all, ask the server again. This runs when the people in the
    /// room changed, not on every message, and never holds a message back
    /// for long.
    pub(crate) async fn check_member_devices(&self, room: &matrix_sdk::Room) {
        use matrix_sdk::RoomMemberships;
        use matrix_sdk_ui::sync_service::State;

        if !room.encryption_state().is_encrypted() {
            return;
        }
        // Offline: the message waits in the send queue anyway; do not hold
        // up the "sending" row for a look-up that cannot work.
        if !matches!(self.sync_service.state().get(), State::Running) {
            return;
        }
        let counts = (room.joined_members_count(), room.invited_members_count());
        let known = self
            .device_checks
            .lock()
            .ok()
            .and_then(|checks| checks.get(room.room_id()).copied());
        if known == Some(counts) {
            return;
        }

        let look_up = async {
            let encryption = self.client.encryption();
            let members = match room.members(RoomMemberships::ACTIVE).await {
                Ok(members) => members,
                Err(_) => room
                    .members_no_sync(RoomMemberships::ACTIVE)
                    .await
                    .unwrap_or_default(),
            };
            let mut asked = 0;
            for member in members {
                let user_id = member.user_id();
                if user_id == self.user_id {
                    continue;
                }
                let has_devices = match encryption.get_user_devices(user_id).await {
                    Ok(devices) => devices.devices().next().is_some(),
                    Err(_) => true,
                };
                if has_devices {
                    continue;
                }
                if asked == DEVICE_CHECK_MAX_USERS {
                    break;
                }
                asked += 1;
                tracing::debug!(%user_id, "no device known, asking the server again");
                if let Err(error) = encryption.request_user_identity(user_id).await {
                    tracing::debug!(%error, %user_id, "could not look up devices");
                }
            }
        };
        if tokio::time::timeout(DEVICE_CHECK_TIMEOUT, look_up)
            .await
            .is_ok()
        {
            if let Ok(mut checks) = self.device_checks.lock() {
                checks.insert(room.room_id().to_owned(), counts);
            }
        }
    }
}

/// How often a check is asked again by itself when the other device says
/// "I did not know you yet, ask again".
const MAX_RETRIES: u32 = 2;

/// The cancel code that means "ask again".
fn retry_code() -> String {
    crate::app_type("verification.retry")
}

/// Make a new "please check me" request to the user's other devices.
async fn new_self_request(
    client: &Client,
    user_id: &matrix_sdk::ruma::UserId,
) -> Result<VerificationRequest> {
    let encryption = client.encryption();
    tracing::trace!("verification: waiting for the encryption set-up");
    wait_for_set_up(&encryption).await;

    // Ask the server first, so the request goes to the devices that exist
    // now and not to an old list.
    tracing::trace!("verification: refreshing the device list");
    let identity = match encryption.request_user_identity(user_id).await {
        Ok(Some(identity)) => Some(identity),
        _ => encryption.get_user_identity(user_id).await.ok().flatten(),
    };
    let identity = identity.ok_or_else(|| WrenError::Verification {
        details: "this account has no encryption identity yet".to_owned(),
    })?;
    tracing::trace!("verification: sending the request");
    identity
        .request_verification_with_methods(vec![VerificationMethod::SasV1])
        .await
        .map_err(|e| WrenError::Verification {
            details: e.to_string(),
        })
}

/// A request came from a device this one did not know, so the SDK threw it
/// away. Learn about the device, then tell it to ask once more. A Wren
/// client does that by itself; other clients show the check as stopped.
async fn ask_to_retry(client: &Client, event: &ToDeviceKeyVerificationRequestEvent) {
    use std::collections::BTreeMap;

    use matrix_sdk::ruma::{
        api::client::to_device::send_event_to_device::v3::Request, events::AnyToDeviceEventContent,
        serde::Raw, to_device::DeviceIdOrAllDevices, TransactionId,
    };

    if let Err(error) = client
        .encryption()
        .request_user_identity(&event.sender)
        .await
    {
        tracing::debug!(%error, "could not refresh the device list");
    }
    let content = serde_json::json!({
        "transaction_id": event.content.transaction_id,
        "code": retry_code(),
        "reason": "The device was not known yet. Please ask again.",
    });
    let Ok(content) = serde_json::from_value::<Raw<AnyToDeviceEventContent>>(content) else {
        return;
    };
    let mut messages = BTreeMap::new();
    messages.insert(
        event.sender.clone(),
        BTreeMap::from([(
            DeviceIdOrAllDevices::DeviceId(event.content.from_device.clone()),
            content,
        )]),
    );
    let request = Request::new_raw(
        "m.key.verification.cancel".into(),
        TransactionId::new(),
        messages,
    );
    if let Err(error) = client.send(request).await {
        tracing::warn!(%error, "could not ask the other device to retry the check");
    }
}

/// Remember a check and follow it to its end in the background.
fn track_request(session: &Arc<Session>, channels: Arc<Channels>, request: VerificationRequest) {
    // The id the app knows this check by. It stays the same when the check
    // is asked again under the hood.
    let flow_id = request.flow_id().to_owned();
    if let Ok(mut flows) = session.verifications.lock() {
        if flows.contains_key(&flow_id) {
            return;
        }
        flows.insert(
            flow_id.clone(),
            VerificationFlow {
                request: request.clone(),
                sas: None,
            },
        );
    }
    let weak = Arc::downgrade(session);
    let client = session.client.clone();
    let user_id = session.user_id.clone();
    session.spawn(async move {
        let mut request = request;
        let mut retries = 0;
        let end = loop {
            match follow_request(&weak, &channels, &flow_id, &request).await {
                FlowEnd::Retry if retries < MAX_RETRIES => {
                    retries += 1;
                    match new_self_request(&client, &user_id).await {
                        Ok(again) => {
                            let Some(session) = weak.upgrade() else {
                                return;
                            };
                            if let Ok(mut flows) = session.verifications.lock() {
                                flows.insert(
                                    flow_id.clone(),
                                    VerificationFlow {
                                        request: again.clone(),
                                        sas: None,
                                    },
                                );
                            }
                            request = again;
                        }
                        Err(error) => break FlowEnd::Cancelled(error.to_string()),
                    }
                }
                FlowEnd::Retry => {
                    break FlowEnd::Cancelled("The other device did not answer.".to_owned());
                }
                end => break end,
            }
        };
        if let Some(session) = weak.upgrade() {
            if let Ok(mut flows) = session.verifications.lock() {
                flows.remove(&flow_id);
            }
        }
        let event = match end {
            FlowEnd::Done => VerificationEvent::Done { flow_id },
            FlowEnd::Cancelled(reason) => VerificationEvent::Cancelled { flow_id, reason },
            FlowEnd::Retry => VerificationEvent::Cancelled {
                flow_id,
                reason: String::new(),
            },
        };
        let _ = channels.verification_events.send(event);
    });
}

enum FlowEnd {
    Done,
    Cancelled(String),
    /// The other device asked us to send the request once more.
    Retry,
}

fn cancel_reason(info: &CancelInfo) -> String {
    if info.cancelled_by_us() {
        format!("Stopped on this device: {}", info.reason())
    } else {
        format!("Stopped by the other device: {}", info.reason())
    }
}

async fn follow_request(
    session: &Weak<Session>,
    channels: &Channels,
    flow_id: &str,
    request: &VerificationRequest,
) -> FlowEnd {
    let mut changes = Box::pin(request.changes());
    // Look at the state as it is now first: it may have moved on before we
    // started to listen.
    let mut next = Some(request.state());
    loop {
        let state = match next.take() {
            Some(state) => state,
            None => match changes.next().await {
                Some(state) => state,
                None => return FlowEnd::Cancelled("The check ended unexpectedly.".to_owned()),
            },
        };
        match state {
            VerificationRequestState::Created { .. }
            | VerificationRequestState::Requested { .. } => {}
            VerificationRequestState::Ready { .. } => {
                // The side that asked starts the emoji compare.
                if request.we_started() {
                    match request.start_sas().await {
                        Ok(Some(sas)) => return follow_sas(session, channels, flow_id, sas).await,
                        Ok(None) => {}
                        Err(error) => {
                            let _ = request.cancel().await;
                            return FlowEnd::Cancelled(verification_error(error).to_string());
                        }
                    }
                }
            }
            VerificationRequestState::Transitioned { verification } => {
                return match verification.sas() {
                    Some(sas) => follow_sas(session, channels, flow_id, sas).await,
                    None => {
                        let _ = request.cancel().await;
                        FlowEnd::Cancelled("Only the emoji check is supported.".to_owned())
                    }
                };
            }
            VerificationRequestState::Done => return FlowEnd::Done,
            VerificationRequestState::Cancelled(info) => {
                // "I did not know your device yet, ask again."
                let asked_to_retry = request.we_started()
                    && !info.cancelled_by_us()
                    && info.cancel_code().as_str() == retry_code();
                return if asked_to_retry {
                    FlowEnd::Retry
                } else {
                    FlowEnd::Cancelled(cancel_reason(&info))
                };
            }
        }
    }
}

async fn follow_sas(
    session: &Weak<Session>,
    channels: &Channels,
    flow_id: &str,
    sas: SasVerification,
) -> FlowEnd {
    if let Some(session) = session.upgrade() {
        if let Ok(mut flows) = session.verifications.lock() {
            if let Some(flow) = flows.get_mut(flow_id) {
                flow.sas = Some(sas.clone());
            }
        }
    }

    let mut changes = Box::pin(sas.changes());
    // The side that did not start the compare has to agree to it.
    if !sas.we_started() {
        if let Err(error) = sas.accept().await {
            let _ = sas.cancel().await;
            return FlowEnd::Cancelled(verification_error(error).to_string());
        }
    }

    let mut shown = false;
    let mut next = Some(sas.state());
    loop {
        let state = match next.take() {
            Some(state) => state,
            None => match changes.next().await {
                Some(state) => state,
                None => return FlowEnd::Cancelled("The check ended unexpectedly.".to_owned()),
            },
        };
        match state {
            SasState::KeysExchanged { .. } if !shown => match sas.emoji() {
                Some(emojis) => {
                    shown = true;
                    let _ = channels
                        .verification_events
                        .send(VerificationEvent::Emojis {
                            flow_id: flow_id.to_owned(),
                            emojis: emojis
                                .iter()
                                .map(|emoji| VerificationEmoji {
                                    symbol: emoji.symbol.to_owned(),
                                    description: emoji.description.to_owned(),
                                })
                                .collect(),
                        });
                }
                None => {
                    let _ = sas.cancel().await;
                    return FlowEnd::Cancelled("The other device cannot show emojis.".to_owned());
                }
            },
            SasState::Done { .. } => return FlowEnd::Done,
            SasState::Cancelled(info) => return FlowEnd::Cancelled(cancel_reason(&info)),
            _ => {}
        }
    }
}

fn map_recovery_state(state: SdkRecoveryState) -> RecoveryState {
    match state {
        SdkRecoveryState::Unknown => RecoveryState::Unknown,
        SdkRecoveryState::Enabled => RecoveryState::Enabled,
        SdkRecoveryState::Disabled => RecoveryState::Disabled,
        SdkRecoveryState::Incomplete => RecoveryState::Incomplete,
    }
}

fn map_verification_state(state: SdkVerificationState) -> VerificationState {
    match state {
        SdkVerificationState::Unknown => VerificationState::Unknown,
        SdkVerificationState::Verified => VerificationState::Verified,
        SdkVerificationState::Unverified => VerificationState::Unverified,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn state_mapping() {
        assert_eq!(
            map_recovery_state(SdkRecoveryState::Unknown),
            RecoveryState::Unknown
        );
        assert_eq!(
            map_recovery_state(SdkRecoveryState::Enabled),
            RecoveryState::Enabled
        );
        assert_eq!(
            map_recovery_state(SdkRecoveryState::Disabled),
            RecoveryState::Disabled
        );
        assert_eq!(
            map_recovery_state(SdkRecoveryState::Incomplete),
            RecoveryState::Incomplete
        );
        assert_eq!(
            map_verification_state(SdkVerificationState::Verified),
            VerificationState::Verified
        );
        assert_eq!(
            map_verification_state(SdkVerificationState::Unverified),
            VerificationState::Unverified
        );
        assert_eq!(
            map_verification_state(SdkVerificationState::Unknown),
            VerificationState::Unknown
        );
    }

    #[tokio::test]
    async fn needs_a_signed_in_user() {
        let dir = tempfile::tempdir().unwrap();
        let core = WrenCore::new(CoreConfig {
            data_dir: dir.path().to_path_buf(),
            device_name: "Unit test".into(),
        })
        .unwrap();
        assert_eq!(core.enable_recovery().await, Err(WrenError::NotLoggedIn));
        assert_eq!(core.recover("x").await, Err(WrenError::NotLoggedIn));
        assert_eq!(
            core.request_self_verification().await,
            Err(WrenError::NotLoggedIn)
        );
        assert_eq!(core.confirm_emojis("f").await, Err(WrenError::NotLoggedIn));
        // The state streams work without a user and start as "unknown".
        assert_eq!(
            core.recovery_state().next().await,
            Some(RecoveryState::Unknown)
        );
        assert_eq!(
            core.verification_state().next().await,
            Some(VerificationState::Unknown)
        );
    }
}
