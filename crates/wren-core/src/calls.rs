//! Calls: tickets for the call (LiveKit) server that the Matrix server
//! fronts.
//!
//! The Matrix server lists its call servers and hands out a short-lived
//! token for one room. These two endpoints are newer than the Matrix SDK's
//! request types, so they are called as plain HTTP with the user's access
//! token. Nothing here logs a token.

use std::time::Duration;

use matrix_sdk::reqwest::{self, Method, StatusCode};
use serde::Deserialize;

use crate::{
    core::Session,
    error::{Result, WrenError},
    rooms::parse_room_id,
    types::CallTicket,
    WrenCore,
};

/// The slot every Wren room call uses (one call per room).
const CALL_SLOT: &str = "m.call#ROOM";
const REQUEST_TIMEOUT: Duration = Duration::from_secs(20);

impl WrenCore {
    /// Get what is needed to join the call of a room: the address of the
    /// call server and a token for this user on this device. Ask again for
    /// every call; the token stops working after about an hour.
    ///
    /// Fails with [`WrenError::CallsNotSetUp`] when the server has no call
    /// service, and with [`WrenError::Forbidden`] when the user is not in
    /// the room.
    pub async fn call_ticket(&self, room_id: &str) -> Result<CallTicket> {
        crate::boxed(async move {
            let session = self.session()?;
            let room_id = parse_room_id(room_id)?;
            let device_id = session
                .client
                .device_id()
                .ok_or(WrenError::NotLoggedIn)?
                .to_owned();

            let transports: Transports = session
                .rtc_request(Method::GET, "v1/rtc/transports", None)
                .await?;
            let url = livekit_url(&transports.transports).ok_or(WrenError::CallsNotSetUp)?;

            let body = serde_json::json!({
                "url": url,
                "room_id": room_id,
                "slot_id": CALL_SLOT,
                "member_id": format!("{}:{}", session.user_id, device_id),
            });
            let reply: TokenReply = session
                .rtc_request(Method::POST, "v1/rtc/livekit/get_token", Some(body))
                .await?;
            if reply.jwt.is_empty() {
                return Err(WrenError::Server {
                    details: "the server sent an empty call token".to_owned(),
                });
            }
            Ok(CallTicket {
                // The token service may name the address to use; else it is
                // the one from the list.
                url: reply.url.filter(|url| !url.is_empty()).unwrap_or(url),
                token: reply.jwt,
            })
        })
        .await
    }
}

/// `GET /_matrix/client/v1/rtc/transports`
#[derive(Debug, Deserialize)]
struct Transports {
    #[serde(default)]
    transports: Vec<Transport>,
}

#[derive(Debug, Deserialize)]
struct Transport {
    #[serde(rename = "type", default)]
    kind: String,
    #[serde(default, alias = "livekit_service_url")]
    url: Option<String>,
}

/// `POST /_matrix/client/v1/rtc/livekit/get_token`. No `Debug`: it holds the
/// token.
#[derive(Deserialize)]
struct TokenReply {
    #[serde(alias = "token")]
    jwt: String,
    #[serde(default)]
    url: Option<String>,
}

/// The call server to use: the first of type `livekit`, else the first of
/// type `m.livekit`.
fn livekit_url(transports: &[Transport]) -> Option<String> {
    ["livekit", "m.livekit"].iter().find_map(|kind| {
        transports
            .iter()
            .filter(|transport| transport.kind == *kind)
            .find_map(|transport| transport.url.clone().filter(|url| !url.is_empty()))
    })
}

/// The `{"errcode": ..., "error": ...}` body of a Matrix error.
#[derive(Debug, Default, Deserialize)]
struct MatrixErrorBody {
    #[serde(default)]
    errcode: String,
    #[serde(default)]
    error: String,
}

/// Turn a failed answer of a call endpoint into one of our errors.
fn call_error(status: StatusCode, body: &[u8]) -> WrenError {
    let parsed: MatrixErrorBody = serde_json::from_slice(body).unwrap_or_default();
    let message = if parsed.error.is_empty() {
        format!("the server answered {status}")
    } else {
        parsed.error.clone()
    };
    match (status.as_u16(), parsed.errcode.as_str()) {
        // The server does not know these endpoints, or has no call service.
        (_, "M_UNRECOGNIZED") | (404 | 405 | 501, "") => WrenError::CallsNotSetUp,
        (_, "M_UNKNOWN_TOKEN" | "M_MISSING_TOKEN") | (401, _) => WrenError::SessionExpired,
        (_, "M_FORBIDDEN") | (403, _) => WrenError::Forbidden { details: message },
        (_, "M_LIMIT_EXCEEDED") | (429, _) => WrenError::RateLimited,
        (_, "M_NOT_FOUND") => WrenError::not_found("the room"),
        _ => WrenError::Server { details: message },
    }
}

impl Session {
    /// Call `/_matrix/client/<path>` as the signed-in user and read the JSON
    /// answer.
    async fn rtc_request<T: serde::de::DeserializeOwned>(
        &self,
        method: Method,
        path: &str,
        body: Option<serde_json::Value>,
    ) -> Result<T> {
        let url = format!(
            "{}/_matrix/client/{path}",
            self.client.homeserver().as_str().trim_end_matches('/')
        );
        let body = body.map(|body| body.to_string());

        let mut refreshed = false;
        loop {
            let token = self.client.access_token().ok_or(WrenError::NotLoggedIn)?;
            let mut request = self
                .client
                .http_client()
                .raw()
                .request(method.clone(), &url)
                .timeout(REQUEST_TIMEOUT)
                .bearer_auth(token)
                .header(reqwest::header::ACCEPT, "application/json");
            if let Some(body) = &body {
                request = request
                    .header(reqwest::header::CONTENT_TYPE, "application/json")
                    .body(body.clone());
            }
            let response = request.send().await.map_err(network_error)?;
            let status = response.status();
            let bytes = response.bytes().await.map_err(network_error)?;

            if status.is_success() {
                return serde_json::from_slice(&bytes).map_err(|_| WrenError::Server {
                    details: "the server sent a call answer this app does not understand"
                        .to_owned(),
                });
            }
            // An access token that ran out: get a new one and try once more.
            let can_refresh = !refreshed
                && status == StatusCode::UNAUTHORIZED
                && self
                    .client
                    .session_tokens()
                    .is_some_and(|tokens| tokens.refresh_token.is_some());
            if can_refresh && self.client.refresh_access_token().await.is_ok() {
                refreshed = true;
                continue;
            }
            return Err(call_error(status, &bytes));
        }
    }
}

fn network_error(error: reqwest::Error) -> WrenError {
    if error.is_timeout() {
        WrenError::Timeout
    } else {
        // Without the URL: shorter, and nothing private can slip in.
        WrenError::Network {
            details: error.without_url().to_string(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn transports(json: serde_json::Value) -> Vec<Transport> {
        serde_json::from_value::<Transports>(json)
            .unwrap()
            .transports
    }

    #[test]
    fn picks_livekit_first_then_m_livekit() {
        let both = transports(serde_json::json!({"transports": [
            {"type": "m.livekit", "url": "ws://new"},
            {"type": "livekit", "url": "ws://old"},
        ]}));
        assert_eq!(livekit_url(&both).as_deref(), Some("ws://old"));

        let only_new = transports(serde_json::json!({"transports": [
            {"type": "other", "url": "ws://other"},
            {"type": "m.livekit", "livekit_service_url": "ws://new"},
        ]}));
        assert_eq!(livekit_url(&only_new).as_deref(), Some("ws://new"));
    }

    #[test]
    fn no_usable_transport_means_no_calls() {
        assert_eq!(
            livekit_url(&transports(serde_json::json!({"transports": []}))),
            None
        );
        assert_eq!(livekit_url(&transports(serde_json::json!({}))), None);
        let odd = transports(serde_json::json!({"transports": [
            {"type": "livekit"},
            {"type": "livekit", "url": ""},
            {"type": "sfu", "url": "ws://x"},
            {"url": "ws://no-type"},
        ]}));
        assert_eq!(livekit_url(&odd), None);
    }

    #[test]
    fn token_reply_shapes() {
        let plain: TokenReply = serde_json::from_str(r#"{"jwt":"abc"}"#).unwrap();
        assert_eq!((plain.jwt.as_str(), plain.url), ("abc", None));
        let with_url: TokenReply =
            serde_json::from_str(r#"{"jwt":"abc","url":"wss://call"}"#).unwrap();
        assert_eq!(with_url.url.as_deref(), Some("wss://call"));
        assert!(serde_json::from_str::<TokenReply>(r#"{"nothing":1}"#).is_err());
    }

    #[test]
    fn errors_map_to_plain_ones() {
        let error = |status: u16, body: &str| {
            call_error(StatusCode::from_u16(status).unwrap(), body.as_bytes())
        };
        // What the dev server without LiveKit answers.
        assert_eq!(
            error(
                404,
                r#"{"errcode":"M_UNRECOGNIZED","error":"M_UNRECOGNIZED: Not Found"}"#
            ),
            WrenError::CallsNotSetUp
        );
        assert_eq!(error(404, "not json"), WrenError::CallsNotSetUp);
        assert_eq!(error(405, ""), WrenError::CallsNotSetUp);
        assert_eq!(
            WrenError::CallsNotSetUp.to_string(),
            "This team's server has no calls set up."
        );
        assert!(matches!(
            error(403, r#"{"errcode":"M_FORBIDDEN","error":"no"}"#),
            WrenError::Forbidden { details } if details == "no"
        ));
        assert_eq!(
            error(401, r#"{"errcode":"M_UNKNOWN_TOKEN","error":"x"}"#),
            WrenError::SessionExpired
        );
        assert_eq!(error(429, "{}"), WrenError::RateLimited);
        assert!(matches!(
            error(404, r#"{"errcode":"M_NOT_FOUND","error":"x"}"#),
            WrenError::NotFound { .. }
        ));
        assert!(matches!(error(500, "{}"), WrenError::Server { .. }));
    }

    #[test]
    fn ticket_debug_hides_the_token_and_serde_works() {
        let ticket = CallTicket {
            url: "wss://call.example.org".into(),
            token: "very-secret-token".into(),
        };
        let shown = format!("{ticket:?}");
        assert!(shown.contains("wss://call.example.org"));
        assert!(!shown.contains("very-secret-token"));
        let json = serde_json::to_string(&ticket).unwrap();
        assert_eq!(serde_json::from_str::<CallTicket>(&json).unwrap(), ticket);
    }
}
