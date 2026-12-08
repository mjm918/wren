//! Live speech over WebSocket (ElevenLabs).
//!
//! * [`VoiceClient::tts_realtime`]: send text in as it is written, get audio
//!   out as it is made.
//!   `wss://…/v1/text-to-speech/{voice_id}/stream-input`
//! * [`VoiceClient::stt_realtime`]: send raw audio in, get partial and final
//!   text out.
//!   `wss://…/v1/speech-to-text/realtime`
//!
//! Each session runs one small background task that owns the socket. Dropping
//! the session, or the stream it gave you, closes the connection.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use base64::engine::general_purpose::STANDARD as BASE64;
use base64::Engine;
use futures::{SinkExt, StreamExt};
use rustls_platform_verifier::BuilderVerifierExt;
use serde_json::{json, Value};
use tokio::net::TcpStream;
use tokio::sync::mpsc;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::protocol::frame::coding::CloseCode;
use tokio_tungstenite::tungstenite::protocol::CloseFrame;
use tokio_tungstenite::tungstenite::{Error as WsError, Message};
use tokio_tungstenite::{
    connect_async_tls_with_config, Connector, MaybeTlsStream, WebSocketStream,
};
use url::Url;

use crate::error::{error_chain, from_status, invalid_input, scrub, AiError, Result, Service};
use crate::types::{SttRealtimeEvent, SttRealtimeOptions};
use crate::voice::{
    words_from, RawWord, VoiceClient, DEFAULT_STT_REALTIME_MODEL, KEY_HEADER, OUTPUT_FORMAT,
};
use crate::AiStream;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
/// How long we give the socket to say goodbye before we just drop it.
const CLOSE_TIMEOUT: Duration = Duration::from_millis(500);
/// How many outgoing messages may wait. Senders slow down when it is full.
const OUTGOING_QUEUE: usize = 256;
const PCM_RATES: [u32; 6] = [8_000, 16_000, 22_050, 24_000, 44_100, 48_000];

type Socket = WebSocketStream<MaybeTlsStream<TcpStream>>;

// ---------------------------------------------------------------------------
// Text to speech
// ---------------------------------------------------------------------------

/// A live text-to-speech session.
///
/// Call [`send_text`](Self::send_text) as text arrives, then
/// [`finish`](Self::finish). Read the audio (MP3 pieces) from
/// [`audio`](Self::audio).
pub struct TtsRealtime {
    link: Link<Vec<u8>>,
    /// Text that ends in the middle of a word waits here for the rest.
    pending: Mutex<String>,
    finished: Mutex<bool>,
}

impl TtsRealtime {
    /// Adds text to speak. It can be any piece of text, even half a word:
    /// whole words are sent on, the rest waits for the next call.
    pub async fn send_text(&self, text: &str) -> Result<()> {
        self.check_open()?;
        let ready = {
            let mut pending = lock(&self.pending);
            pending.push_str(text);
            take_whole_words(&mut pending)
        };
        match ready {
            Some(words) => {
                self.link
                    .send(Outgoing::Text(text_message(&words, false)))
                    .await
            }
            None => Ok(()),
        }
    }

    /// Asks the service to speak everything sent so far right now, without
    /// waiting for more text. The session stays open.
    pub async fn flush(&self) -> Result<()> {
        self.check_open()?;
        let rest = std::mem::take(&mut *lock(&self.pending));
        self.link
            .send(Outgoing::Text(text_message(&rest, true)))
            .await
    }

    /// Says "no more text". The audio stream ends after the last audio.
    pub async fn finish(&self) -> Result<()> {
        self.check_open()?;
        *lock(&self.finished) = true;
        let rest = std::mem::take(&mut *lock(&self.pending));
        if !rest.trim().is_empty() {
            self.link
                .send(Outgoing::Text(text_message(&rest, false)))
                .await?;
        }
        // An empty text is the documented "end of input" message.
        self.link
            .send(Outgoing::Last(json!({ "text": "" }).to_string()))
            .await
    }

    /// The audio, in pieces, as it arrives. Can be taken once. Dropping it
    /// closes the session.
    pub fn audio(&self) -> AiStream<Vec<u8>> {
        self.link.take_stream()
    }

    /// Closes the session now.
    pub fn close(&self) {
        self.link.close();
    }

    fn check_open(&self) -> Result<()> {
        if *lock(&self.finished) {
            return Err(invalid_input("This speech session is already finished."));
        }
        Ok(())
    }
}

/// One text message of the stream-input protocol. The service wants every
/// text to end with a space.
fn text_message(text: &str, flush: bool) -> String {
    let mut text = text.to_string();
    if !text.ends_with(' ') {
        text.push(' ');
    }
    if flush {
        json!({ "text": text, "flush": true }).to_string()
    } else {
        json!({ "text": text }).to_string()
    }
}

/// Takes everything up to the last word edge out of the buffer.
fn take_whole_words(pending: &mut String) -> Option<String> {
    const CJK_STOPS: [char; 7] = ['。', '！', '？', '、', '，', '；', '：'];
    let cut = pending
        .char_indices()
        .filter(|(_, c)| c.is_whitespace() || CJK_STOPS.contains(c))
        .map(|(index, c)| index + c.len_utf8())
        .next_back()?;
    let rest = pending.split_off(cut);
    let words = std::mem::replace(pending, rest);
    (!words.trim().is_empty()).then_some(words)
}

fn decode_tts(text: &str, secrets: &[String]) -> Decoded<Vec<u8>> {
    let mut decoded = Decoded::default();
    let Ok(value) = serde_json::from_str::<Value>(text) else {
        return decoded;
    };
    let audio = value.get("audio").and_then(Value::as_str).unwrap_or("");
    let has_error = value.get("error").is_some_and(|e| !e.is_null())
        || (audio.is_empty() && value.get("code").is_some() && value.get("message").is_some());
    if has_error {
        let kind = value.get("error").and_then(Value::as_str).unwrap_or("");
        let message = value.get("message").and_then(Value::as_str).unwrap_or(kind);
        let code = value.get("code").and_then(Value::as_u64);
        decoded.items.push(Err(socket_error(
            &format!("{kind} {message}"),
            code == Some(1008),
            message,
            text,
            secrets,
        )));
        decoded.end = true;
        return decoded;
    }
    if !audio.is_empty() {
        decoded.items.push(match BASE64.decode(audio) {
            Ok(bytes) => Ok(bytes),
            Err(error) => Err(AiError::BadResponse {
                service: Service::Voice,
                detail: format!("audio was not valid base64: {error}"),
            }),
        });
    }
    if value.get("isFinal").and_then(Value::as_bool) == Some(true) {
        decoded.end = true;
    }
    decoded
}

// ---------------------------------------------------------------------------
// Speech to text
// ---------------------------------------------------------------------------

/// A live speech-to-text session.
///
/// Call [`send_audio`](Self::send_audio) with raw 16-bit mono PCM as it is
/// recorded. Read text from [`events`](Self::events).
pub struct SttRealtime {
    link: Link<SttRealtimeEvent>,
    sample_rate: u32,
}

impl SttRealtime {
    /// Sends the next piece of audio (raw 16-bit little-endian mono PCM at
    /// the sample rate given in the options).
    pub async fn send_audio(&self, pcm: Vec<u8>) -> Result<()> {
        if pcm.is_empty() {
            return Ok(());
        }
        self.link
            .send(Outgoing::Text(self.chunk_message(&pcm, false)))
            .await
    }

    /// Ends the current segment: the service answers with a `Final` event.
    /// Only needed when `auto_commit` is off.
    pub async fn commit(&self) -> Result<()> {
        self.link
            .send(Outgoing::Text(self.chunk_message(&[], true)))
            .await
    }

    /// The transcript events. Can be taken once. Dropping it closes the
    /// session. Problems the service reports come as `Err` items; small ones
    /// do not end the stream, the stream ends when the connection closes.
    pub fn events(&self) -> AiStream<SttRealtimeEvent> {
        self.link.take_stream()
    }

    /// Closes the session now.
    pub fn close(&self) {
        self.link.close();
    }

    fn chunk_message(&self, pcm: &[u8], commit: bool) -> String {
        json!({
            "message_type": "input_audio_chunk",
            "audio_base_64": BASE64.encode(pcm),
            "commit": commit,
            "sample_rate": self.sample_rate,
        })
        .to_string()
    }
}

fn decode_stt(text: &str, secrets: &[String]) -> Decoded<SttRealtimeEvent> {
    let mut decoded = Decoded::default();
    let Ok(value) = serde_json::from_str::<Value>(text) else {
        return decoded;
    };
    let kind = value
        .get("message_type")
        .and_then(Value::as_str)
        .unwrap_or("");
    let field = |name: &str| {
        value
            .get(name)
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string()
    };
    match kind {
        "session_started" => decoded.items.push(Ok(SttRealtimeEvent::Started {
            session_id: field("session_id"),
        })),
        "partial_transcript" => decoded.items.push(Ok(SttRealtimeEvent::Partial {
            text: field("text"),
        })),
        "committed_transcript" => decoded.items.push(Ok(SttRealtimeEvent::Final {
            text: field("text"),
        })),
        "committed_transcript_with_timestamps" => {
            let words: Vec<RawWord> = value
                .get("words")
                .cloned()
                .and_then(|w| serde_json::from_value(w).ok())
                .unwrap_or_default();
            decoded.items.push(Ok(SttRealtimeEvent::FinalWords {
                text: field("text"),
                language: Some(field("language_code")).filter(|l| !l.is_empty()),
                words: words_from(words),
            }));
        }
        // Problems that end the session.
        "auth_error" | "quota_exceeded" | "unaccepted_terms" | "session_time_limit_exceeded" => {
            decoded.items.push(Err(socket_error(
                kind,
                false,
                &field("error"),
                text,
                secrets,
            )));
            decoded.end = true;
        }
        // Problems the session can live through.
        "error"
        | "commit_throttled"
        | "rate_limited"
        | "queue_overflow"
        | "resource_exhausted"
        | "input_error"
        | "invalid_request"
        | "chunk_size_exceeded"
        | "insufficient_audio_activity"
        | "transcriber_error" => {
            decoded.items.push(Err(socket_error(
                kind,
                false,
                &field("error"),
                text,
                secrets,
            )));
        }
        // Warnings, speaker and entity events and anything new: not needed.
        _ => {}
    }
    decoded
}

// ---------------------------------------------------------------------------
// Opening sessions
// ---------------------------------------------------------------------------

impl VoiceClient {
    /// Opens a live text-to-speech session with the client's voice and model.
    ///
    /// Good when the text itself is still being written (for example by the
    /// AI). If you already have the whole text, `text_to_speech_stream` is
    /// simpler and just as fast.
    pub async fn tts_realtime(&self) -> Result<TtsRealtime> {
        let inner = &self.inner;
        let mut url = self.url(&["v1", "text-to-speech", &inner.voice_id, "stream-input"]);
        url.query_pairs_mut()
            .append_pair("model_id", &inner.tts_model)
            .append_pair("output_format", OUTPUT_FORMAT);
        let socket = self.open_socket(url).await?;
        let secrets = inner.secrets.clone();
        let link = Link::start(
            socket,
            move |text| decode_tts(text, &secrets),
            inner.secrets.clone(),
        );
        // The protocol starts with a single space.
        link.send(Outgoing::Text(json!({ "text": " " }).to_string()))
            .await?;
        Ok(TtsRealtime {
            link,
            pending: Mutex::new(String::new()),
            finished: Mutex::new(false),
        })
    }

    /// Opens a live speech-to-text session.
    ///
    /// The audio you send must be raw 16-bit mono PCM. Other formats such as
    /// Opus are not accepted by this API.
    pub async fn stt_realtime(&self, opts: SttRealtimeOptions) -> Result<SttRealtime> {
        if !PCM_RATES.contains(&opts.sample_rate) {
            return Err(invalid_input(
                "The sample rate must be 8000, 16000, 22050, 24000, 44100 or 48000.",
            ));
        }
        let inner = &self.inner;
        let mut url = self.url(&["v1", "speech-to-text", "realtime"]);
        {
            let mut query = url.query_pairs_mut();
            query
                .append_pair("model_id", &realtime_model(&inner.stt_model))
                .append_pair("audio_format", &format!("pcm_{}", opts.sample_rate))
                .append_pair(
                    "commit_strategy",
                    if opts.auto_commit { "vad" } else { "manual" },
                );
            if opts.word_times {
                query.append_pair("include_timestamps", "true");
            }
            if let Some(language) = opts.language.as_deref().map(str::trim) {
                if !language.is_empty() {
                    query.append_pair("language_code", language);
                }
            }
        }
        let socket = self.open_socket(url).await?;
        let secrets = inner.secrets.clone();
        let link = Link::start(
            socket,
            move |text| decode_stt(text, &secrets),
            inner.secrets.clone(),
        );
        Ok(SttRealtime {
            link,
            sample_rate: opts.sample_rate,
        })
    }

    async fn open_socket(&self, mut url: Url) -> Result<Socket> {
        let secrets = &self.inner.secrets;
        let secure = url.scheme() == "https";
        // http -> ws, https -> wss
        let _ = url.set_scheme(if secure { "wss" } else { "ws" });
        let mut request =
            url.as_str()
                .into_client_request()
                .map_err(|e| AiError::InvalidConfig {
                    message: format!("the voice address cannot be used for live speech ({e})."),
                })?;
        request
            .headers_mut()
            .insert(KEY_HEADER, self.inner.key_header.clone());
        let connector = if secure {
            Connector::Rustls(self.tls_config()?)
        } else {
            Connector::Plain
        };
        let connecting = connect_async_tls_with_config(request, None, true, Some(connector));
        match tokio::time::timeout(CONNECT_TIMEOUT, connecting).await {
            Ok(Ok((socket, _response))) => Ok(socket),
            Ok(Err(error)) => Err(socket_failure(error, true, secrets)),
            Err(_) => Err(AiError::TimedOut {
                service: Service::Voice,
                detail: "the live connection did not open in time".to_string(),
            }),
        }
    }

    /// TLS for WebSockets: the system's trusted certificates and an explicit
    /// crypto provider, so it works no matter what else the app links.
    fn tls_config(&self) -> Result<Arc<rustls::ClientConfig>> {
        self.inner
            .tls
            .get_or_init(|| {
                let provider = rustls::crypto::CryptoProvider::get_default()
                    .cloned()
                    .unwrap_or_else(|| Arc::new(rustls::crypto::aws_lc_rs::default_provider()));
                let config = rustls::ClientConfig::builder_with_provider(provider)
                    .with_safe_default_protocol_versions()
                    .map_err(|e| e.to_string())?
                    .with_platform_verifier()
                    .map_err(|e| e.to_string())?
                    .with_no_client_auth();
                Ok(Arc::new(config))
            })
            .clone()
            .map_err(|detail| AiError::Unreachable {
                service: Service::Voice,
                detail: format!("could not set up a secure connection: {detail}"),
            })
    }
}

/// The live model that goes with the configured Scribe model.
fn realtime_model(stt_model: &str) -> String {
    let model = stt_model.trim();
    if model.ends_with("_realtime") || model.ends_with("_live") {
        model.to_string()
    } else if model == "scribe_v3" {
        "scribe_v3_live".to_string()
    } else {
        DEFAULT_STT_REALTIME_MODEL.to_string()
    }
}

// ---------------------------------------------------------------------------
// The background task that owns one socket
// ---------------------------------------------------------------------------

enum Outgoing {
    Text(String),
    /// The last message. After it we only read until the service is done.
    Last(String),
    Close,
}

/// What one incoming message turned into.
struct Decoded<T> {
    items: Vec<Result<T>>,
    /// True when the session is over after these items.
    end: bool,
}

impl<T> Default for Decoded<T> {
    fn default() -> Self {
        Decoded {
            items: Vec::new(),
            end: false,
        }
    }
}

/// The caller's side of a session.
struct Link<T> {
    outgoing: mpsc::Sender<Outgoing>,
    incoming: Mutex<Option<mpsc::UnboundedReceiver<Result<T>>>>,
}

impl<T: Send + 'static> Link<T> {
    fn start(
        socket: Socket,
        decode: impl FnMut(&str) -> Decoded<T> + Send + 'static,
        secrets: Vec<String>,
    ) -> Link<T> {
        let (outgoing, commands) = mpsc::channel(OUTGOING_QUEUE);
        let (events, incoming) = mpsc::unbounded_channel();
        tokio::spawn(run_socket(socket, commands, events, decode, secrets));
        Link {
            outgoing,
            incoming: Mutex::new(Some(incoming)),
        }
    }

    async fn send(&self, message: Outgoing) -> Result<()> {
        self.outgoing
            .send(message)
            .await
            .map_err(|_| AiError::ConnectionLost {
                service: Service::Voice,
                detail: "the live session is closed".to_string(),
            })
    }

    fn close(&self) {
        let _ = self.outgoing.try_send(Outgoing::Close);
    }

    fn take_stream(&self) -> AiStream<T> {
        match lock(&self.incoming).take() {
            Some(mut incoming) => {
                Box::pin(futures::stream::poll_fn(move |cx| incoming.poll_recv(cx)))
            }
            None => Box::pin(futures::stream::once(async {
                Err(invalid_input("This stream was already taken."))
            })),
        }
    }
}

async fn run_socket<T: Send + 'static>(
    socket: Socket,
    mut commands: mpsc::Receiver<Outgoing>,
    events: mpsc::UnboundedSender<Result<T>>,
    mut decode: impl FnMut(&str) -> Decoded<T> + Send + 'static,
    secrets: Vec<String>,
) {
    let (mut sink, mut source) = socket.split();
    let mut commands_open = true;
    let mut last_sent = false;

    'session: loop {
        tokio::select! {
            biased;
            // Nobody is listening any more: stop.
            _ = events.closed() => break,
            command = commands.recv(), if commands_open => {
                let text = match command {
                    Some(Outgoing::Text(text)) => text,
                    Some(Outgoing::Last(text)) => {
                        last_sent = true;
                        text
                    }
                    Some(Outgoing::Close) => break,
                    None => {
                        // The session handle is gone. Without a proper end,
                        // that means "stop". After one, keep reading.
                        commands_open = false;
                        if !last_sent {
                            break;
                        }
                        continue;
                    }
                };
                if let Err(error) = sink.send(Message::text(text)).await {
                    let _ = events.send(Err(socket_failure(error, false, &secrets)));
                    break;
                }
            }
            message = source.next() => match message {
                Some(Ok(Message::Text(text))) => {
                    let decoded = decode(text.as_str());
                    for item in decoded.items {
                        if events.send(item).is_err() {
                            break 'session;
                        }
                    }
                    if decoded.end {
                        break;
                    }
                }
                Some(Ok(Message::Close(frame))) => {
                    if let Some(error) = close_problem(frame, &secrets) {
                        let _ = events.send(Err(error));
                    }
                    break;
                }
                // Pings are answered by the library. Nothing else is used.
                Some(Ok(_)) => {}
                Some(Err(WsError::ConnectionClosed | WsError::AlreadyClosed)) | None => break,
                Some(Err(error)) => {
                    let _ = events.send(Err(socket_failure(error, false, &secrets)));
                    break;
                }
            }
        }
    }
    // Say goodbye if the other side is still there, but never wait long.
    let _ = tokio::time::timeout(CLOSE_TIMEOUT, sink.close()).await;
}

/// A close frame is a problem unless it is a normal goodbye.
fn close_problem(frame: Option<CloseFrame>, secrets: &[String]) -> Option<AiError> {
    let frame = frame?;
    if matches!(frame.code, CloseCode::Normal | CloseCode::Away) {
        return None;
    }
    let code = u16::from(frame.code);
    let reason = frame.reason.as_str();
    Some(socket_error(
        reason,
        frame.code == CloseCode::Policy,
        reason,
        &format!("websocket closed with code {code}: {reason}"),
        secrets,
    ))
}

/// Maps a problem reported inside a WebSocket to the matching error. There
/// is no HTTP status here, so `status` holds the HTTP code that means the
/// same thing.
fn socket_error(
    kind: &str,
    policy_violation: bool,
    message: &str,
    raw: &str,
    secrets: &[String],
) -> AiError {
    let kind = kind.to_ascii_lowercase();
    let has = |words: &[&str]| words.iter().any(|w| kind.contains(w));
    let status = if has(&["quota", "credit"]) {
        Some(402)
    } else if has(&[
        "rate_limit",
        "throttl",
        "too_many",
        "overflow",
        "exhausted",
        "busy",
    ]) {
        Some(429)
    } else if has(&["unaccepted_terms", "permission", "forbidden"]) {
        Some(403)
    } else if has(&["voice_not_found", "model_not_found", "does not exist"]) {
        Some(404)
    } else if has(&[
        "auth_error",
        "authentication",
        "unauthorized",
        "api_key",
        "api key",
    ]) || policy_violation
    {
        Some(401)
    } else {
        None
    };
    match status {
        Some(status) => from_status(Service::Voice, status, raw, secrets),
        None => AiError::ServerSaid {
            service: Service::Voice,
            message: scrub(message, secrets),
            body: scrub(raw, secrets),
        },
    }
}

/// Maps a WebSocket transport error. `connecting` tells a failed connect
/// from a connection that broke later.
fn socket_failure(error: WsError, connecting: bool, secrets: &[String]) -> AiError {
    match error {
        // The server answered the upgrade request with a normal HTTP error.
        WsError::Http(response) => {
            let status = response.status().as_u16();
            let body = response
                .body()
                .as_ref()
                .map(|b| String::from_utf8_lossy(b).into_owned())
                .unwrap_or_default();
            from_status(Service::Voice, status, &body, secrets)
        }
        other => {
            let detail = scrub(&error_chain(&other), secrets);
            if connecting {
                AiError::Unreachable {
                    service: Service::Voice,
                    detail,
                }
            } else {
                AiError::ConnectionLost {
                    service: Service::Voice,
                    detail,
                }
            }
        }
    }
}

fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn whole_words_are_taken_and_the_rest_waits() {
        let mut pending = String::from("Hello wor");
        assert_eq!(take_whole_words(&mut pending).as_deref(), Some("Hello "));
        assert_eq!(pending, "wor");
        assert_eq!(take_whole_words(&mut pending), None);
        pending.push_str("ld. Next");
        assert_eq!(take_whole_words(&mut pending).as_deref(), Some("world. "));
        assert_eq!(pending, "Next");

        let mut pending = String::from("こんにちは。元気");
        assert_eq!(
            take_whole_words(&mut pending).as_deref(),
            Some("こんにちは。")
        );
        assert_eq!(pending, "元気");

        let mut pending = String::from("   ");
        assert_eq!(take_whole_words(&mut pending), None);
    }

    #[test]
    fn text_messages_end_with_a_space() {
        let parse = |text: String| serde_json::from_str::<Value>(&text).unwrap();
        assert_eq!(
            parse(text_message("Hello", false)),
            json!({"text": "Hello "})
        );
        assert_eq!(
            parse(text_message("Hello ", false)),
            json!({"text": "Hello "})
        );
        assert_eq!(
            parse(text_message("", true)),
            json!({"text": " ", "flush": true})
        );
    }

    #[test]
    fn realtime_model_follows_the_configured_model() {
        assert_eq!(realtime_model("scribe_v2"), "scribe_v2_realtime");
        assert_eq!(realtime_model("scribe_v3"), "scribe_v3_live");
        assert_eq!(realtime_model("scribe_v3_live"), "scribe_v3_live");
        assert_eq!(realtime_model("scribe_v2_realtime"), "scribe_v2_realtime");
        assert_eq!(realtime_model("something_else"), "scribe_v2_realtime");
    }

    #[test]
    fn tts_messages_are_decoded() {
        let none: Vec<String> = Vec::new();
        let audio = decode_tts(r#"{"audio":"aGVsbG8=","isFinal":null}"#, &none);
        assert_eq!(audio.items.len(), 1);
        assert_eq!(audio.items[0].as_ref().unwrap(), b"hello");
        assert!(!audio.end);

        let last = decode_tts(r#"{"audio":null,"isFinal":true}"#, &none);
        assert!(last.items.is_empty());
        assert!(last.end);

        let bad_key = decode_tts(
            r#"{"message":"Invalid API key","error":"invalid_api_key","code":1008}"#,
            &none,
        );
        assert!(bad_key.end);
        assert!(matches!(bad_key.items[0], Err(AiError::WrongKey { .. })));

        let odd = decode_tts(r#"{"alignment":{}}"#, &none);
        assert!(odd.items.is_empty() && !odd.end);
        let junk = decode_tts("not json", &none);
        assert!(junk.items.is_empty() && !junk.end);
    }

    #[test]
    fn stt_errors_are_sorted() {
        let none: Vec<String> = Vec::new();
        let auth = decode_stt(r#"{"message_type":"auth_error","error":"bad key"}"#, &none);
        assert!(auth.end);
        assert!(matches!(auth.items[0], Err(AiError::WrongKey { .. })));

        let quota = decode_stt(
            r#"{"message_type":"quota_exceeded","error":"no more"}"#,
            &none,
        );
        assert!(quota.end);
        assert!(matches!(quota.items[0], Err(AiError::OutOfCredit { .. })));

        let slow = decode_stt(
            r#"{"message_type":"commit_throttled","error":"slow down"}"#,
            &none,
        );
        assert!(!slow.end);
        assert!(matches!(
            slow.items[0],
            Err(AiError::TooManyRequests { .. })
        ));

        let input = decode_stt(
            r#"{"message_type":"input_error","error":"bad audio"}"#,
            &none,
        );
        assert!(!input.end);
        match &input.items[0] {
            Err(AiError::ServerSaid { message, .. }) => assert_eq!(message, "bad audio"),
            other => panic!("unexpected: {other:?}"),
        }

        let unknown = decode_stt(r#"{"message_type":"warning","warning":"x"}"#, &none);
        assert!(unknown.items.is_empty() && !unknown.end);
    }
}
