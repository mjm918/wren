//! The chat client: any OpenAI-compatible server.

use std::fmt;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use async_openai::error::OpenAIError;
use async_openai::traits::RequestOptionsBuilder;
use async_openai::types::chat::{
    ChatCompletionRequestAssistantMessage, ChatCompletionRequestMessage,
    ChatCompletionRequestSystemMessage, ChatCompletionRequestUserMessage,
    CreateChatCompletionRequest,
};
use async_openai::types::stream::StreamResponse;
use futures::StreamExt;
use http::header::ACCEPT;
use serde_json::Value;

use crate::destination::describe_url;
use crate::error::{
    error_chain, from_reqwest, from_status, invalid_config, invalid_input, scrub, AiError, Result,
    Service,
};
use crate::prompts;
use crate::transport::{HttpFailure, ServerConfig, TolerantService, Unreadable, EVENT_STREAM};
use crate::types::{
    AiConfig, ChatChunk, ChatMessage, ConnectionInfo, ContextBudget, ModelInfo, Role,
};
use crate::AiStream;

/// How long we wait for the server to close the stream after it has already
/// told us the answer is finished.
const END_OF_STREAM_GRACE: Duration = Duration::from_secs(2);
const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
/// Longest silence on an open connection. Local models can be slow to load.
const READ_TIMEOUT: Duration = Duration::from_secs(300);
/// Token limit of the tiny chat used by "Test connection".
const TEST_MAX_TOKENS: u32 = 16;

/// A client for one OpenAI-compatible chat server. Cheap to clone.
#[derive(Clone)]
pub struct AiClient {
    inner: Arc<Inner>,
}

struct Inner {
    config: AiConfig,
    openai: async_openai::Client<ServerConfig>,
    budget: ContextBudget,
    secrets: Vec<String>,
    /// Set after a server told us it wants `max_completion_tokens`.
    use_max_completion_tokens: AtomicBool,
    /// Set after a server told us it does not take our `temperature`.
    drop_temperature: AtomicBool,
}

impl fmt::Debug for AiClient {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("AiClient")
            .field("host", &describe_url(&self.inner.config.base_url).host)
            .field("model", &self.inner.config.model)
            .finish()
    }
}

/// A full answer from a call without streaming.
pub(crate) struct Answer {
    pub(crate) text: String,
    pub(crate) finish_reason: Option<String>,
}

impl AiClient {
    /// Makes a client. Nothing is sent yet.
    pub fn new(config: AiConfig) -> Result<AiClient> {
        let server = ServerConfig::new(&config)?;
        let http = reqwest::Client::builder()
            .user_agent(concat!("wren-ai/", env!("CARGO_PKG_VERSION")))
            .connect_timeout(CONNECT_TIMEOUT)
            .read_timeout(READ_TIMEOUT)
            .build()
            .map_err(|e| invalid_config(&format!("could not start the network client ({e}).")))?;
        let openai = async_openai::Client::build(http.clone(), server)
            .with_http_service(TolerantService::new(http));

        let mut secrets = Vec::new();
        if let Some(key) = config.api_key.as_deref().map(str::trim) {
            if !key.is_empty() {
                secrets.push(key.to_string());
            }
        }
        for header in &config.extra_headers {
            let value = header.value.trim();
            if !value.is_empty() {
                secrets.push(value.to_string());
            }
        }

        Ok(AiClient {
            inner: Arc::new(Inner {
                config,
                openai,
                budget: ContextBudget::default(),
                secrets,
                use_max_completion_tokens: AtomicBool::new(false),
                drop_temperature: AtomicBool::new(false),
            }),
        })
    }

    /// The same client with a different prompt size limit. Use a bigger
    /// budget for cloud models with a large context window.
    pub fn with_budget(&self, budget: ContextBudget) -> AiClient {
        let old = &self.inner;
        AiClient {
            inner: Arc::new(Inner {
                config: old.config.clone(),
                openai: old.openai.clone(),
                budget,
                secrets: old.secrets.clone(),
                use_max_completion_tokens: AtomicBool::new(
                    old.use_max_completion_tokens.load(Ordering::Relaxed),
                ),
                drop_temperature: AtomicBool::new(old.drop_temperature.load(Ordering::Relaxed)),
            }),
        }
    }

    pub(crate) fn budget(&self) -> ContextBudget {
        self.inner.budget
    }

    /// Lists the models the server offers (`GET /models`).
    pub async fn list_models(&self) -> Result<Vec<ModelInfo>> {
        let value: Value = self
            .inner
            .openai
            .models()
            .list_byot()
            .await
            .map_err(|e| self.map_error(e))?;
        if let Some(error) = self.error_in_body(&value) {
            return Err(error);
        }
        let items = value
            .get("data")
            .or_else(|| value.get("models"))
            .unwrap_or(&value)
            .as_array()
            .ok_or_else(|| AiError::BadResponse {
                service: Service::Ai,
                detail: scrub(&format!("no model list in: {value}"), &self.inner.secrets),
            })?;
        let mut models = Vec::new();
        for item in items {
            let id = match item {
                Value::String(id) => Some(id.as_str()),
                _ => ["id", "name", "model"]
                    .iter()
                    .find_map(|key| item.get(key).and_then(Value::as_str)),
            };
            let Some(id) = id.map(str::trim).filter(|id| !id.is_empty()) else {
                continue;
            };
            models.push(ModelInfo {
                id: id.to_string(),
                owned_by: item
                    .get("owned_by")
                    .and_then(Value::as_str)
                    .map(str::to_string),
            });
        }
        Ok(models)
    }

    /// Sends the messages and waits for the whole answer.
    ///
    /// An empty answer is an error, so `Ok` always has some text.
    pub async fn chat(&self, messages: Vec<ChatMessage>) -> Result<String> {
        let answer = self.complete(&messages, None).await?;
        if answer.text.trim().is_empty() {
            return Err(AiError::BadResponse {
                service: Service::Ai,
                detail: format!(
                    "the answer was empty (finish_reason: {})",
                    answer.finish_reason.as_deref().unwrap_or("none")
                ),
            });
        }
        Ok(answer.text)
    }

    /// Sends the messages and gives the answer piece by piece.
    ///
    /// The stream ends with one chunk where `done` is true, or with one error.
    /// Dropping the stream stops the request.
    pub fn chat_stream(&self, messages: Vec<ChatMessage>) -> AiStream<ChatChunk> {
        let client = self.clone();
        Box::pin(async_stream::stream! {
            let mut events = match client.open_stream(&messages).await {
                Ok(events) => events,
                Err(error) => {
                    yield Err(error);
                    return;
                }
            };
            let mut finish_reason: Option<String> = None;
            let mut understood = false;
            loop {
                let next = if finish_reason.is_some() {
                    // The answer is complete. Do not hang on a server that
                    // forgets to close the stream.
                    tokio::time::timeout(END_OF_STREAM_GRACE, events.next())
                        .await
                        .unwrap_or(None)
                } else {
                    events.next().await
                };
                let Some(item) = next else { break };
                let value = match item {
                    Ok(value) => value,
                    // One event that is not JSON: skip it, keep the stream.
                    Err(OpenAIError::JSONDeserialize(..)) => continue,
                    Err(error) => {
                        yield Err(client.map_error(error));
                        return;
                    }
                };
                if let Some(error) = client.error_in_body(&value) {
                    yield Err(error);
                    return;
                }
                let Some(piece) = read_choice(&value) else { continue };
                understood = true;
                if piece.finish_reason.is_some() {
                    finish_reason = piece.finish_reason;
                }
                if !piece.text.is_empty() {
                    yield Ok(ChatChunk {
                        delta: piece.text,
                        done: false,
                        finish_reason: None,
                    });
                }
            }
            if !understood {
                yield Err(AiError::BadResponse {
                    service: Service::Ai,
                    detail: "the stream had no chat data in it".to_string(),
                });
                return;
            }
            yield Ok(ChatChunk {
                delta: String::new(),
                done: true,
                finish_reason,
            });
        })
    }

    /// Checks the address, key and model for the settings screen.
    ///
    /// Server and network problems do not come back as `Err`: they are
    /// reported with `ok: false` and a plain `note`.
    pub async fn test_connection(&self) -> Result<ConnectionInfo> {
        let model = self.inner.config.model.trim().to_string();
        let started = Instant::now();
        let listed = self.list_models().await;
        let list_ms = started.elapsed().as_millis() as u64;

        if model.is_empty() {
            return Ok(match listed {
                Ok(models) => ConnectionInfo {
                    ok: true,
                    model_found: false,
                    latency_ms: list_ms,
                    note: format!(
                        "Connected. The server offers {} models. Pick one.",
                        models.len()
                    ),
                },
                Err(error) => ConnectionInfo {
                    ok: false,
                    model_found: false,
                    latency_ms: list_ms,
                    note: self.note_for(&error).await,
                },
            });
        }

        let is_listed = listed
            .as_ref()
            .map(|models| models.iter().any(|m| m.id == model))
            .unwrap_or(false);

        // Listing models proves little: some servers list them without a key.
        // A tiny real chat proves the address, the key and the model at once.
        let started = Instant::now();
        let chat = self
            .complete(
                &[ChatMessage::user(prompts::CONNECTION_TEST)],
                Some(TEST_MAX_TOKENS),
            )
            .await;
        let chat_ms = started.elapsed().as_millis() as u64;

        Ok(match chat {
            Ok(_) => ConnectionInfo {
                ok: true,
                model_found: true,
                latency_ms: chat_ms,
                note: format!("Connected. The model {model} answered."),
            },
            Err(error) => {
                let note = match (&error, &listed) {
                    (AiError::NotFound { .. }, Ok(models)) if !is_listed && !models.is_empty() => {
                        format!("The server works, but it does not have the model {model}.")
                    }
                    _ => self.note_for(&error).await,
                };
                ConnectionInfo {
                    ok: false,
                    model_found: is_listed,
                    latency_ms: chat_ms,
                    note,
                }
            }
        })
    }

    /// A plain sentence for a failed connection test. When the address has no
    /// path and the server says "not found", checks if adding `/v1` helps.
    async fn note_for(&self, error: &AiError) -> String {
        if matches!(error, AiError::NotFound { .. }) {
            let base = self.inner.config.base_url.trim().trim_end_matches('/');
            let has_path = url::Url::parse(base)
                .map(|u| !u.path().trim_matches('/').is_empty())
                .unwrap_or(true);
            if !has_path {
                let mut config = self.inner.config.clone();
                config.base_url = format!("{base}/v1");
                if let Ok(client) = AiClient::new(config) {
                    if client.list_models().await.is_ok() {
                        return "The server answered, but the address looks incomplete. Add /v1 to the end of it.".to_string();
                    }
                }
            }
        }
        error.to_string()
    }

    // -----------------------------------------------------------------------
    // Internals
    // -----------------------------------------------------------------------

    /// One chat call without streaming.
    pub(crate) async fn complete(
        &self,
        messages: &[ChatMessage],
        max_tokens: Option<u32>,
    ) -> Result<Answer> {
        self.check_ready(messages)?;
        let mut retries = 0;
        loop {
            let request = self.build_request(messages, false, max_tokens);
            let result: std::result::Result<Value, OpenAIError> =
                self.inner.openai.chat().create_byot(request).await;
            match result {
                Ok(value) => {
                    if let Some(error) = self.error_in_body(&value) {
                        return Err(error);
                    }
                    let piece = read_choice(&value).ok_or_else(|| AiError::BadResponse {
                        service: Service::Ai,
                        detail: scrub(&format!("no answer in: {value}"), &self.inner.secrets),
                    })?;
                    return Ok(Answer {
                        text: piece.text,
                        finish_reason: piece.finish_reason,
                    });
                }
                Err(error) => {
                    let error = self.map_error(error);
                    if retries < 2 && self.learn_from(&error, max_tokens) {
                        retries += 1;
                        continue;
                    }
                    return Err(error);
                }
            }
        }
    }

    /// Opens one streaming chat call.
    async fn open_stream(&self, messages: &[ChatMessage]) -> Result<StreamResponse<Value>> {
        self.check_ready(messages)?;
        let mut retries = 0;
        loop {
            let request = self.build_request(messages, true, None);
            let chat = self
                .inner
                .openai
                .chat()
                .header(ACCEPT, EVENT_STREAM)
                .map_err(|e| self.map_error(e))?;
            let result: std::result::Result<StreamResponse<Value>, OpenAIError> =
                chat.create_stream_byot(request).await;
            match result {
                Ok(events) => return Ok(events),
                Err(error) => {
                    let error = self.map_error(error);
                    if retries < 2 && self.learn_from(&error, None) {
                        retries += 1;
                        continue;
                    }
                    return Err(error);
                }
            }
        }
    }

    fn check_ready(&self, messages: &[ChatMessage]) -> Result<()> {
        if self.inner.config.model.trim().is_empty() {
            return Err(invalid_config("no model is chosen."));
        }
        if messages.is_empty() {
            return Err(invalid_input("There is no message to send."));
        }
        Ok(())
    }

    #[allow(deprecated)] // `max_tokens` is what most compatible servers still read.
    fn build_request(
        &self,
        messages: &[ChatMessage],
        stream: bool,
        max_tokens: Option<u32>,
    ) -> CreateChatCompletionRequest {
        let config = &self.inner.config;
        let mut request = CreateChatCompletionRequest {
            model: config.model.trim().to_string(),
            messages: messages.iter().map(to_request_message).collect(),
            ..Default::default()
        };
        if stream {
            request.stream = Some(true);
        }
        if !self.inner.drop_temperature.load(Ordering::Relaxed) {
            request.temperature = config.temperature;
        }
        let max_tokens = max_tokens.or(config.max_tokens);
        if self.inner.use_max_completion_tokens.load(Ordering::Relaxed) {
            request.max_completion_tokens = max_tokens;
        } else {
            request.max_tokens = max_tokens;
        }
        request
    }

    /// Some models refuse `max_tokens` or a custom `temperature`. When the
    /// server says so, remember it and tell the caller to try once more.
    fn learn_from(&self, error: &AiError, max_tokens: Option<u32>) -> bool {
        let AiError::Rejected { status, body, .. } = error else {
            return false;
        };
        if !matches!(status, 400 | 422) {
            return false;
        }
        let body = body.to_ascii_lowercase();
        let sent_max_tokens = max_tokens.or(self.inner.config.max_tokens).is_some();
        if sent_max_tokens
            && body.contains("max_completion_tokens")
            && !self
                .inner
                .use_max_completion_tokens
                .swap(true, Ordering::Relaxed)
        {
            return true;
        }
        if self.inner.config.temperature.is_some()
            && body.contains("temperature")
            && !self.inner.drop_temperature.swap(true, Ordering::Relaxed)
        {
            return true;
        }
        false
    }

    /// Finds an error that a server put inside a "successful" answer or
    /// stream event: `{"error": {"message": "...", "code": ...}}`.
    fn error_in_body(&self, value: &Value) -> Option<AiError> {
        let error = value.get("error").filter(|e| !e.is_null())?;
        let secrets = &self.inner.secrets;
        let body = scrub(&value.to_string(), secrets);
        let message = match error {
            Value::String(text) => text.clone(),
            _ => error
                .get("message")
                .and_then(Value::as_str)
                .map(str::to_string)
                .unwrap_or_else(|| error.to_string()),
        };
        let message = scrub(&message, secrets);
        // Gateways often put the HTTP status of the real provider in `code`.
        let code = error.get("code").or_else(|| error.get("status"));
        let status = code
            .and_then(Value::as_u64)
            .or_else(|| code.and_then(Value::as_str).and_then(|c| c.parse().ok()))
            .filter(|c| (400..600).contains(c));
        let kind = [error.get("type"), error.get("code")]
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
            .collect::<Vec<_>>()
            .join(" ")
            .to_ascii_lowercase();
        if let Some(status) = status {
            return Some(from_status(Service::Ai, status as u16, &body, secrets));
        }
        let status = if kind.contains("insufficient_quota") {
            Some(402)
        } else if kind.contains("rate_limit") {
            Some(429)
        } else if kind.contains("invalid_api_key") || kind.contains("authentication") {
            Some(401)
        } else if kind.contains("model_not_found") {
            Some(404)
        } else {
            None
        };
        Some(match status {
            Some(status) => from_status(Service::Ai, status, &body, secrets),
            None => AiError::ServerSaid {
                service: Service::Ai,
                message,
                body,
            },
        })
    }

    pub(crate) fn map_error(&self, error: OpenAIError) -> AiError {
        let secrets = &self.inner.secrets;
        match error {
            OpenAIError::Boxed(inner) => match inner.downcast::<HttpFailure>() {
                Ok(failure) => from_status(Service::Ai, failure.status, &failure.body, secrets),
                Err(inner) => match inner.downcast::<Unreadable>() {
                    Ok(unreadable) => AiError::BadResponse {
                        service: Service::Ai,
                        detail: scrub(&unreadable.detail, secrets),
                    },
                    Err(other) => AiError::BadResponse {
                        service: Service::Ai,
                        detail: scrub(&error_chain(other.as_ref()), secrets),
                    },
                },
            },
            OpenAIError::Reqwest(error) => from_reqwest(Service::Ai, error, secrets),
            OpenAIError::ApiError(response) => from_status(
                Service::Ai,
                response.status_code.as_u16(),
                &response.api_error.to_string(),
                secrets,
            ),
            OpenAIError::JSONDeserialize(error, content) => AiError::BadResponse {
                service: Service::Ai,
                detail: scrub(&format!("{error}; body: {content}"), secrets),
            },
            OpenAIError::StreamError(error) => AiError::ConnectionLost {
                service: Service::Ai,
                detail: scrub(&error.to_string(), secrets),
            },
            OpenAIError::InvalidArgument(message) => AiError::InvalidInput {
                message: scrub(&message, secrets),
            },
            other => AiError::BadResponse {
                service: Service::Ai,
                detail: scrub(&other.to_string(), secrets),
            },
        }
    }
}

fn to_request_message(message: &ChatMessage) -> ChatCompletionRequestMessage {
    let content = message.content.as_str();
    match message.role {
        Role::System => ChatCompletionRequestSystemMessage::from(content).into(),
        Role::User => ChatCompletionRequestUserMessage::from(content).into(),
        Role::Assistant => ChatCompletionRequestAssistantMessage::from(content).into(),
    }
}

/// The part of an answer or stream event we care about.
struct Piece {
    text: String,
    finish_reason: Option<String>,
}

/// Reads the first choice of a chat answer or stream event.
///
/// Works for stream events (`delta`), full answers (`message`) and the old
/// completion shape (`text`). Extra fields such as `reasoning` are ignored.
/// Returns `None` when the value is not chat data at all. An event with an
/// empty `choices` list is chat data with nothing in it.
fn read_choice(value: &Value) -> Option<Piece> {
    let choices = value.get("choices")?.as_array()?;
    let Some(choice) = choices.first() else {
        return Some(Piece {
            text: String::new(),
            finish_reason: None,
        });
    };
    let content = choice
        .get("delta")
        .and_then(|d| d.get("content"))
        .filter(|c| !c.is_null())
        .or_else(|| choice.get("message").and_then(|m| m.get("content")))
        .or_else(|| choice.get("text"));
    Some(Piece {
        text: content.map(content_text).unwrap_or_default(),
        finish_reason: choice
            .get("finish_reason")
            .and_then(Value::as_str)
            .filter(|reason| !reason.is_empty())
            .map(str::to_string),
    })
}

/// Content is a string on most servers and a list of parts on a few.
fn content_text(content: &Value) -> String {
    match content {
        Value::String(text) => text.clone(),
        Value::Array(parts) => parts
            .iter()
            .filter_map(|part| match part {
                Value::String(text) => Some(text.as_str()),
                _ => part.get("text").and_then(Value::as_str),
            })
            .collect(),
        _ => String::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn reads_stream_events_and_full_answers() {
        let delta =
            json!({"choices":[{"delta":{"content":"Hi","reasoning":"hmm"},"finish_reason":null}]});
        let piece = read_choice(&delta).unwrap();
        assert_eq!(piece.text, "Hi");
        assert_eq!(piece.finish_reason, None);

        let full = json!({"choices":[{"message":{"role":"assistant","content":"Hello"},"finish_reason":"stop"}]});
        let piece = read_choice(&full).unwrap();
        assert_eq!(piece.text, "Hello");
        assert_eq!(piece.finish_reason.as_deref(), Some("stop"));

        let parts = json!({"choices":[{"message":{"content":[{"type":"text","text":"a"},{"type":"text","text":"b"}]}}]});
        assert_eq!(read_choice(&parts).unwrap().text, "ab");

        let null_content = json!({"choices":[{"delta":{"content":null,"role":"assistant"}}]});
        assert_eq!(read_choice(&null_content).unwrap().text, "");

        let empty = json!({"choices":[],"usage":{"total_tokens":3}});
        assert_eq!(read_choice(&empty).unwrap().text, "");

        assert!(read_choice(&json!({"hello":"world"})).is_none());
    }
}
