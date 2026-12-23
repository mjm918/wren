//! Guest links for Wren.
//!
//! A teammate copies a link like `https://team.example.com/meet/<id>#<secret>`.
//! Whoever opens it gets a small web page, types a name and asks to join.
//! Somebody in the meeting lets them in, and only then does this service give
//! out a pass for the call server, for that one meeting.
//!
//! - The apps prove that they are in a meeting with their own pass for its
//!   call. It is signed with the secret this service and the chat server
//!   share with the call server. Guests' passes do not count.
//! - The key of the call comes locked. The secret that opens it is the part of
//!   the link after the "#", which browsers do not send to any server.
//! - Nothing is written to disk, and no names or ids go to the log.

pub mod doors;

use std::{
    net::{IpAddr, Ipv6Addr, SocketAddr},
    path::PathBuf,
    sync::{Arc, Mutex, MutexGuard},
    time::{Duration, Instant},
};

use axum::{
    extract::{ConnectInfo, FromRequestParts, Path, Query, State},
    http::{header, request::Parts, HeaderName, HeaderValue, StatusCode},
    response::{Html, IntoResponse, Response},
    routing::{get, post, put},
    Json, Router,
};
use livekit_api::{
    access_token::{AccessToken, TokenVerifier, VideoGrants},
    services::room::{RemoveParticipantOptions, RoomClient},
};
use serde::Deserialize;
use serde_json::json;
use tokio::sync::watch;
use tower_http::{limit::RequestBodyLimitLayer, services::ServeDir, set_header::SetResponseHeaderLayer, timeout::TimeoutLayer};

use doors::{Doors, Eviction, LockedKey, Refusal, GUEST_PREFIX};

/// A question about news is held open this long. Shorter than the 30 seconds
/// after which some web servers in front of us give up.
const HOLD: Duration = Duration::from_secs(25);
/// No request may take longer than this, so nobody can keep us waiting by
/// sending one very slowly.
const LONGEST: Duration = Duration::from_secs(35);
/// A guest's page uses its pass right away. While connected, the call server
/// renews it by itself.
const PASS_TIME: Duration = Duration::from_secs(120);

pub struct Config {
    /// The address of the call server as the guests' browsers reach it.
    pub call_url: String,
    /// The same server as this service reaches it.
    pub call_api: String,
    pub api_key: String,
    pub api_secret: String,
    /// The folder with the built web page.
    pub web: PathBuf,
}

pub struct App {
    config: Config,
    doors: Mutex<Doors>,
    rooms: RoomClient,
    index: String,
}

type Shared = Arc<App>;

impl App {
    pub fn new(config: Config) -> Shared {
        let rooms = RoomClient::with_api_key(&config.call_api, &config.api_key, &config.api_secret).with_failover(false);
        let index = std::fs::read_to_string(config.web.join("index.html")).unwrap_or_default();
        Arc::new(Self { config, doors: Mutex::default(), rooms, index })
    }

    fn doors(&self) -> MutexGuard<'_, Doors> {
        self.doors.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Takes guests off the call server. LiveKit's own cloud also stops their
    /// old passes here; a server of your own does not, so `keep_tidy` keeps at it.
    async fn evict(&self, evictions: Vec<Eviction>) {
        for e in evictions {
            let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64);
            let options = RemoveParticipantOptions { revoke_token_ts: now, ..Default::default() };
            match self.rooms.remove_participant_with_options(&e.room, &e.identity, options).await {
                Ok(()) => {}
                // Not in the call (any more). That is what we wanted.
                Err(e) if e.to_string().contains("not_found") => {}
                Err(_) => eprintln!("could not take a guest off the call server"),
            }
        }
    }

    /// Runs forever: forgets who is gone, and looks into every call for guests
    /// who may not be there. A pass that was once good can bring a guest back:
    /// after being taken out, after saying "I left", after the meeting, or
    /// after this service was started again. So it is not the pass that
    /// counts, but whether they are let in right now.
    pub async fn keep_tidy(self: Shared) {
        let mut every = tokio::time::interval(Duration::from_secs(3));
        every.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        let mut worked = true;
        loop {
            every.tick().await;
            self.doors().sweep(Instant::now());
            let round = async { self.evict(self.strays().await?).await; Some(()) };
            let works = tokio::time::timeout(Duration::from_secs(20), round).await.ok().flatten().is_some();
            if worked != works {
                eprintln!("{}", if works { "the call server answers again" } else { "the call server does not answer: cannot check who is in the calls" });
            }
            worked = works;
        }
    }

    /// Guests in a call who are not let in there (any more).
    async fn strays(&self) -> Option<Vec<Eviction>> {
        let mut strays = Vec::new();
        for room in self.rooms.list_rooms(Vec::new()).await.ok()? {
            // A call can end in between. Then nobody is in it.
            let people = self.rooms.list_participants(&room.name).await.unwrap_or_default();
            let doors = self.doors();
            strays.extend(people.into_iter().map(|p| p.identity).filter(|i| i.starts_with(GUEST_PREFIX) && !doors.is_in(&room.name, i)).map(|identity| Eviction { room: room.name.clone(), identity }));
        }
        Some(strays)
    }
}

pub fn router(app: Shared) -> Router {
    let assets = Router::new()
        .fallback_service(ServeDir::new(app.config.web.join("assets")))
        .layer(SetResponseHeaderLayer::overriding(header::CACHE_CONTROL, HeaderValue::from_static("public, max-age=31536000, immutable")));

    // The look of the sign-in server's pages. The proxy hands these out in place
    // of Rauthy's own files, always under the same names (server/Caddyfile).
    let signin = Router::new()
        .fallback_service(ServeDir::new(app.config.web.join("signin")))
        .layer(SetResponseHeaderLayer::overriding(header::CACHE_CONTROL, HeaderValue::from_static("no-cache")));

    let api = Router::new()
        .route("/host/{link}", put(host_put).get(host_watch))
        .route("/host/{link}/key", put(host_key))
        .route("/host/{link}/let-in/{guest}", post(host_let_in))
        .route("/host/{link}/send-away/{guest}", post(host_send_away))
        .route("/host/{link}/end", post(host_end))
        .route("/links/{link}", get(link_state))
        .route("/links/{link}/knock", post(link_knock))
        .route("/guests/{guest}", get(guest_watch))
        .route("/guests/{guest}/pass", post(guest_pass))
        .route("/guests/{guest}/leave", post(guest_leave))
        .fallback(|| async { Problem(StatusCode::NOT_FOUND, "NotFound") })
        .layer(SetResponseHeaderLayer::overriding(header::CACHE_CONTROL, HeaderValue::from_static("no-store")))
        .layer(RequestBodyLimitLayer::new(8 * 1024))
        .layer(TimeoutLayer::with_status_code(StatusCode::REQUEST_TIMEOUT, LONGEST));

    let csp = HeaderValue::from_str(&content_policy(&app.config.call_url)).expect("the call server's address is plain text");
    let fixed = |name: HeaderName, value: &'static str| SetResponseHeaderLayer::overriding(name, HeaderValue::from_static(value));
    Router::new()
        .nest("/meet/api", api)
        .nest("/meet/assets", assets)
        .nest("/meet/signin", signin)
        .route("/meet", get(page))
        .route("/meet/", get(page))
        .route("/meet/{link}", get(page))
        .layer(SetResponseHeaderLayer::overriding(header::CONTENT_SECURITY_POLICY, csp))
        .layer(fixed(header::REFERRER_POLICY, "no-referrer"))
        .layer(fixed(header::X_CONTENT_TYPE_OPTIONS, "nosniff"))
        .layer(fixed(header::X_FRAME_OPTIONS, "DENY"))
        .layer(fixed(HeaderName::from_static("permissions-policy"), "camera=(self), microphone=(self), display-capture=(self), geolocation=()"))
        .layer(fixed(HeaderName::from_static("x-robots-tag"), "noindex"))
        .with_state(app)
}

/// The page may only run its own code and only talk to this server and the
/// call server.
fn content_policy(call_url: &str) -> String {
    let web = call_url.replacen("wss://", "https://", 1).replacen("ws://", "http://", 1);
    let origin = |url: &str| url.splitn(4, '/').take(3).collect::<Vec<_>>().join("/");
    format!(
        "default-src 'none'; script-src 'self'; worker-src 'self' blob:; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; media-src 'self' blob:; \
         font-src 'self'; connect-src 'self' {} {}; manifest-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
        origin(call_url),
        origin(&web)
    )
}

async fn page(State(app): State<Shared>) -> Response {
    if app.index.is_empty() {
        return (StatusCode::NOT_FOUND, "The guest page is not built.").into_response();
    }
    ([(header::CACHE_CONTROL, "no-cache")], Html(app.index.clone())).into_response()
}

// ------------------------------------------------------------------- answers

/// A short word the app and the page know how to explain.
struct Problem(StatusCode, &'static str);

impl IntoResponse for Problem {
    fn into_response(self) -> Response {
        (self.0, Json(json!({ "error": self.1 }))).into_response()
    }
}

impl From<Refusal> for Problem {
    fn from(r: Refusal) -> Self {
        match r {
            Refusal::NotFound => Self(StatusCode::NOT_FOUND, "NotFound"),
            Refusal::Full => Self(StatusCode::TOO_MANY_REQUESTS, "Full"),
            Refusal::Bad => Self(StatusCode::UNPROCESSABLE_ENTITY, "Bad"),
        }
    }
}

type Answer<T = serde_json::Value> = Result<Json<T>, Problem>;

fn bearer(parts: &Parts) -> Result<&str, Problem> {
    let value = parts.headers.get(header::AUTHORIZATION).and_then(|v| v.to_str().ok()).unwrap_or_default();
    value.strip_prefix("Bearer ").filter(|t| !t.is_empty()).ok_or(Problem(StatusCode::UNAUTHORIZED, "NoPass"))
}

/// An app that is in a meeting: it showed its own pass for that call.
struct Host {
    room: String,
}

impl FromRequestParts<Shared> for Host {
    type Rejection = Problem;

    async fn from_request_parts(parts: &mut Parts, app: &Shared) -> Result<Self, Problem> {
        let refused = || Problem(StatusCode::UNAUTHORIZED, "NoPass");
        let claims = TokenVerifier::with_api_key(&app.config.api_key, &app.config.api_secret).verify(bearer(parts)?).map_err(|_| refused())?;
        // Guests hold passes from this same service. They open no doors.
        if claims.sub.is_empty() || claims.sub.starts_with(GUEST_PREFIX) || !claims.video.room_join || claims.video.room.is_empty() {
            return Err(refused());
        }
        Ok(Self { room: claims.video.room })
    }
}

/// The secret a guest's page got when it knocked.
struct GuestSecret(String);

impl FromRequestParts<Shared> for GuestSecret {
    type Rejection = Problem;

    async fn from_request_parts(parts: &mut Parts, _: &Shared) -> Result<Self, Problem> {
        bearer(parts).map(|s| Self(s.to_owned()))
    }
}

/// Where a request comes from, to count how often somebody knocks.
struct Visitor(String);

impl FromRequestParts<Shared> for Visitor {
    type Rejection = std::convert::Infallible;

    async fn from_request_parts(parts: &mut Parts, _: &Shared) -> Result<Self, Self::Rejection> {
        // The web server in front of us adds the address at the end. What
        // stands before that, the visitor could have written themselves.
        let told = parts.headers.get_all("x-forwarded-for").iter().next_back().and_then(|v| v.to_str().ok()).and_then(|v| v.rsplit(',').next()?.trim().parse().ok());
        let seen = || parts.extensions.get::<ConnectInfo<SocketAddr>>().map(|c| c.0.ip());
        Ok(Self(told.or_else(seen).map(home_of).unwrap_or_default()))
    }
}

/// One home or office usually has one IPv4 address, or a /64 of IPv6 ones.
fn home_of(ip: IpAddr) -> String {
    match ip.to_canonical() {
        IpAddr::V4(v4) => v4.to_string(),
        IpAddr::V6(v6) => {
            let s = v6.segments();
            Ipv6Addr::new(s[0], s[1], s[2], s[3], 0, 0, 0, 0).to_string()
        }
    }
}

#[derive(Deserialize)]
struct Since {
    /// The number of the news the asker has already seen.
    #[serde(default)]
    rev: u64,
}

/// Asks `look` until its number differs from `seen` or the time is up.
async fn hold<T>(seen: u64, mut look: impl FnMut() -> Result<(T, u64, watch::Receiver<u64>), Refusal>) -> Result<T, Problem> {
    let end = tokio::time::Instant::now() + HOLD;
    loop {
        let (view, rev, mut changed) = look()?;
        if rev != seen {
            return Ok(view);
        }
        match tokio::time::timeout_at(end, changed.changed()).await {
            Ok(Ok(())) => {}
            // Time is up, or the door is gone: say how things are now.
            _ => return look().map(|(view, _, _)| view).map_err(Into::into),
        }
    }
}

// -------------------------------------------------------- the apps in a meeting

#[derive(Deserialize)]
struct Put {
    open: bool,
}

async fn host_put(State(app): State<Shared>, host: Host, Path(link): Path<String>, Json(put): Json<Put>) -> Answer<doors::HostView> {
    Ok(Json(app.doors().put(&link, &host.room, put.open, Instant::now())?))
}

async fn host_key(State(app): State<Shared>, host: Host, Path(link): Path<String>, Json(key): Json<LockedKey>) -> Answer {
    app.doors().set_key(&link, &host.room, key, Instant::now())?;
    Ok(Json(json!({})))
}

async fn host_watch(State(app): State<Shared>, host: Host, Path(link): Path<String>, Query(since): Query<Since>) -> Answer<doors::HostView> {
    hold(since.rev, || app.doors().host_view(&link, &host.room, Instant::now()).map(|(v, c)| (v.clone(), v.rev, c))).await.map(Json)
}

async fn host_let_in(State(app): State<Shared>, host: Host, Path((link, guest)): Path<(String, String)>) -> Answer<doors::HostView> {
    Ok(Json(app.doors().let_in(&link, &host.room, &guest, Instant::now())?))
}

/// Tells the app whether they were in the call: then they have its key, and the
/// app has to give the call a new one.
async fn host_send_away(State(app): State<Shared>, host: Host, Path((link, guest)): Path<(String, String)>) -> Answer {
    let out = app.doors().send_away(&link, &host.room, &guest, Instant::now())?;
    let was_in = out.is_some();
    app.evict(out.into_iter().collect()).await;
    Ok(Json(json!({ "was_in": was_in })))
}

async fn host_end(State(app): State<Shared>, host: Host, Path(link): Path<String>) -> Answer {
    let out = app.doors().end(&link, &host.room, Instant::now())?;
    app.evict(out).await;
    Ok(Json(json!({})))
}

// ----------------------------------------------------------------- the guests

async fn link_state(State(app): State<Shared>, Path(link): Path<String>) -> Json<serde_json::Value> {
    Json(json!({ "open": app.doors().is_open(&link, Instant::now()) }))
}

#[derive(Deserialize)]
struct Knock {
    name: String,
}

async fn link_knock(State(app): State<Shared>, Visitor(visitor): Visitor, Path(link): Path<String>, Json(knock): Json<Knock>) -> Answer {
    let (guest, secret) = app.doors().knock(&link, &knock.name, &visitor, Instant::now())?;
    Ok(Json(json!({ "guest": guest, "secret": secret })))
}

async fn guest_watch(State(app): State<Shared>, secret: GuestSecret, Path(guest): Path<String>, Query(since): Query<Since>) -> Answer<doors::GuestView> {
    let questions = app.doors().questions(&guest, &secret.0)?;
    let _mine = questions.try_acquire().map_err(|_| Refusal::Full)?;
    hold(since.rev, || app.doors().guest_view(&guest, &secret.0, Instant::now()).map(|(v, c)| (v.clone(), v.rev, c))).await.map(Json)
}

/// The pass for the call server: this one meeting, and nothing else.
async fn guest_pass(State(app): State<Shared>, secret: GuestSecret, Path(guest): Path<String>) -> Answer {
    let seat = app.doors().seat(&guest, &secret.0, Instant::now())?;
    let token = AccessToken::with_api_key(&app.config.api_key, &app.config.api_secret)
        .with_identity(&seat.identity)
        .with_name(&seat.name)
        .with_ttl(PASS_TIME)
        .with_grants(VideoGrants {
            room_join: true,
            room: seat.room,
            can_publish: Some(true),
            can_subscribe: Some(true),
            // Raised hands go from device to device as small notes.
            can_publish_data: Some(true),
            can_publish_sources: ["camera", "microphone", "screen_share", "screen_share_audio"].map(String::from).to_vec(),
            // A guest cannot take somebody else's name later on.
            can_update_own_metadata: Some(false),
            ..Default::default()
        })
        .to_jwt()
        .map_err(|_| Problem(StatusCode::INTERNAL_SERVER_ERROR, "Server"))?;
    Ok(Json(json!({ "url": app.config.call_url, "token": token })))
}

async fn guest_leave(State(app): State<Shared>, secret: GuestSecret, Path(guest): Path<String>) -> Answer {
    app.doors().leave(&guest, &secret.0)?;
    Ok(Json(json!({})))
}
