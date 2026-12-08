//! How `async-openai` talks to the server for us.
//!
//! `async-openai` builds the requests and decodes the event stream. Two small
//! pieces are ours, plugged in through the hooks the library offers:
//!
//! * [`ServerConfig`]: base URL, optional key and extra headers. The stock
//!   config always sends an `Authorization` header and reads `OPENAI_*`
//!   environment variables; ours does neither.
//! * [`TolerantService`]: sends the request once (no hidden retries), keeps the
//!   status and raw body of failed calls, and turns a plain JSON answer into a
//!   one-event stream for servers that ignore `"stream": true`.

use std::future::Future;
use std::pin::Pin;
use std::task::{Context, Poll};

use async_openai::config::Config;
use async_openai::error::OpenAIError;
use async_openai::middleware::HttpRequestFactory;
use bytes::{Bytes, BytesMut};
use futures::StreamExt;
use http::header::{HeaderMap, HeaderName, HeaderValue, ACCEPT, AUTHORIZATION, CONTENT_TYPE};
use secrecy::SecretString;
use url::Url;

use crate::error::{invalid_config, Result};
use crate::types::AiConfig;

/// The largest non-streamed body we are willing to buffer.
const MAX_BUFFERED_BODY: usize = 32 * 1024 * 1024;
/// The largest error body we read.
const MAX_ERROR_BODY: usize = 64 * 1024;

pub(crate) const EVENT_STREAM: &str = "text/event-stream";

// ---------------------------------------------------------------------------
// Config
// ---------------------------------------------------------------------------

#[derive(Clone)]
pub(crate) struct ServerConfig {
    api_base: String,
    api_key: SecretString,
    headers: HeaderMap,
    query: Vec<(String, String)>,
}

impl ServerConfig {
    pub(crate) fn new(config: &AiConfig) -> Result<ServerConfig> {
        let raw = config.base_url.trim();
        if raw.is_empty() {
            return Err(invalid_config("the server address is empty."));
        }
        let mut url = Url::parse(raw).map_err(|_| {
            invalid_config("the server address is not a web address (it should start with http:// or https://).")
        })?;
        if !matches!(url.scheme(), "http" | "https") || url.host_str().is_none() {
            return Err(invalid_config(
                "the server address must start with http:// or https://.",
            ));
        }
        // A query on the base URL (some gateways want `?api-version=...`) must
        // go after the path of each call, not in the middle of it.
        let query: Vec<(String, String)> = url
            .query_pairs()
            .map(|(k, v)| (k.into_owned(), v.into_owned()))
            .collect();
        url.set_query(None);
        url.set_fragment(None);
        let api_base = url.as_str().trim_end_matches('/').to_string();

        let key = config
            .api_key
            .as_deref()
            .map(str::trim)
            .unwrap_or_default()
            .to_string();

        let mut headers = HeaderMap::new();
        if !key.is_empty() {
            let mut value = HeaderValue::from_str(&format!("Bearer {key}"))
                .map_err(|_| invalid_config("the key has characters that cannot be sent."))?;
            value.set_sensitive(true);
            headers.insert(AUTHORIZATION, value);
        }
        for header in &config.extra_headers {
            let name = HeaderName::from_bytes(header.name.trim().as_bytes()).map_err(|_| {
                invalid_config(&format!("\"{}\" is not a valid header name.", header.name))
            })?;
            let mut value = HeaderValue::from_str(header.value.trim()).map_err(|_| {
                invalid_config(&format!(
                    "the value of header \"{}\" has characters that cannot be sent.",
                    header.name
                ))
            })?;
            value.set_sensitive(true);
            headers.insert(name, value);
        }

        Ok(ServerConfig {
            api_base,
            api_key: SecretString::from(key),
            headers,
            query,
        })
    }
}

impl Config for ServerConfig {
    fn headers(&self) -> HeaderMap {
        self.headers.clone()
    }

    fn url(&self, path: &str) -> String {
        format!("{}{}", self.api_base, path)
    }

    fn query(&self) -> Vec<(&str, &str)> {
        self.query
            .iter()
            .map(|(k, v)| (k.as_str(), v.as_str()))
            .collect()
    }

    fn api_base(&self) -> &str {
        &self.api_base
    }

    fn api_key(&self) -> &SecretString {
        &self.api_key
    }
}

// ---------------------------------------------------------------------------
// Transport
// ---------------------------------------------------------------------------

/// A failed HTTP call, kept whole so the caller can map it by status.
#[derive(Debug)]
pub(crate) struct HttpFailure {
    pub(crate) status: u16,
    pub(crate) body: String,
}

impl std::fmt::Display for HttpFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "HTTP {}", self.status)
    }
}

impl std::error::Error for HttpFailure {}

/// A "successful" answer whose body we could not use.
#[derive(Debug)]
pub(crate) struct Unreadable {
    pub(crate) detail: String,
}

impl std::fmt::Display for Unreadable {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.detail)
    }
}

impl std::error::Error for Unreadable {}

fn unreadable(detail: String) -> OpenAIError {
    OpenAIError::Boxed(Box::new(Unreadable { detail }))
}

type ServiceFuture =
    Pin<Box<dyn Future<Output = std::result::Result<reqwest::Response, OpenAIError>> + Send>>;

#[derive(Clone)]
pub(crate) struct TolerantService {
    http: reqwest::Client,
}

impl TolerantService {
    pub(crate) fn new(http: reqwest::Client) -> TolerantService {
        TolerantService { http }
    }
}

impl tower::Service<HttpRequestFactory> for TolerantService {
    type Response = reqwest::Response;
    type Error = OpenAIError;
    type Future = ServiceFuture;

    fn poll_ready(&mut self, _cx: &mut Context<'_>) -> Poll<std::result::Result<(), OpenAIError>> {
        Poll::Ready(Ok(()))
    }

    fn call(&mut self, factory: HttpRequestFactory) -> Self::Future {
        let http = self.http.clone();
        Box::pin(async move {
            let request = factory.build().await?;
            let wants_stream = request
                .headers()
                .get(ACCEPT)
                .and_then(|v| v.to_str().ok())
                .is_some_and(|v| v.starts_with(EVENT_STREAM));
            let response = http.execute(request).await.map_err(OpenAIError::Reqwest)?;
            let status = response.status();
            if !status.is_success() {
                let body = read_capped(response, MAX_ERROR_BODY).await;
                return Err(OpenAIError::Boxed(Box::new(HttpFailure {
                    status: status.as_u16(),
                    body,
                })));
            }
            if wants_stream {
                return as_event_stream(response).await;
            }
            Ok(response)
        })
    }
}

/// Reads at most `limit` bytes of a body as text. Never fails: a broken body
/// just gives what arrived so far.
async fn read_capped(response: reqwest::Response, limit: usize) -> String {
    let mut stream = response.bytes_stream();
    let mut buffer = BytesMut::new();
    while let Some(Ok(chunk)) = stream.next().await {
        let room = limit.saturating_sub(buffer.len());
        if room == 0 {
            break;
        }
        buffer.extend_from_slice(&chunk[..chunk.len().min(room)]);
    }
    String::from_utf8_lossy(&buffer).into_owned()
}

/// Makes sure a "streaming" answer really is an event stream.
///
/// Some servers ignore `"stream": true` and send one JSON body. We look at the
/// first byte: an event stream never starts with `{`. A JSON body is read
/// whole and re-sent as a single `data:` event, so the rest of the code has
/// one path. A real event stream is passed through untouched, chunk by chunk.
async fn as_event_stream(
    response: reqwest::Response,
) -> std::result::Result<reqwest::Response, OpenAIError> {
    let status = response.status();
    let mut body = response.bytes_stream();
    let mut head = BytesMut::new();

    let first = loop {
        if let Some(byte) = first_meaningful_byte(&head) {
            break Some(byte);
        }
        match body.next().await {
            Some(Ok(chunk)) => head.extend_from_slice(&chunk),
            Some(Err(error)) => return Err(OpenAIError::Reqwest(error)),
            None => break None,
        }
    };

    let new_body = if first == Some(b'{') {
        while let Some(chunk) = body.next().await {
            let chunk = chunk.map_err(OpenAIError::Reqwest)?;
            if head.len() + chunk.len() > MAX_BUFFERED_BODY {
                return Err(unreadable("the answer is too large".to_string()));
            }
            head.extend_from_slice(&chunk);
        }
        let json = head.strip_prefix(BOM).unwrap_or(&head);
        let value: serde_json::Value = serde_json::from_slice(json).map_err(|error| {
            unreadable(format!("{error}; body: {}", String::from_utf8_lossy(json)))
        })?;
        // `Value`'s compact form has no raw line breaks, so it fits one event.
        reqwest::Body::from(format!("data: {value}\n\ndata: [DONE]\n\n"))
    } else {
        let head = futures::stream::once(async move { Ok::<Bytes, reqwest::Error>(head.freeze()) });
        reqwest::Body::wrap_stream(head.chain(body))
    };

    let rebuilt = http::Response::builder()
        .status(status)
        .header(CONTENT_TYPE, EVENT_STREAM)
        .body(new_body)
        .map_err(|error| unreadable(error.to_string()))?;
    Ok(reqwest::Response::from(rebuilt))
}

/// The UTF-8 byte-order mark some servers put in front of a body.
const BOM: &[u8] = b"\xEF\xBB\xBF";

/// The first byte that is not whitespace or a byte-order mark. `None` means
/// "not known yet, read more".
fn first_meaningful_byte(bytes: &[u8]) -> Option<u8> {
    if bytes.len() < BOM.len() && BOM.starts_with(bytes) {
        // Empty, or the start of a byte-order mark that is still arriving.
        return None;
    }
    let bytes = bytes.strip_prefix(BOM).unwrap_or(bytes);
    bytes.iter().copied().find(|b| !b.is_ascii_whitespace())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::Header;

    fn config(base: &str) -> AiConfig {
        AiConfig {
            base_url: base.to_string(),
            model: "m".to_string(),
            ..AiConfig::default()
        }
    }

    #[test]
    fn base_url_is_cleaned() {
        let c = ServerConfig::new(&config(" http://localhost:11434/v1/ ")).unwrap();
        assert_eq!(c.url("/models"), "http://localhost:11434/v1/models");
        let c =
            ServerConfig::new(&config("https://gw.example.com/openai/v1?api-version=2")).unwrap();
        assert_eq!(
            c.url("/chat/completions"),
            "https://gw.example.com/openai/v1/chat/completions"
        );
        assert_eq!(c.query(), vec![("api-version", "2")]);
    }

    #[test]
    fn bad_settings_are_refused() {
        assert!(ServerConfig::new(&config("")).is_err());
        assert!(ServerConfig::new(&config("localhost:11434")).is_err());
        assert!(ServerConfig::new(&config("ftp://example.com")).is_err());
        let mut c = config("http://localhost/v1");
        c.extra_headers = vec![Header {
            name: "bad name".into(),
            value: "x".into(),
        }];
        assert!(ServerConfig::new(&c).is_err());
    }

    #[test]
    fn auth_header_only_with_a_key() {
        let mut c = config("http://localhost/v1");
        assert!(ServerConfig::new(&c).unwrap().headers().is_empty());
        c.api_key = Some("   ".into());
        assert!(ServerConfig::new(&c).unwrap().headers().is_empty());
        c.api_key = Some("sk-test".into());
        let headers = ServerConfig::new(&c).unwrap().headers();
        assert_eq!(headers.get(AUTHORIZATION).unwrap(), "Bearer sk-test");
        // The key must not show up when headers are printed.
        assert!(!format!("{headers:?}").contains("sk-test"));
    }

    #[test]
    fn first_byte_skips_space_and_bom() {
        assert_eq!(first_meaningful_byte(b"  \r\n{\"a\":1}"), Some(b'{'));
        assert_eq!(first_meaningful_byte(b"\xEF\xBB\xBF{"), Some(b'{'));
        assert_eq!(first_meaningful_byte(b"data: x"), Some(b'd'));
        assert_eq!(first_meaningful_byte(b" \n"), None);
    }
}
