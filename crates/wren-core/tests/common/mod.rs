//! Helpers for the integration tests: fresh users, stream watchers, raw
//! server calls.

#![allow(dead_code)]

use std::{fmt::Debug, future::Future, path::Path, time::Duration};

use futures::StreamExt;
use tempfile::TempDir;
use tokio::{sync::watch, task::JoinHandle};
use wren_core::{
    Account, CoreConfig, MessageContent, MessageItem, SyncState, TimelineEntry, WrenCore,
    WrenStream,
};

/// How long one wait may take.
pub const TIMEOUT: Duration = Duration::from_secs(40);

/// How long a whole test may take.
pub const TEST_TIMEOUT: Duration = Duration::from_secs(240);

/// Every test user gets this password.
pub const PASSWORD: &str = "wren-test-password-8472";

pub fn homeserver() -> String {
    std::env::var("WREN_TEST_HOMESERVER").unwrap_or_else(|_| "http://127.0.0.1:8008".to_owned())
}

pub fn registration_token() -> String {
    std::env::var("WREN_TEST_REG_TOKEN").unwrap_or_else(|_| "wren-dev-token".to_owned())
}

pub fn http() -> reqwest::Client {
    reqwest::Client::builder()
        .timeout(Duration::from_secs(20))
        .build()
        .expect("http client")
}

/// Fail with a clear message when the test server is not running.
pub async fn ensure_server() {
    ensure_server_at(
        &homeserver(),
        "Start it with `docker compose -f wren/server/compose.dev.yml up -d` or set \
         WREN_TEST_HOMESERVER.",
    )
    .await;
}

pub async fn ensure_server_at(homeserver: &str, how_to_fix: &str) {
    let url = format!("{homeserver}/_matrix/client/versions");
    let answer = http()
        .get(&url)
        .timeout(Duration::from_secs(5))
        .send()
        .await;
    match answer {
        Ok(response) if response.status().is_success() => {}
        Ok(response) => panic!(
            "The Matrix test server at {homeserver} answered {} for /versions. {how_to_fix}",
            response.status()
        ),
        Err(error) => {
            panic!("Cannot reach the Matrix test server at {homeserver} ({error}). {how_to_fix}")
        }
    }
}

/// The full local stack, the one with a call (LiveKit) service:
/// `WREN_TEST_CALL_HOMESERVER`, default `http://localhost:8009`.
pub fn call_homeserver() -> String {
    std::env::var("WREN_TEST_CALL_HOMESERVER")
        .unwrap_or_else(|_| "http://localhost:8009".to_owned())
}

const CALL_STACK_HELP: &str = "This test needs the full local stack with calls. Start it with \
     `wren/server/local-up.sh` or set WREN_TEST_CALL_HOMESERVER and WREN_TEST_CALL_REG_TOKEN.";

/// The sign-up token of the full local stack: `WREN_TEST_CALL_REG_TOKEN`, or
/// `REGISTRATION_TOKEN` from `wren/server/.local/secrets.env`. Never printed.
pub fn call_registration_token() -> String {
    if let Ok(token) = std::env::var("WREN_TEST_CALL_REG_TOKEN") {
        return token;
    }
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../server/.local/secrets.env");
    let text = std::fs::read_to_string(&path).unwrap_or_else(|error| {
        panic!(
            "Cannot read {} ({error}). {CALL_STACK_HELP}",
            path.display()
        )
    });
    text.lines()
        .find_map(|line| line.trim().strip_prefix("REGISTRATION_TOKEN="))
        .map(|value| value.trim().trim_matches(['"', '\'']).to_owned())
        .filter(|value| !value.is_empty())
        .unwrap_or_else(|| {
            panic!(
                "No REGISTRATION_TOKEN in {}. {CALL_STACK_HELP}",
                path.display()
            )
        })
}

/// Like [`run`], for tests that use the full local stack.
pub async fn run_on_call_stack<F: Future<Output = ()>>(body: F) {
    init_logs();
    ensure_server_at(&call_homeserver(), CALL_STACK_HELP).await;
    if tokio::time::timeout(TEST_TIMEOUT, body).await.is_err() {
        panic!("the test took longer than {TEST_TIMEOUT:?}");
    }
}

/// Print SDK logs when `WREN_TEST_LOG` is set, for example
/// `WREN_TEST_LOG=matrix_sdk_crypto=debug,wren_core=trace`.
fn init_logs() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| {
        if let Ok(filter) = std::env::var("WREN_TEST_LOG") {
            let _ = tracing_subscriber::fmt()
                .with_env_filter(tracing_subscriber::EnvFilter::new(filter))
                .with_test_writer()
                .try_init();
        }
    });
}

/// Run a test body with a hard time limit.
pub async fn run<F: Future<Output = ()>>(body: F) {
    run_for(TEST_TIMEOUT, body).await;
}

/// Like [`run`], for a test that needs its own time limit (it sends
/// hundreds of messages).
pub async fn run_for<F: Future<Output = ()>>(limit: Duration, body: F) {
    init_logs();
    ensure_server().await;
    if tokio::time::timeout(limit, body).await.is_err() {
        panic!("the test took longer than {limit:?}");
    }
}

/// A call that must finish in time.
pub async fn t<T>(what: &str, fut: impl Future<Output = T>) -> T {
    match tokio::time::timeout(TIMEOUT, fut).await {
        Ok(value) => value,
        Err(_) => panic!("timed out: {what}"),
    }
}

pub fn random_hex(bytes: usize) -> String {
    let mut buf = vec![0u8; bytes];
    getrandom::fill(&mut buf).expect("random bytes");
    buf.iter().map(|b| format!("{b:02x}")).collect()
}

pub fn random_bytes(len: usize) -> Vec<u8> {
    let mut buf = vec![0u8; len];
    getrandom::fill(&mut buf).expect("random bytes");
    buf
}

/// A user name nobody has used before: `wren_<tag>_<random>`.
pub fn random_username(tag: &str) -> String {
    format!("wren_{tag}_{}", random_hex(5))
}

/// One signed-in device with its own data folder.
pub struct Device {
    pub core: WrenCore,
    pub dir: TempDir,
    pub account: Account,
    pub username: String,
}

impl Device {
    pub fn user_id(&self) -> &str {
        &self.account.user_id
    }

    /// The access token the core saved (to talk to the server directly).
    pub fn access_token(&self) -> String {
        access_token(self.dir.path())
    }
}

pub fn config(dir: &Path, device_name: &str) -> CoreConfig {
    CoreConfig {
        data_dir: dir.to_path_buf(),
        device_name: device_name.to_owned(),
    }
}

pub fn new_core(device_name: &str) -> (WrenCore, TempDir) {
    let dir = tempfile::tempdir().expect("temp dir");
    let core = WrenCore::new(config(dir.path(), device_name)).expect("new core");
    (core, dir)
}

/// Sign up a brand new user and wait until sync runs.
pub async fn register(tag: &str) -> Device {
    register_on(&homeserver(), &registration_token(), tag).await
}

/// Sign up a brand new user on the given server.
pub async fn register_on(homeserver: &str, registration_token: &str, tag: &str) -> Device {
    let username = random_username(tag);
    let (core, dir) = new_core(&format!("{tag} device 1"));
    let account = t(
        "register",
        core.register_with_token(homeserver, &username, PASSWORD, registration_token),
    )
    .await
    .expect("register");
    wait_running(&core).await;
    Device {
        core,
        dir,
        account,
        username,
    }
}

/// Sign an existing user in on one more device (fresh data folder).
pub async fn login(username: &str, device_name: &str) -> Device {
    let (core, dir) = new_core(device_name);
    let account = t(
        "login",
        core.login_password(&homeserver(), username, PASSWORD),
    )
    .await
    .expect("login");
    wait_running(&core).await;
    Device {
        core,
        dir,
        account,
        username: username.to_owned(),
    }
}

pub async fn wait_running(core: &WrenCore) {
    let mut states = Seen::new(core.sync_state());
    states
        .wait_latest("sync running", |s| (*s == SyncState::Running).then_some(()))
        .await;
}

/// The saved access token of a data folder.
pub fn access_token(data_dir: &Path) -> String {
    let text = std::fs::read_to_string(data_dir.join("session.json")).expect("session.json");
    let json: serde_json::Value = serde_json::from_str(&text).expect("session json");
    json["access_token"]
        .as_str()
        .expect("access_token")
        .to_owned()
}

fn client_url(segments: &[&str]) -> url::Url {
    let mut url = url::Url::parse(&homeserver()).expect("homeserver url");
    {
        let mut path = url.path_segments_mut().expect("path");
        path.pop_if_empty();
        path.extend(["_matrix", "client"]);
        path.extend(segments);
    }
    url
}

/// The event exactly as the server stores it.
pub async fn raw_event(token: &str, room_id: &str, event_id: &str) -> serde_json::Value {
    let url = client_url(&["v3", "rooms", room_id, "event", event_id]);
    let response = http()
        .get(url)
        .bearer_auth(token)
        .send()
        .await
        .expect("get event");
    assert!(
        response.status().is_success(),
        "get event failed: {}",
        response.status()
    );
    response.json().await.expect("event json")
}

/// `GET /_matrix/client/<segments>` on the dev server: status and JSON body.
pub async fn get_json(token: &str, segments: &[&str]) -> (u16, serde_json::Value) {
    let response = http()
        .get(client_url(segments))
        .bearer_auth(token)
        .send()
        .await
        .expect("get");
    let status = response.status().as_u16();
    (
        status,
        response.json().await.unwrap_or(serde_json::Value::Null),
    )
}

/// Decode base64 (the URL kind, as used in tokens). Bad characters are skipped.
pub fn base64url_decode(text: &str) -> Vec<u8> {
    let mut out = Vec::new();
    let (mut buf, mut bits) = (0u32, 0u32);
    for c in text.bytes() {
        let value = match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'-' | b'+' => 62,
            b'_' | b'/' => 63,
            _ => continue,
        };
        buf = (buf << 6) | u32::from(value);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((buf >> bits) as u8);
            buf &= (1 << bits) - 1;
        }
    }
    out
}

/// HTTP status of `/account/whoami` for a token (200 = still valid).
pub async fn whoami_status(token: &str) -> u16 {
    let url = client_url(&["v3", "account", "whoami"]);
    http()
        .get(url)
        .bearer_auth(token)
        .send()
        .await
        .expect("whoami")
        .status()
        .as_u16()
}

/// Get a one-time login token for a signed-in user (what a single sign-on
/// page hands to the app at the end).
pub async fn login_token(token: &str, username: &str) -> String {
    let url = client_url(&["v1", "login", "get_token"]);
    let first = http()
        .post(url.clone())
        .bearer_auth(token)
        .json(&serde_json::json!({}))
        .send()
        .await
        .expect("get_token");
    let status = first.status();
    let body: serde_json::Value = first.json().await.expect("get_token json");
    if status.is_success() {
        return body["login_token"]
            .as_str()
            .expect("login_token")
            .to_owned();
    }
    // The server wants the password once more.
    let session = body["session"]
        .as_str()
        .unwrap_or_else(|| panic!("get_token: {body}"));
    let second = http()
        .post(url)
        .bearer_auth(token)
        .json(&serde_json::json!({
            "auth": {
                "type": "m.login.password",
                "identifier": { "type": "m.id.user", "user": username },
                "password": PASSWORD,
                "session": session,
            }
        }))
        .send()
        .await
        .expect("get_token with password");
    let status = second.status();
    let body: serde_json::Value = second.json().await.expect("get_token json");
    assert!(status.is_success(), "get_token failed: {status} {body}");
    body["login_token"]
        .as_str()
        .expect("login_token")
        .to_owned()
}

/// Collects everything a stream emits, in the background, so nothing is
/// missed between two checks.
pub struct Seen<T> {
    rx: watch::Receiver<Vec<T>>,
    task: JoinHandle<()>,
}

impl<T> Drop for Seen<T> {
    fn drop(&mut self) {
        self.task.abort();
    }
}

impl<T: Clone + Debug + Send + Sync + 'static> Seen<T> {
    pub fn new(mut stream: WrenStream<T>) -> Self {
        let (tx, rx) = watch::channel(Vec::new());
        let task = tokio::spawn(async move {
            while let Some(item) = stream.next().await {
                tx.send_modify(|all| all.push(item));
            }
            // Keep the sender alive so waiters time out instead of failing
            // on a closed channel.
            std::future::pending::<()>().await;
        });
        Self { rx, task }
    }

    /// Wait until `check` finds what it looks for in everything seen so far.
    pub async fn wait<R>(&mut self, what: &str, check: impl Fn(&[T]) -> Option<R>) -> R {
        let found = tokio::time::timeout(TIMEOUT, async {
            loop {
                {
                    let all = self.rx.borrow_and_update();
                    if let Some(result) = check(&all) {
                        return result;
                    }
                }
                if self.rx.changed().await.is_err() {
                    std::future::pending::<()>().await;
                }
            }
        })
        .await;
        match found {
            Ok(result) => result,
            Err(_) => {
                let all = self.rx.borrow();
                panic!(
                    "timed out waiting for: {what}\n{} items seen, the last one:\n{:#?}",
                    all.len(),
                    all.last()
                );
            }
        }
    }

    /// Wait until the newest item passes `check`.
    pub async fn wait_latest<R>(&mut self, what: &str, check: impl Fn(&T) -> Option<R>) -> R {
        self.wait(what, |all| all.last().and_then(&check)).await
    }

    /// Wait until any item seen so far passes `check`.
    pub async fn wait_any<R>(&mut self, what: &str, check: impl Fn(&T) -> Option<R>) -> R {
        self.wait(what, |all| all.iter().find_map(&check)).await
    }

    pub fn all(&self) -> Vec<T> {
        self.rx.borrow().clone()
    }

    pub fn latest(&self) -> Option<T> {
        self.rx.borrow().last().cloned()
    }
}

/// The messages of a timeline snapshot.
pub fn messages(entries: &[TimelineEntry]) -> Vec<&MessageItem> {
    entries
        .iter()
        .filter_map(|entry| match entry {
            TimelineEntry::Message(message) => Some(message),
            _ => None,
        })
        .collect()
}

/// The text of a message, if it is a text message.
pub fn text_of(message: &MessageItem) -> Option<&str> {
    match &message.content {
        MessageContent::Text { body, .. } => Some(body),
        _ => None,
    }
}

/// The text message with this exact body.
pub fn find_text<'a>(entries: &'a [TimelineEntry], body: &str) -> Option<&'a MessageItem> {
    messages(entries)
        .into_iter()
        .find(|message| text_of(message) == Some(body))
}

/// The message with this event id.
pub fn find_event<'a>(entries: &'a [TimelineEntry], event_id: &str) -> Option<&'a MessageItem> {
    messages(entries)
        .into_iter()
        .find(|message| message.event_id.as_deref() == Some(event_id))
}

/// A room with A and B both joined. Returns the room id.
pub async fn shared_room(a: &Device, b: &Device, name: &str) -> String {
    let room_id = t(
        "create room",
        a.core.create_room(name, vec![b.user_id().to_owned()], None),
    )
    .await
    .expect("create room");
    join_invited(a, b, &room_id).await;
    room_id
}

/// B was invited to A's room: B joins, and A waits until it knows.
pub async fn join_invited(a: &Device, b: &Device, room_id: &str) {
    let mut b_rooms = Seen::new(b.core.watch_rooms());
    b_rooms
        .wait_latest("B sees the invite", |rooms| {
            rooms
                .iter()
                .any(|room| room.id == room_id && room.is_invite)
                .then_some(())
        })
        .await;
    t("accept invite", b.core.accept_invite(room_id))
        .await
        .expect("accept invite");
    b_rooms
        .wait_latest("B is in the room", |rooms| {
            rooms
                .iter()
                .any(|room| room.id == room_id && !room.is_invite)
                .then_some(())
        })
        .await;

    // A has to know B joined before it sends anything.
    let mut a_rooms = Seen::new(a.core.watch_rooms());
    a_rooms
        .wait_latest("A sees B joined", |rooms| {
            rooms
                .iter()
                .any(|room| room.id == room_id && room.joined_members == 2)
                .then_some(())
        })
        .await;
}

/// Send a text and wait until the server has it. Returns the event id.
pub async fn send_and_wait(
    device: &Device,
    timeline: &mut Seen<Vec<TimelineEntry>>,
    room_id: &str,
    body: &str,
) -> String {
    t("send text", device.core.send_text(room_id, body))
        .await
        .expect("send text");
    let body = body.to_owned();
    timeline
        .wait_latest("the message is sent", |entries| {
            find_text(entries, &body)
                .filter(|message| message.send_state == wren_core::SendState::Sent)
                .and_then(|message| message.event_id.clone())
        })
        .await
}
