//! The service as the app and the guest page see it, over HTTP. No call
//! server is needed: taking a guest out of the call is tested against the
//! real one by server/guests/web/e2e.

use std::{fs, path::PathBuf, time::Duration};

use axum::{
    body::Body,
    http::{Request, StatusCode},
    Router,
};
use http_body_util::BodyExt;
use livekit_api::access_token::{AccessToken, Claims, TokenVerifier, VideoGrants};
use serde_json::{json, Value};
use tower::ServiceExt;
use wren_guests::{router, App, Config};

const KEY: &str = "wrenkey";
const SECRET: &str = "a-test-secret-that-is-long-enough-for-hs256";
const LINK: &str = "AAECAwQFBgcICQoLDA0OD8NhL8qwTn2L";

fn app() -> Router {
    app_with("/nowhere")
}

fn app_with(web: impl Into<PathBuf>) -> Router {
    router(App::new(Config {
        call_url: "wss://team.example.com/livekit".into(),
        call_api: "http://127.0.0.1:1".into(),
        api_key: KEY.into(),
        api_secret: SECRET.into(),
        web: web.into(),
    }))
}

fn pass(identity: &str, room: &str, secret: &str) -> String {
    let grants = VideoGrants { room_join: true, room: room.into(), ..Default::default() };
    AccessToken::with_api_key(KEY, secret).with_identity(identity).with_grants(grants).to_jwt().unwrap()
}

async fn ask(app: &Router, method: &str, path: &str, token: &str, body: Option<Value>) -> (StatusCode, Value) {
    let mut request = Request::builder().method(method).uri(format!("/meet/api{path}"));
    if !token.is_empty() {
        request = request.header("authorization", format!("Bearer {token}"));
    }
    let body = match body {
        Some(b) => {
            request = request.header("content-type", "application/json");
            Body::from(b.to_string())
        }
        None => Body::empty(),
    };
    let reply = app.clone().oneshot(request.body(body).unwrap()).await.unwrap();
    let status = reply.status();
    let bytes = reply.into_body().collect().await.unwrap().to_bytes();
    (status, serde_json::from_slice(&bytes).unwrap_or(Value::Null))
}

#[tokio::test]
async fn a_guest_gets_a_pass_only_after_being_let_in() {
    let app = app();
    let host = pass("a-device-code", "room-1", SECRET);
    let door = format!("/host/{LINK}");
    let (_, state) = ask(&app, "GET", &format!("/links/{LINK}"), "", None).await;
    assert_eq!(state["open"], false);
    assert_eq!(ask(&app, "POST", &format!("/links/{LINK}/knock"), "", Some(json!({"name": "Sam"}))).await.0, StatusCode::NOT_FOUND);

    assert_eq!(ask(&app, "PUT", &door, &host, Some(json!({"open": true}))).await.0, StatusCode::OK);
    assert_eq!(ask(&app, "PUT", &format!("{door}/key"), &host, Some(json!({"locked": "abc", "made": 1}))).await.0, StatusCode::OK);
    let (_, state) = ask(&app, "GET", &format!("/links/{LINK}"), "", None).await;
    assert_eq!(state["open"], true);

    let (status, knock) = ask(&app, "POST", &format!("/links/{LINK}/knock"), "", Some(json!({"name": "Sam"}))).await;
    assert_eq!(status, StatusCode::OK);
    let (guest, secret) = (knock["guest"].as_str().unwrap(), knock["secret"].as_str().unwrap());
    let (_, view) = ask(&app, "GET", &format!("/guests/{guest}"), secret, None).await;
    assert_eq!((view["state"].as_str(), view.get("key")), (Some("waiting"), None));
    assert_eq!(ask(&app, "POST", &format!("/guests/{guest}/pass"), secret, None).await.0, StatusCode::NOT_FOUND);
    assert_eq!(ask(&app, "POST", &format!("/guests/{guest}/pass"), "", None).await.0, StatusCode::UNAUTHORIZED);

    let (_, view) = ask(&app, "GET", &door, &host, None).await;
    assert_eq!(view["waiting"][0]["name"], "Sam");
    assert!(!view.to_string().contains(secret), "the apps never see a guest's secret");
    assert_eq!(ask(&app, "POST", &format!("{door}/let-in/{guest}"), &host, None).await.0, StatusCode::OK);

    let (_, view) = ask(&app, "GET", &format!("/guests/{guest}"), secret, None).await;
    assert_eq!((view["state"].as_str(), view["key"]["locked"].as_str()), (Some("in"), Some("abc")));
    let (status, got) = ask(&app, "POST", &format!("/guests/{guest}/pass"), secret, None).await;
    assert_eq!((status, got["url"].as_str()), (StatusCode::OK, Some("wss://team.example.com/livekit")));
    let claims: Claims = TokenVerifier::with_api_key(KEY, SECRET).verify(got["token"].as_str().unwrap()).unwrap();
    assert_eq!((claims.sub, claims.name), (format!("guest:{guest}"), "Sam".to_owned()));
    assert_eq!(claims.video.room, "room-1");
    assert!(claims.video.room_join && !claims.video.room_admin && !claims.video.room_create && !claims.video.room_list);
    assert_eq!(claims.video.can_update_own_metadata, Some(false));

    // A guest cannot use that pass to act as somebody of the team.
    let guests_pass = got["token"].as_str().unwrap();
    assert_eq!(ask(&app, "GET", &door, guests_pass, None).await.0, StatusCode::UNAUTHORIZED);
    assert_eq!(ask(&app, "PUT", "/host/link-of-the-guest-aaaa", guests_pass, Some(json!({"open": true}))).await.0, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn only_a_real_pass_opens_a_door() {
    let app = app();
    let open = Some(json!({"open": true}));
    let door = format!("/host/{LINK}");
    for bad in ["", "nonsense", &pass("me", "room-1", "another-secret-that-is-long-enough-too")] {
        assert_eq!(ask(&app, "PUT", &door, bad, open.clone()).await.0, StatusCode::UNAUTHORIZED, "{bad}");
    }
    let no_join = AccessToken::with_api_key(KEY, SECRET).with_identity("me").with_grants(VideoGrants { room: "room-1".into(), ..Default::default() }).to_jwt().unwrap();
    assert_eq!(ask(&app, "PUT", &door, &no_join, open.clone()).await.0, StatusCode::UNAUTHORIZED);
    assert_eq!(ask(&app, "PUT", &door, &pass("me", "room-1", SECRET), open.clone()).await.0, StatusCode::OK);
    assert_eq!(ask(&app, "PUT", &door, &pass("me", "room-2", SECRET), open).await.0, StatusCode::UNPROCESSABLE_ENTITY, "the link is made for room-1");
    assert_eq!(ask(&app, "GET", &door, &pass("me", "room-2", SECRET), None).await.0, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn news_comes_at_once() {
    let app = app();
    let host = pass("me", "room-1", SECRET);
    let door = format!("/host/{LINK}");
    let (_, view) = ask(&app, "PUT", &door, &host, Some(json!({"open": true}))).await;
    let rev = view["rev"].as_u64().unwrap();
    let waiting = {
        let (app, host, path) = (app.clone(), host.clone(), format!("{door}?rev={rev}"));
        tokio::spawn(async move { ask(&app, "GET", &path, &host, None).await })
    };
    tokio::time::sleep(Duration::from_millis(100)).await;
    assert!(!waiting.is_finished(), "nothing new, so the answer is held back");
    ask(&app, "POST", &format!("/links/{LINK}/knock"), "", Some(json!({"name": "Sam"}))).await;
    let (_, view) = tokio::time::timeout(Duration::from_secs(1), waiting).await.expect("the knock is told right away").unwrap();
    assert_eq!(view["waiting"][0]["name"], "Sam");
}

#[tokio::test]
async fn the_page_is_locked_down_and_large_requests_are_refused() {
    let app = app();
    let reply = app.clone().oneshot(Request::get("/meet/api/links/x").body(Body::empty()).unwrap()).await.unwrap();
    let csp = reply.headers()["content-security-policy"].to_str().unwrap();
    assert!(csp.contains("default-src 'none'") && csp.contains("connect-src 'self' wss://team.example.com https://team.example.com;"), "{csp}");
    assert_eq!(reply.headers()["referrer-policy"], "no-referrer");
    assert_eq!(reply.headers()["cache-control"], "no-store");

    let host = pass("me", "room-1", SECRET);
    ask(&app, "PUT", &format!("/host/{LINK}"), &host, Some(json!({"open": true}))).await;
    let huge = Some(json!({"name": "x".repeat(20_000)}));
    assert_eq!(ask(&app, "POST", &format!("/links/{LINK}/knock"), "", huge).await.0, StatusCode::PAYLOAD_TOO_LARGE);
    assert_eq!(ask(&app, "POST", &format!("/links/{LINK}/knock"), "", Some(json!({"name": " \u{200b} "}))).await.0, StatusCode::UNPROCESSABLE_ENTITY);
}

/// The proxy hands these out in place of the sign-in server's own files.
#[tokio::test]
async fn the_look_of_the_sign_in_pages_is_asked_for_again_each_time() {
    let web = std::env::temp_dir().join(format!("wren-guests-look-{}", std::process::id()));
    fs::create_dir_all(web.join("signin")).unwrap();
    fs::write(web.join("index.html"), "the guest page").unwrap();
    fs::write(web.join("signin/wren.css"), "body{}").unwrap();
    fs::write(web.join("signin/logo.svg"), "<svg/>").unwrap();
    let app = app_with(&web);
    let get = |path: &str| app.clone().oneshot(Request::get(path).body(Body::empty()).unwrap());
    for (name, kind) in [("wren.css", "text/css"), ("logo.svg", "image/svg+xml")] {
        let reply = get(&format!("/meet/signin/{name}")).await.unwrap();
        assert_eq!(reply.status(), StatusCode::OK);
        assert_eq!(reply.headers()["content-type"], kind);
        // One name for every version: a browser must not keep an old one.
        assert_eq!(reply.headers()["cache-control"], "no-cache");
    }
    for path in ["/meet/signin/other.css", "/meet/signin/../index.html", "/meet/signin/%2e%2e/index.html"] {
        assert_eq!(get(path).await.unwrap().status(), StatusCode::NOT_FOUND, "{path}");
    }
    fs::remove_dir_all(web).unwrap();
}

#[tokio::test]
async fn knocks_are_counted_by_where_they_come_from() {
    let app = app();
    let host = pass("me", "room-1", SECRET);
    ask(&app, "PUT", &format!("/host/{LINK}"), &host, Some(json!({"open": true}))).await;
    let knock = async |from: &str| {
        let request = Request::post(format!("/meet/api/links/{LINK}/knock")).header("content-type", "application/json").header("x-forwarded-for", from);
        app.clone().oneshot(request.body(Body::from(r#"{"name": "Sam"}"#)).unwrap()).await.unwrap().status()
    };
    for i in 0..8 {
        assert_eq!(knock(&format!("10.9.8.{i}, 198.51.100.7")).await, StatusCode::OK);
    }
    assert_eq!(knock("1.2.3.4, 198.51.100.7").await, StatusCode::TOO_MANY_REQUESTS, "what the visitor wrote in front does not help");
    for i in 0..8 {
        assert_eq!(knock(&format!("2001:db8:1:2::{i}")).await, StatusCode::OK);
    }
    assert_eq!(knock("2001:db8:1:2:ffff::1").await, StatusCode::TOO_MANY_REQUESTS, "one home has many IPv6 addresses");
    assert_eq!(knock("2001:db8:1:3::1").await, StatusCode::OK);
}

#[tokio::test]
async fn a_guest_cannot_pile_up_questions() {
    let app = app();
    let host = pass("me", "room-1", SECRET);
    ask(&app, "PUT", &format!("/host/{LINK}"), &host, Some(json!({"open": true}))).await;
    let (_, knock) = ask(&app, "POST", &format!("/links/{LINK}/knock"), "", Some(json!({"name": "Sam"}))).await;
    let (guest, secret) = (knock["guest"].as_str().unwrap().to_owned(), knock["secret"].as_str().unwrap().to_owned());
    let (_, view) = ask(&app, "GET", &format!("/guests/{guest}"), &secret, None).await;
    let path = format!("/guests/{guest}?rev={}", view["rev"]);
    let open: Vec<_> = (0..3)
        .map(|_| {
            let (app, path, secret) = (app.clone(), path.clone(), secret.clone());
            tokio::spawn(async move { ask(&app, "GET", &path, &secret, None).await })
        })
        .collect();
    tokio::time::sleep(Duration::from_millis(100)).await;
    assert_eq!(ask(&app, "GET", &path, &secret, None).await.0, StatusCode::TOO_MANY_REQUESTS);
    for question in open {
        question.abort();
        let _ = question.await;
    }
    assert_eq!(ask(&app, "GET", &format!("/guests/{guest}"), &secret, None).await.0, StatusCode::OK, "a closed one makes room");
}
