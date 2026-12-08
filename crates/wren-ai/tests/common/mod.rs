//! Helpers shared by the integration tests: client builders, stream
//! collectors, a raw HTTP server that controls exactly how bytes are cut into
//! chunks, and a tiny WebSocket server.
#![allow(dead_code)]

use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use futures::StreamExt;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::task::JoinHandle;
use tokio_tungstenite::tungstenite::handshake::server::{ErrorResponse, Request, Response};
use tokio_tungstenite::WebSocketStream;
use wren_ai::{
    AiClient, AiConfig, AiStream, ChatChunk, ChatLine, Result, VoiceClient, VoiceConfig,
};

pub const KEY: &str = "sk-test-key-1234567890";
pub const VOICE_KEY: &str = "xi-test-key-0987654321";
pub const MODEL: &str = "test-model";

pub fn ai_config(base_url: &str) -> AiConfig {
    AiConfig {
        base_url: base_url.to_string(),
        api_key: Some(KEY.to_string()),
        model: MODEL.to_string(),
        temperature: None,
        max_tokens: None,
        extra_headers: Vec::new(),
    }
}

pub fn ai(base_url: &str) -> AiClient {
    AiClient::new(ai_config(base_url)).expect("client")
}

pub fn voice_config(base_url: &str) -> VoiceConfig {
    VoiceConfig {
        api_key: VOICE_KEY.to_string(),
        base_url: Some(base_url.to_string()),
        voice_id: Some("voice-123".to_string()),
        tts_model: None,
        stt_model: None,
    }
}

pub fn voice(base_url: &str) -> VoiceClient {
    VoiceClient::new(voice_config(base_url)).expect("voice client")
}

pub fn line(sender: &str, time: &str, text: &str) -> ChatLine {
    ChatLine {
        sender: sender.to_string(),
        time: time.to_string(),
        text: text.to_string(),
    }
}

/// Reads a whole stream. Stops at the first error.
pub async fn collect<T>(mut stream: AiStream<T>) -> Result<Vec<T>> {
    let mut items = Vec::new();
    while let Some(item) = stream.next().await {
        items.push(item?);
    }
    Ok(items)
}

/// Reads a whole stream, errors included.
pub async fn collect_all<T>(mut stream: AiStream<T>) -> Vec<Result<T>> {
    let mut items = Vec::new();
    while let Some(item) = stream.next().await {
        items.push(item);
    }
    items
}

/// The text of a finished chat stream. Also checks the stream's contract:
/// exactly one `done` chunk, and it is the last one.
pub async fn collect_text(stream: AiStream<ChatChunk>) -> Result<(String, Option<String>)> {
    let chunks = collect(stream).await?;
    let last = chunks.last().expect("a stream must end with a done chunk");
    assert!(last.done, "the last chunk must be done");
    assert!(last.delta.is_empty(), "the done chunk carries no text");
    assert_eq!(
        chunks.iter().filter(|c| c.done).count(),
        1,
        "one done chunk"
    );
    let text: String = chunks.iter().map(|c| c.delta.as_str()).collect();
    Ok((text, last.finish_reason.clone()))
}

/// One stream event: `data: {"choices":[{"delta":{"content":"..."}}]}`.
pub fn delta(text: &str) -> String {
    let event = serde_json::json!({
        "id": "chatcmpl-1",
        "object": "chat.completion.chunk",
        "created": 1,
        "model": MODEL,
        "choices": [{"index": 0, "delta": {"content": text}, "finish_reason": null}]
    });
    format!("data: {event}\n\n")
}

pub fn finish(reason: &str) -> String {
    let event = serde_json::json!({
        "id": "chatcmpl-1",
        "object": "chat.completion.chunk",
        "choices": [{"index": 0, "delta": {}, "finish_reason": reason}]
    });
    format!("data: {event}\n\n")
}

pub const DONE: &str = "data: [DONE]\n\n";

/// A full event stream body for the given text pieces.
pub fn sse(pieces: &[&str]) -> String {
    let mut body: String = pieces.iter().map(|p| delta(p)).collect();
    body.push_str(&finish("stop"));
    body.push_str(DONE);
    body
}

/// A normal, non-streamed chat answer.
pub fn completion(text: &str) -> serde_json::Value {
    serde_json::json!({
        "id": "chatcmpl-1",
        "object": "chat.completion",
        "created": 1,
        "model": MODEL,
        "choices": [{
            "index": 0,
            "message": {"role": "assistant", "content": text},
            "finish_reason": "stop"
        }],
        "usage": {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}
    })
}

// ---------------------------------------------------------------------------
// Raw HTTP server
// ---------------------------------------------------------------------------

pub struct RawReport {
    /// Request head and body, as text.
    pub request: String,
    /// True when the client closed the connection while we held it open.
    pub client_closed: bool,
}

/// Serves one request with a chunked answer. Each item of `pieces` is sent as
/// its own chunk, with a pause in between, so the client really sees the
/// bytes cut at those places. With `hold_open` the answer never ends: the
/// server waits for the client to hang up.
pub async fn serve_chunks(
    content_type: &'static str,
    pieces: Vec<Vec<u8>>,
    hold_open: bool,
) -> (String, JoinHandle<RawReport>) {
    serve_chunks_paced(content_type, pieces, Duration::from_millis(25), hold_open).await
}

/// Like [`serve_chunks`], with a chosen pause between chunks.
pub async fn serve_chunks_paced(
    content_type: &'static str,
    pieces: Vec<Vec<u8>>,
    pause: Duration,
    hold_open: bool,
) -> (String, JoinHandle<RawReport>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr = listener.local_addr().expect("addr");
    let handle = tokio::spawn(async move {
        let (mut socket, _) = listener.accept().await.expect("accept");
        socket.set_nodelay(true).ok();
        let request = read_http_request(&mut socket).await;
        let head = format!(
            "HTTP/1.1 200 OK\r\ncontent-type: {content_type}\r\ntransfer-encoding: chunked\r\n\r\n"
        );
        socket.write_all(head.as_bytes()).await.ok();
        for piece in pieces {
            let mut chunk = format!("{:x}\r\n", piece.len()).into_bytes();
            chunk.extend_from_slice(&piece);
            chunk.extend_from_slice(b"\r\n");
            if socket.write_all(&chunk).await.is_err() {
                break;
            }
            socket.flush().await.ok();
            tokio::time::sleep(pause).await;
        }
        let mut client_closed = false;
        if hold_open {
            let mut buffer = [0u8; 64];
            let wait = tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    match socket.read(&mut buffer).await {
                        Ok(0) | Err(_) => break,
                        Ok(_) => {}
                    }
                }
            });
            client_closed = wait.await.is_ok();
        } else {
            socket.write_all(b"0\r\n\r\n").await.ok();
            socket.flush().await.ok();
            socket.shutdown().await.ok();
        }
        RawReport {
            request,
            client_closed,
        }
    });
    (format!("http://{addr}"), handle)
}

async fn read_http_request(socket: &mut TcpStream) -> String {
    let mut data = Vec::new();
    let mut buffer = [0u8; 4096];
    loop {
        let n = socket.read(&mut buffer).await.unwrap_or(0);
        if n == 0 {
            break;
        }
        data.extend_from_slice(&buffer[..n]);
        let text = String::from_utf8_lossy(&data);
        if let Some(head_end) = text.find("\r\n\r\n") {
            let length = text[..head_end]
                .lines()
                .find_map(|l| {
                    let (name, value) = l.split_once(':')?;
                    name.eq_ignore_ascii_case("content-length")
                        .then(|| value.trim().parse::<usize>().ok())?
                })
                .unwrap_or(0);
            if data.len() >= head_end + 4 + length {
                break;
            }
        }
    }
    String::from_utf8_lossy(&data).into_owned()
}

/// An address where nothing listens.
pub async fn dead_address() -> String {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr: SocketAddr = listener.local_addr().expect("addr");
    drop(listener);
    format!("http://{addr}")
}

// ---------------------------------------------------------------------------
// WebSocket server
// ---------------------------------------------------------------------------

/// What the client sent when it opened the WebSocket.
#[derive(Clone, Default, Debug)]
pub struct Handshake {
    pub path: String,
    pub query: String,
    pub api_key: Option<String>,
}

impl Handshake {
    pub fn query_value(&self, name: &str) -> Option<String> {
        url::form_urlencoded::parse(self.query.as_bytes())
            .find(|(k, _)| k == name)
            .map(|(_, v)| v.into_owned())
    }
}

pub type ServerSocket = WebSocketStream<TcpStream>;

/// Starts a WebSocket server for one connection. `handler` plays the server
/// side. Returns the `http://` base address and the handler's result.
pub async fn ws_server<F, Fut, T>(handler: F) -> (String, JoinHandle<T>)
where
    F: FnOnce(ServerSocket, Handshake) -> Fut + Send + 'static,
    Fut: std::future::Future<Output = T> + Send + 'static,
    T: Send + 'static,
{
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr = listener.local_addr().expect("addr");
    let handle = tokio::spawn(async move {
        let (stream, _) = listener.accept().await.expect("accept");
        let seen = Arc::new(Mutex::new(Handshake::default()));
        let seen_in_callback = seen.clone();
        let callback = move |request: &Request, response: Response| {
            let mut handshake = seen_in_callback.lock().unwrap();
            handshake.path = request.uri().path().to_string();
            handshake.query = request.uri().query().unwrap_or("").to_string();
            handshake.api_key = request
                .headers()
                .get("xi-api-key")
                .and_then(|v| v.to_str().ok())
                .map(str::to_string);
            Ok::<Response, ErrorResponse>(response)
        };
        let socket = tokio_tungstenite::accept_hdr_async(stream, callback)
            .await
            .expect("websocket handshake");
        let handshake = seen.lock().unwrap().clone();
        handler(socket, handshake).await
    });
    (format!("http://{addr}"), handle)
}

/// A server that answers the WebSocket upgrade request with a plain HTTP
/// error, the way an API does for a wrong key.
pub async fn ws_refusing_server(status: u16, body: &'static str) -> String {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr = listener.local_addr().expect("addr");
    tokio::spawn(async move {
        let (mut socket, _) = listener.accept().await.expect("accept");
        let _request = read_http_request(&mut socket).await;
        let answer = format!(
            "HTTP/1.1 {status} Refused\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{body}",
            body.len()
        );
        socket.write_all(answer.as_bytes()).await.ok();
        socket.flush().await.ok();
        socket.shutdown().await.ok();
    });
    format!("http://{addr}")
}
