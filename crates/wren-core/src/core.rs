//! The main type, sign-in and sign-out, and the background tasks that keep
//! the public streams fresh.

use std::{
    collections::{BTreeSet, HashMap, HashSet},
    path::PathBuf,
    sync::{Arc, Mutex as StdMutex, RwLock as StdRwLock},
    time::Duration,
};

use matrix_sdk::{
    authentication::matrix::MatrixSession,
    encryption::{BackupDownloadStrategy, EncryptionSettings},
    ruma::{
        api::client::{
            account::register,
            session::get_login_types::v3::LoginType,
            uiaa::{AuthData, AuthType, Dummy, RegistrationToken},
        },
        assign, OwnedEventId, OwnedRoomId, OwnedUserId,
    },
    Client, SessionChange, SessionMeta, SessionTokens, SqliteStoreConfig,
};
use matrix_sdk_ui::{
    sync_service::{State as SdkSyncState, SyncService},
    Timeline,
};
use tokio::{
    sync::{broadcast, watch, Mutex as AsyncMutex},
    task::JoinHandle,
};
use tokio_stream::wrappers::WatchStream;

use crate::{
    error::{Result, WrenError},
    search::SearchStatus,
    secret_store::{hex_decode, new_store_passphrase, FileSecretStore, SecretStore, StoredSession},
    types::*,
    verification::VerificationFlow,
    WrenStream,
};

/// How long the end of a session waits for its background work to end. It
/// takes a moment only; this is for work that hangs.
const TASKS_END_WAIT: Duration = Duration::from_secs(5);

/// How long single sign-on waits for the browser before giving up.
const SSO_TIMEOUT: Duration = Duration::from_secs(600);

/// The Matrix core of Wren. Cheap to clone, safe to share between tasks.
///
/// One `WrenCore` is one user on one device. Everything it keeps on disk
/// lives in [`CoreConfig::data_dir`].
#[derive(Clone)]
pub struct WrenCore {
    pub(crate) inner: Arc<Inner>,
}

impl std::fmt::Debug for WrenCore {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("WrenCore")
            .field("data_dir", &self.inner.config.data_dir)
            .field("account", &self.account())
            .finish_non_exhaustive()
    }
}

/// The channels behind the public streams. They outlive a session, so a
/// stream taken before sign-in keeps working after it.
pub(crate) struct Channels {
    pub(crate) sync_state: watch::Sender<SyncState>,
    pub(crate) rooms: watch::Sender<Vec<RoomSummary>>,
    pub(crate) recovery: watch::Sender<RecoveryState>,
    pub(crate) verification: watch::Sender<VerificationState>,
    pub(crate) verification_events: broadcast::Sender<VerificationEvent>,
    pub(crate) search: watch::Sender<SearchStatus>,
}

impl Channels {
    #[cfg(test)]
    pub(crate) fn for_tests() -> Self {
        Self::new()
    }

    fn new() -> Self {
        Self {
            sync_state: watch::Sender::new(SyncState::Idle),
            rooms: watch::Sender::new(Vec::new()),
            recovery: watch::Sender::new(RecoveryState::Unknown),
            verification: watch::Sender::new(VerificationState::Unknown),
            verification_events: broadcast::Sender::new(64),
            search: watch::Sender::new(SearchStatus::default()),
        }
    }

    fn reset(&self) {
        self.sync_state.send_replace(SyncState::Idle);
        self.rooms.send_replace(Vec::new());
        self.recovery.send_replace(RecoveryState::Unknown);
        self.verification.send_replace(VerificationState::Unknown);
        self.search.send_replace(SearchStatus::default());
    }
}

pub(crate) struct Inner {
    pub(crate) config: CoreConfig,
    pub(crate) secrets: Arc<dyn SecretStore>,
    pub(crate) session: StdRwLock<Option<Arc<Session>>>,
    pub(crate) account: StdRwLock<Option<Account>>,
    /// Only one sign-in, restore or sign-out runs at a time.
    lifecycle: AsyncMutex<()>,
    pub(crate) channels: Arc<Channels>,
    /// The search index of the signed-in account, once it was started.
    pub(crate) search: StdRwLock<Option<Arc<crate::search::Search>>>,
    /// Search starts and stops one at a time.
    pub(crate) search_lock: AsyncMutex<()>,
    /// Settings of search that only tests change.
    pub(crate) search_knobs: StdMutex<crate::search::Knobs>,
}

impl Drop for Inner {
    fn drop(&mut self) {
        // Best effort: stop the sync when the last handle goes away. Apps
        // should call `shutdown()` themselves before they quit.
        let session = self.session.write().ok().and_then(|mut guard| guard.take());
        if let Some(session) = session {
            session.tasks.abort();
            if let Ok(handle) = tokio::runtime::Handle::try_current() {
                handle.spawn(async move { stop_sync(&session.sync_service).await });
            }
        }
    }
}

/// One signed-in client with its sync and caches.
pub(crate) struct Session {
    pub(crate) client: Client,
    pub(crate) sync_service: Arc<SyncService>,
    pub(crate) user_id: OwnedUserId,
    /// One live timeline per room, made on first use.
    pub(crate) timelines: AsyncMutex<HashMap<OwnedRoomId, Arc<Timeline>>>,
    /// Who watches the timelines, and which of them a jump made long.
    pub(crate) timeline_use: StdMutex<crate::timeline::TimelineUse>,
    /// Loading older messages happens one at a time.
    pub(crate) paginate_lock: Arc<AsyncMutex<()>>,
    /// Rooms the sync keeps fully up to date (opened timelines, app data).
    pub(crate) subscribed_rooms: StdMutex<BTreeSet<OwnedRoomId>>,
    /// Direct chats found or made in this session, by the other person.
    pub(crate) dm_rooms: StdMutex<HashMap<OwnedUserId, OwnedRoomId>>,
    /// Makes `create_dm` run one at a time.
    pub(crate) dm_lock: AsyncMutex<()>,
    /// Shared rooms opened in this session, by their address.
    pub(crate) shared_rooms: StdMutex<HashMap<String, OwnedRoomId>>,
    /// Makes `open_shared_room` run one at a time.
    pub(crate) shared_room_lock: AsyncMutex<()>,
    /// Device checks that are going on, by flow id.
    pub(crate) verifications: StdMutex<HashMap<String, VerificationFlow>>,
    /// True once the first sync has brought the rooms of this account.
    pub(crate) rooms_ready: watch::Sender<bool>,
    /// App events this device deleted. The server confirms a delete a
    /// moment later; until then this keeps them out of `load_app_events`.
    pub(crate) deleted_app_events: StdMutex<HashSet<String>>,
    /// Per room: app events this device sent, oldest first, that the sync
    /// has not brought back yet. `load_app_events` adds them.
    pub(crate) sent_app_events: StdMutex<HashMap<OwnedRoomId, Vec<OwnedEventId>>>,
    /// Per room: how many people were in it (joined, invited) when we last
    /// made sure we know everybody's devices. See `check_member_devices`.
    pub(crate) device_checks: StdMutex<HashMap<OwnedRoomId, (u64, u64)>>,
    /// Short-lived messages from other devices (see `signals.rs`).
    pub(crate) signals: Arc<crate::signals::Signals>,
    /// Room types that are wiped from this device once I am out of them.
    pub(crate) forget_types: Arc<StdMutex<BTreeSet<String>>>,
    /// True once the task that wipes such rooms runs.
    pub(crate) forget_watch: std::sync::atomic::AtomicBool,
    /// The room keys that came since the session started, for search to
    /// take over (see `search::key_stream`). Gone once search took it, or
    /// found that it is turned off.
    pub(crate) early_keys: StdMutex<Option<crate::search::KeyStream>>,
    tasks: Tasks,
}

/// The background work of one session.
#[derive(Default)]
struct Tasks(StdMutex<Vec<JoinHandle<()>>>);

impl Tasks {
    fn spawn(&self, fut: impl std::future::Future<Output = ()> + Send + 'static) {
        let handle = tokio::spawn(fut);
        if let Ok(mut tasks) = self.0.lock() {
            tasks.retain(|t| !t.is_finished());
            tasks.push(handle);
        }
    }

    /// Tells all work to stop. Work that is in the middle of a step still
    /// ends that step, and can send something after this returned.
    fn abort(&self) -> Vec<JoinHandle<()>> {
        let tasks = match self.0.lock() {
            Ok(mut tasks) => std::mem::take(&mut *tasks),
            Err(_) => Vec::new(),
        };
        for task in &tasks {
            task.abort();
        }
        tasks
    }

    /// Stops all work and waits until it has ended: after this it sends
    /// nothing any more. Not for use inside such work.
    async fn stop(&self) {
        let ended = futures::future::join_all(self.abort());
        if tokio::time::timeout(TASKS_END_WAIT, ended).await.is_err() {
            tracing::warn!("some background work did not end in time");
        }
    }
}

impl Session {
    pub(crate) fn spawn(&self, fut: impl std::future::Future<Output = ()> + Send + 'static) {
        self.tasks.spawn(fut);
    }

    async fn stop(&self) {
        stop_sync(&self.sync_service).await;
        self.tasks.stop().await;
        self.timelines.lock().await.clear();
        if let Ok(mut flows) = self.verifications.lock() {
            flows.clear();
        }
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        self.tasks.abort();
    }
}

impl WrenCore {
    /// Make a core that keeps its session in a file inside `data_dir`.
    ///
    /// Does not touch the network. Creates the folder if needed.
    pub fn new(config: CoreConfig) -> Result<Self> {
        let secrets = Arc::new(FileSecretStore::new(&config.data_dir));
        Self::with_secret_store(config, secrets)
    }

    /// Same as [`WrenCore::new`] but with your own place for the saved
    /// session (for example the OS keychain).
    pub fn with_secret_store(config: CoreConfig, secrets: Arc<dyn SecretStore>) -> Result<Self> {
        if config.data_dir.as_os_str().is_empty() {
            return Err(WrenError::invalid("the data folder is empty"));
        }
        std::fs::create_dir_all(&config.data_dir)?;
        std::fs::create_dir_all(config.data_dir.join(MEDIA_DIR))?;
        Ok(Self {
            inner: Arc::new(Inner {
                config,
                secrets,
                session: StdRwLock::new(None),
                account: StdRwLock::new(None),
                lifecycle: AsyncMutex::new(()),
                channels: Arc::new(Channels::new()),
                search: StdRwLock::new(None),
                search_lock: AsyncMutex::new(()),
                search_knobs: StdMutex::new(crate::search::Knobs::default()),
            }),
        })
    }

    /// The signed-in user, if any.
    pub fn account(&self) -> Option<Account> {
        self.inner.account.read().ok().and_then(|a| a.clone())
    }

    /// Which ways to sign in a server offers. Works without being signed in.
    pub async fn login_methods(&self, homeserver: &str) -> Result<LoginMethods> {
        crate::boxed(async move {
            let client = Client::builder()
                .server_name_or_homeserver_url(homeserver.trim())
                .build()
                .await?;
            let response = client.matrix_auth().get_login_types().await?;
            Ok(login_methods_from(&response.flows))
        })
        .await
    }

    /// Come back as the user saved in `data_dir`, if there is one, and start
    /// syncing. Returns `None` when nobody is saved.
    ///
    /// Works offline: the account comes from disk and sync starts as soon as
    /// the server can be reached.
    pub async fn restore(&self) -> Result<Option<Account>> {
        crate::boxed(async move {
            let _guard = self.inner.lifecycle.lock().await;
            if self.current_session().is_some() {
                return Ok(self.account());
            }
            let Some(stored) = self.inner.secrets.load()? else {
                return Ok(None);
            };

            let store = NewStore {
                passphrase: stored.store_passphrase.clone(),
                id: stored.store_id.clone(),
            };
            let client = self.build_client(&stored.homeserver, &store, false).await?;
            let session = MatrixSession {
                meta: SessionMeta {
                    user_id: stored.user_id.as_str().try_into()?,
                    device_id: stored.device_id.as_str().into(),
                },
                tokens: SessionTokens {
                    access_token: stored.access_token.clone(),
                    refresh_token: stored.refresh_token.clone(),
                },
            };
            client.restore_session(session).await?;
            let account = self.start_session(client, &stored).await?;
            Ok(Some(account))
        })
        .await
    }

    /// Sign in with name and password. Saves the session and starts syncing.
    pub async fn login_password(
        &self,
        homeserver: &str,
        username: &str,
        password: &str,
    ) -> Result<Account> {
        crate::boxed(async move {
            let _guard = self.inner.lifecycle.lock().await;
            let (client, store) = self.fresh_client(homeserver).await?;

            let result = client
                .matrix_auth()
                .login_username(username.trim(), password)
                .initial_device_display_name(&self.inner.config.device_name)
                .send()
                .await;
            if let Err(error) = result {
                drop(client);
                self.wipe_local_data();
                return Err(match WrenError::from(error) {
                    WrenError::Forbidden { .. } | WrenError::NotFound { .. } => {
                        WrenError::WrongCredentials
                    }
                    other => other,
                });
            }
            self.finish_login(client, store).await
        })
        .await
    }

    /// Make a new account on a server that asks for a sign-up token (test and
    /// dev servers). Leaves the user signed in and syncing.
    pub async fn register_with_token(
        &self,
        homeserver: &str,
        username: &str,
        password: &str,
        registration_token: &str,
    ) -> Result<Account> {
        crate::boxed(async move {
            let _guard = self.inner.lifecycle.lock().await;
            let (client, store) = self.fresh_client(homeserver).await?;

            match self
                .run_registration(&client, username.trim(), password, registration_token)
                .await
            {
                Ok(()) => self.finish_login(client, store).await,
                Err(error) => {
                    drop(client);
                    self.wipe_local_data();
                    Err(error)
                }
            }
        })
        .await
    }

    /// Sign in through the server's single sign-on page (`m.login.sso`).
    ///
    /// `open_url` gets the address to open in the system browser. A small
    /// web server on `127.0.0.1` waits for the browser to come back with the
    /// login token. Gives up after ten minutes.
    pub async fn sso_login<F>(
        &self,
        homeserver: &str,
        idp_id: Option<String>,
        open_url: F,
    ) -> Result<Account>
    where
        F: FnOnce(String) + Send + 'static,
    {
        crate::boxed(async move {
            let _guard = self.inner.lifecycle.lock().await;
            let (client, store) = self.fresh_client(homeserver).await?;

            let auth = client.matrix_auth();
            let mut builder = auth
                .login_sso(move |url: String| async move {
                    open_url(url);
                    Ok(())
                })
                .initial_device_display_name(&self.inner.config.device_name);
            if let Some(idp_id) = idp_id.as_deref() {
                builder = builder.identity_provider_id(idp_id);
            }

            let result = match tokio::time::timeout(SSO_TIMEOUT, builder.send()).await {
                Ok(Ok(_)) => Ok(()),
                Ok(Err(error)) => Err(WrenError::from(error)),
                Err(_) => Err(WrenError::Timeout),
            };
            if let Err(error) = result {
                drop(client);
                self.wipe_local_data();
                return Err(error);
            }
            self.finish_login(client, store).await
        })
        .await
    }

    /// Sign out: tell the server, stop syncing and delete everything this
    /// user has on this device (session, databases, media cache).
    ///
    /// Also works when nobody is signed in; then it only cleans up.
    pub async fn logout(&self) -> Result<()> {
        crate::boxed(async move {
            let _guard = self.inner.lifecycle.lock().await;
            // The session goes first: a search that is just about to
            // start finds nobody signed in and opens nothing.
            let session = self.take_session();
            // The search index is a copy of what this account can read:
            // it goes with the account.
            self.search_stop().await;
            if let Some(session) = session {
                session.stop().await;
                match tokio::time::timeout(Duration::from_secs(15), session.client.logout()).await {
                    Ok(Ok(())) => {}
                    Ok(Err(error)) => tracing::warn!(%error, "server sign-out failed"),
                    Err(_) => tracing::warn!("server sign-out timed out"),
                }
            }
            self.inner.secrets.clear()?;
            self.wipe_local_data();
            if let Ok(mut account) = self.inner.account.write() {
                *account = None;
            }
            self.inner.channels.reset();
            Ok(())
        })
        .await
    }

    /// Stop syncing and close the session without signing out. The saved
    /// session stays, so [`WrenCore::restore`] brings it back.
    ///
    /// Call this before the app quits.
    pub async fn shutdown(&self) {
        crate::boxed(async move {
            let _guard = self.inner.lifecycle.lock().await;
            // The session first, as in `logout`.
            let session = self.take_session();
            self.search_stop().await;
            if let Some(session) = session {
                session.stop().await;
            }
            if let Ok(mut account) = self.inner.account.write() {
                *account = None;
            }
            self.inner.channels.reset();
        })
        .await
    }

    /// What the background sync is doing. The current state comes first.
    pub fn sync_state(&self) -> WrenStream<SyncState> {
        Box::pin(WatchStream::new(self.inner.channels.sync_state.subscribe()))
    }

    // ---- helpers -------------------------------------------------------

    pub(crate) fn current_session(&self) -> Option<Arc<Session>> {
        self.inner.session.read().ok().and_then(|s| s.clone())
    }

    /// The active session, or "not signed in".
    pub(crate) fn session(&self) -> Result<Arc<Session>> {
        self.current_session().ok_or(WrenError::NotLoggedIn)
    }

    fn take_session(&self) -> Option<Arc<Session>> {
        self.inner.session.write().ok().and_then(|mut s| s.take())
    }

    /// The folder that holds one sub-folder of databases per sign-in.
    fn store_dir(&self) -> PathBuf {
        self.inner.config.data_dir.join(STORE_DIR)
    }

    pub(crate) fn media_dir(&self) -> PathBuf {
        self.inner.config.data_dir.join(MEDIA_DIR)
    }

    /// Delete the databases, the media cache and the search index (not the
    /// saved session).
    fn wipe_local_data(&self) {
        let search_dir = self.inner.config.data_dir.join(crate::search::SEARCH_DIR);
        for dir in [self.store_dir(), self.media_dir(), search_dir] {
            if let Err(error) = std::fs::remove_dir_all(&dir) {
                if error.kind() != std::io::ErrorKind::NotFound {
                    tracing::warn!(%error, ?dir, "could not delete local data");
                }
            }
        }
        let _ = std::fs::create_dir_all(self.media_dir());
    }

    /// A client for a brand new sign-in, with a brand new store secret.
    async fn fresh_client(&self, homeserver: &str) -> Result<(Client, NewStore)> {
        if self.current_session().is_some() || self.inner.secrets.load()?.is_some() {
            return Err(WrenError::AlreadyLoggedIn);
        }
        let homeserver = homeserver.trim();
        if homeserver.is_empty() {
            return Err(WrenError::invalid("the server address is empty"));
        }
        // Leftovers of a sign-in that never finished cannot be opened again
        // (their secret was never saved), so start clean.
        self.wipe_local_data();
        let store = NewStore {
            passphrase: new_store_passphrase()?,
            // A new folder name for every try. A database that is deleted
            // while it still closes must never share its path with a new
            // one: SQLite would then delete the new one's side files.
            id: new_store_passphrase()?.chars().take(16).collect(),
        };
        let client = self.build_client(homeserver, &store, true).await?;
        Ok((client, store))
    }

    async fn build_client(
        &self,
        homeserver: &str,
        store: &NewStore,
        discover: bool,
    ) -> Result<Client> {
        let key = hex_decode(&store.passphrase)
            .filter(|key| key.len() == 32)
            .ok_or_else(|| WrenError::storage("the saved database secret is damaged"))?;
        // The name comes from disk: it must be a plain name, not a path.
        let plain_name = !store.id.is_empty()
            && store.id.len() <= 64
            && store.id.chars().all(|c| c.is_ascii_alphanumeric());
        if !plain_name {
            return Err(WrenError::storage(
                "the saved database folder name is damaged",
            ));
        }
        let store_dir = self.store_dir().join(&store.id);
        std::fs::create_dir_all(&store_dir)?;
        let store_config = SqliteStoreConfig::new(&store_dir).key(Some(&key));

        let builder = Client::builder()
            .sqlite_store_with_config_and_cache_path(store_config, None::<PathBuf>)
            .with_encryption_settings(EncryptionSettings {
                auto_enable_cross_signing: true,
                auto_enable_backups: true,
                backup_download_strategy: BackupDownloadStrategy::AfterDecryptionFailure,
            })
            .handle_refresh_tokens();
        let builder = if discover {
            // Accepts "example.org" as well as a full URL.
            builder.server_name_or_homeserver_url(homeserver)
        } else {
            builder.homeserver_url(homeserver)
        };
        Ok(builder.build().await?)
    }

    /// Matrix sign-up with the "user-interactive auth" dance. We can do the
    /// token step and the dummy step, nothing else.
    async fn run_registration(
        &self,
        client: &Client,
        username: &str,
        password: &str,
        registration_token: &str,
    ) -> Result<()> {
        let mut request = assign!(register::v3::Request::new(), {
            username: Some(username.to_owned()),
            password: Some(password.to_owned()),
            initial_device_display_name: Some(self.inner.config.device_name.clone()),
        });
        let mut token_sent = false;

        // Every round the server either lets us in or names the next step.
        for _ in 0..6 {
            let error = match client.matrix_auth().register(request.clone()).await {
                Ok(_) => {
                    return if client.matrix_auth().logged_in() {
                        Ok(())
                    } else {
                        Err(WrenError::UnsupportedLoginFlow {
                            details: "the server did not sign the new user in".to_owned(),
                        })
                    };
                }
                Err(error) => error,
            };
            let Some(info) = error.as_uiaa_response() else {
                return Err(error.into());
            };

            let token_done = info.completed.contains(&AuthType::RegistrationToken);
            if token_sent && !token_done {
                return Err(WrenError::BadRegistrationToken);
            }

            let stage = next_registration_stage(
                info.flows.iter().map(|flow| flow.stages.as_slice()),
                &info.completed,
            )
            .ok_or_else(|| WrenError::UnsupportedLoginFlow {
                details: format!(
                    "needs {}",
                    info.flows
                        .iter()
                        .map(|f| f
                            .stages
                            .iter()
                            .map(|s| s.as_str())
                            .collect::<Vec<_>>()
                            .join("+"))
                        .collect::<Vec<_>>()
                        .join(" or ")
                ),
            })?;

            let session = info.session.clone();
            request.auth = Some(match stage {
                AuthType::RegistrationToken => {
                    token_sent = true;
                    AuthData::RegistrationToken(assign!(
                        RegistrationToken::new(registration_token.to_owned()),
                        { session }
                    ))
                }
                _ => AuthData::Dummy(assign!(Dummy::new(), { session })),
            });
        }
        Err(WrenError::UnsupportedLoginFlow {
            details: "too many sign-up steps".to_owned(),
        })
    }

    /// Save the new session and start syncing.
    async fn finish_login(&self, client: Client, store: NewStore) -> Result<Account> {
        let Some(session) = client.matrix_auth().session() else {
            drop(client);
            self.wipe_local_data();
            return Err(WrenError::other("the server did not open a session"));
        };
        let stored = StoredSession {
            homeserver: client.homeserver().to_string(),
            user_id: session.meta.user_id.to_string(),
            device_id: session.meta.device_id.to_string(),
            access_token: session.tokens.access_token,
            refresh_token: session.tokens.refresh_token,
            store_passphrase: store.passphrase,
            store_id: store.id,
        };
        self.inner.secrets.save(&stored)?;

        // A brand new device: wait until its encryption is set up (keys on
        // the server, cross-signing, key backup) before saying "signed in".
        // Without this, somebody who invites this user right now would not
        // see the device, and their first messages could not be read here.
        let encryption = client.encryption();
        let set_up = encryption.wait_for_e2ee_initialization_tasks();
        if tokio::time::timeout(E2EE_SETUP_WAIT, set_up).await.is_err() {
            tracing::warn!("the encryption set-up is slow, going on without waiting");
        }
        self.start_session(client, &stored).await
    }

    /// Wire a signed-in client into the core: sync, room list, state streams.
    async fn start_session(&self, client: Client, stored: &StoredSession) -> Result<Account> {
        let user_id: OwnedUserId = stored.user_id.as_str().try_into()?;
        let sync_service = SyncService::builder(client.clone())
            .with_offline_mode()
            .build()
            .await
            .map_err(|e| WrenError::other(format!("could not set up sync: {e}")))?;
        let sync_service = Arc::new(sync_service);
        // Before the first sync, so that no key that comes is missed.
        let early_keys = crate::search::key_stream(&client).await;

        let session = Arc::new(Session {
            client: client.clone(),
            sync_service: sync_service.clone(),
            user_id: user_id.clone(),
            timelines: AsyncMutex::new(HashMap::new()),
            timeline_use: StdMutex::new(crate::timeline::TimelineUse::default()),
            paginate_lock: Arc::new(AsyncMutex::new(())),
            subscribed_rooms: StdMutex::new(BTreeSet::new()),
            dm_rooms: StdMutex::new(HashMap::new()),
            dm_lock: AsyncMutex::new(()),
            shared_rooms: StdMutex::new(HashMap::new()),
            shared_room_lock: AsyncMutex::new(()),
            verifications: StdMutex::new(HashMap::new()),
            rooms_ready: watch::Sender::new(false),
            deleted_app_events: StdMutex::new(HashSet::new()),
            sent_app_events: StdMutex::new(HashMap::new()),
            device_checks: StdMutex::new(HashMap::new()),
            signals: crate::signals::Signals::new(),
            forget_types: Arc::new(StdMutex::new(BTreeSet::new())),
            forget_watch: std::sync::atomic::AtomicBool::new(false),
            early_keys: StdMutex::new(Some(early_keys)),
            tasks: Tasks::default(),
        });
        crate::signals::listen(&client, session.signals.clone());
        let channels = self.inner.channels.clone();

        // Sync state.
        {
            let channels = channels.clone();
            let client = client.clone();
            let mut states = sync_service.state();
            channels
                .sync_state
                .send_replace(map_sync_state(&states.get()));
            session.spawn(async move {
                while let Some(state) = states.next().await {
                    if matches!(state, SdkSyncState::Running) {
                        // Sending stops by itself when the network goes away.
                        // Back online: send what is still waiting.
                        client.send_queue().set_enabled(true).await;
                    }
                    channels.sync_state.send_replace(map_sync_state(&state));
                }
            });
        }

        // Saved tokens must follow token refreshes; a dead token is reported
        // through the sync state.
        {
            let channels = channels.clone();
            let secrets = self.inner.secrets.clone();
            let client = client.clone();
            let mut changes = client.subscribe_to_session_changes();
            let mut stored = stored.clone();
            session.spawn(async move {
                loop {
                    match changes.recv().await {
                        Ok(SessionChange::TokensRefreshed) => {
                            if let Some(tokens) = client.session_tokens() {
                                stored.access_token = tokens.access_token;
                                stored.refresh_token = tokens.refresh_token;
                                if let Err(error) = secrets.save(&stored) {
                                    tracing::error!(%error, "could not save refreshed tokens");
                                }
                            }
                        }
                        Ok(SessionChange::UnknownToken(_)) => {
                            channels.sync_state.send_replace(SyncState::Error(
                                WrenError::SessionExpired.to_string(),
                            ));
                        }
                        Err(broadcast::error::RecvError::Lagged(_)) => continue,
                        Err(broadcast::error::RecvError::Closed) => break,
                    }
                }
            });
        }

        crate::rooms::spawn_room_list_task(&session, channels.clone());
        crate::verification::spawn_encryption_tasks(&session, channels.clone());

        let account = Account {
            user_id: stored.user_id.clone(),
            display_name: fetch_display_name(&client).await,
            device_id: stored.device_id.clone(),
            homeserver: stored.homeserver.clone(),
        };
        if let Ok(mut slot) = self.inner.account.write() {
            *slot = Some(account.clone());
        }
        if let Ok(mut slot) = self.inner.session.write() {
            *slot = Some(session);
        }

        sync_service.start().await;
        Ok(account)
    }

    pub(crate) fn set_account_display_name(&self, name: Option<String>) {
        if let Ok(mut slot) = self.inner.account.write() {
            if let Some(account) = slot.as_mut() {
                account.display_name = name;
            }
        }
    }
}

/// Stop the sync and wait until it has really stopped.
///
/// The SDK tells its two sync loops to stop with a message. A loop that
/// was started a moment ago does not listen yet; then the message is lost
/// and the SDK waits forever. Two guards against that:
///
/// 1. A sync that has not finished its first round yet gets a moment to do
///    so. By then both loops listen.
/// 2. When stopping still takes long, the room list loop is told again.
async fn stop_sync(sync_service: &SyncService) {
    use matrix_sdk_ui::room_list_service::State as RoomListState;

    let room_list = sync_service.room_list_service();
    let mut rounds = room_list.state();
    let just_started = |state: &RoomListState| matches!(state, RoomListState::Init);
    if matches!(sync_service.state().get(), SdkSyncState::Running) && just_started(&rounds.get()) {
        let first_round = async {
            while let Some(state) = rounds.next().await {
                if !just_started(&state) {
                    break;
                }
            }
        };
        let _ = tokio::time::timeout(FIRST_SYNC_ROUND_WAIT, first_round).await;
    }

    let stop = sync_service.stop();
    tokio::pin!(stop);
    for _ in 0..40 {
        if tokio::time::timeout(Duration::from_millis(250), &mut stop)
            .await
            .is_ok()
        {
            return;
        }
        let _ = room_list.stop_sync();
    }
    tracing::error!("the sync did not stop in time");
}

/// How long a stop waits for a sync that was started a moment ago.
const FIRST_SYNC_ROUND_WAIT: Duration = Duration::from_secs(3);

/// How long a sign-in waits for the first encryption set-up.
pub(crate) const E2EE_SETUP_WAIT: Duration = Duration::from_secs(20);

/// Where the databases of one sign-in live, and the secret that opens them.
struct NewStore {
    passphrase: String,
    id: String,
}

const STORE_DIR: &str = "store";
const MEDIA_DIR: &str = "media";

async fn fetch_display_name(client: &Client) -> Option<String> {
    match tokio::time::timeout(Duration::from_secs(5), client.account().get_display_name()).await {
        Ok(Ok(name)) => name,
        Ok(Err(error)) => {
            tracing::debug!(%error, "could not load the display name");
            None
        }
        Err(_) => None,
    }
}

fn map_sync_state(state: &SdkSyncState) -> SyncState {
    match state {
        SdkSyncState::Idle | SdkSyncState::Terminated => SyncState::Idle,
        SdkSyncState::Running => SyncState::Running,
        SdkSyncState::Offline => SyncState::Offline,
        SdkSyncState::Error(error) => SyncState::Error(error.to_string()),
    }
}

fn login_methods_from(flows: &[LoginType]) -> LoginMethods {
    let mut methods = LoginMethods::default();
    for flow in flows {
        match flow {
            LoginType::Password(_) => methods.password = true,
            LoginType::Sso(sso) => {
                methods.sso = true;
                methods
                    .sso_providers
                    .extend(sso.identity_providers.iter().map(|p| SsoProvider {
                        id: p.id.clone(),
                        name: p.name.clone(),
                    }));
            }
            _ => {}
        }
    }
    methods
}

/// Pick the next sign-up step we can do: the first step that is not done yet
/// of the first flow made only of steps we know (token, dummy).
fn next_registration_stage<'a>(
    flows: impl Iterator<Item = &'a [AuthType]>,
    completed: &[AuthType],
) -> Option<AuthType> {
    let supported =
        |stage: &AuthType| matches!(stage, AuthType::RegistrationToken | AuthType::Dummy);
    for stages in flows {
        if !stages.iter().all(supported) {
            continue;
        }
        if let Some(stage) = stages.iter().find(|s| !completed.contains(s)) {
            return Some(stage.clone());
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use futures::StreamExt;
    use matrix_sdk::ruma::api::client::session::get_login_types::v3::{
        IdentityProvider, PasswordLoginType, SsoLoginType,
    };

    use super::*;

    fn config(dir: &std::path::Path) -> CoreConfig {
        CoreConfig {
            data_dir: dir.to_path_buf(),
            device_name: "Unit test".into(),
        }
    }

    #[tokio::test]
    async fn new_makes_dirs_and_has_no_account() {
        let dir = tempfile::tempdir().unwrap();
        let data_dir = dir.path().join("nested").join("wren");
        let core = WrenCore::new(config(&data_dir)).unwrap();
        assert!(data_dir.is_dir());
        assert_eq!(core.account(), None);
        // Nothing saved: restore gives None and does not need a network.
        assert_eq!(core.restore().await.unwrap(), None);
        // Calls that need a user say so.
        assert_eq!(core.session().err(), Some(WrenError::NotLoggedIn));
    }

    #[tokio::test]
    async fn sync_state_starts_idle() {
        let dir = tempfile::tempdir().unwrap();
        let core = WrenCore::new(config(dir.path())).unwrap();
        let mut states = core.sync_state();
        assert_eq!(states.next().await, Some(SyncState::Idle));
    }

    #[tokio::test]
    async fn restore_refuses_a_damaged_saved_session() {
        let saved = |store_passphrase: &str, store_id: &str| StoredSession {
            homeserver: "http://127.0.0.1:1".into(),
            user_id: "@ana:localhost".into(),
            device_id: "DEVICE".into(),
            access_token: "token".into(),
            refresh_token: None,
            store_passphrase: store_passphrase.into(),
            store_id: store_id.into(),
        };
        let good_secret = new_store_passphrase().unwrap();
        // A folder name that is really a path must never be used.
        for (secret, id) in [
            (good_secret.as_str(), "../outside"),
            (good_secret.as_str(), ""),
            (good_secret.as_str(), "a/b"),
            ("not-hex", "abc123"),
        ] {
            let dir = tempfile::tempdir().unwrap();
            let core = WrenCore::new(config(dir.path())).unwrap();
            core.inner.secrets.save(&saved(secret, id)).unwrap();
            let result = core.restore().await;
            assert!(
                matches!(result, Err(WrenError::Storage { .. })),
                "{id:?}: {result:?}"
            );
            assert!(!dir.path().join("outside").exists());
        }
    }

    #[tokio::test]
    async fn logout_without_session_just_cleans_up() {
        let dir = tempfile::tempdir().unwrap();
        let core = WrenCore::new(config(dir.path())).unwrap();
        std::fs::create_dir_all(dir.path().join(STORE_DIR)).unwrap();
        std::fs::write(dir.path().join(STORE_DIR).join("junk"), b"x").unwrap();
        core.logout().await.unwrap();
        assert!(!dir.path().join(STORE_DIR).exists());
    }

    #[test]
    fn empty_data_dir_is_rejected() {
        let result = WrenCore::new(CoreConfig {
            data_dir: PathBuf::new(),
            device_name: "x".into(),
        });
        assert!(matches!(result, Err(WrenError::InvalidInput { .. })));
    }

    #[test]
    fn login_methods_mapping() {
        let mut sso = SsoLoginType::new();
        sso.identity_providers = vec![IdentityProvider::new(
            "rauthy".to_owned(),
            "Company login".to_owned(),
        )];
        let flows = vec![
            LoginType::Password(PasswordLoginType::new()),
            LoginType::Sso(sso),
        ];
        let methods = login_methods_from(&flows);
        assert!(methods.password);
        assert!(methods.sso);
        assert_eq!(
            methods.sso_providers,
            vec![SsoProvider {
                id: "rauthy".into(),
                name: "Company login".into()
            }]
        );

        let none = login_methods_from(&[]);
        assert!(!none.password && !none.sso && none.sso_providers.is_empty());
    }

    #[test]
    fn registration_stage_choice() {
        let token = [AuthType::RegistrationToken];
        let token_then_dummy = [AuthType::RegistrationToken, AuthType::Dummy];
        let captcha = [AuthType::ReCaptcha];

        // The dev server: one flow with just the token.
        assert_eq!(
            next_registration_stage([&token[..]].into_iter(), &[]),
            Some(AuthType::RegistrationToken)
        );
        // Token done, dummy still open.
        assert_eq!(
            next_registration_stage(
                [&token_then_dummy[..]].into_iter(),
                &[AuthType::RegistrationToken]
            ),
            Some(AuthType::Dummy)
        );
        // Flows we cannot do are skipped.
        assert_eq!(
            next_registration_stage([&captcha[..], &token[..]].into_iter(), &[]),
            Some(AuthType::RegistrationToken)
        );
        assert_eq!(
            next_registration_stage([&captcha[..]].into_iter(), &[]),
            None
        );
    }

    /// Signing out empties the room list. Work that was in the middle of a
    /// step must not fill it again after that.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn stopped_work_sends_nothing_any_more() {
        let rooms = watch::Sender::new(0);
        let (busy, mut is_busy) = tokio::sync::mpsc::channel(1);
        let tasks = Tasks::default();
        let sender = rooms.clone();
        tasks.spawn(async move {
            busy.send(()).await.unwrap();
            // A long step without a pause, on a slow computer.
            std::thread::sleep(Duration::from_millis(300));
            sender.send_replace(7);
            std::future::pending::<()>().await;
        });
        tasks.spawn(std::future::pending());
        is_busy.recv().await.unwrap();
        tasks.stop().await;
        rooms.send_replace(0);
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_eq!(*rooms.borrow(), 0);
    }

    #[test]
    fn sync_state_mapping() {
        assert_eq!(map_sync_state(&SdkSyncState::Idle), SyncState::Idle);
        assert_eq!(map_sync_state(&SdkSyncState::Terminated), SyncState::Idle);
        assert_eq!(map_sync_state(&SdkSyncState::Running), SyncState::Running);
        assert_eq!(map_sync_state(&SdkSyncState::Offline), SyncState::Offline);
    }
}
