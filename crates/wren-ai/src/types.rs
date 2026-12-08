//! Plain data types of the public API.
//!
//! Everything here is "FFI friendly": public fields, only strings, bools,
//! numbers, `Option`, `Vec` and nested plain structs/enums. No lifetimes, no
//! generics, no types from other crates. `Debug` never prints a key.

use std::fmt;

// ---------------------------------------------------------------------------
// Chat settings
// ---------------------------------------------------------------------------

/// One extra HTTP header sent with every chat request.
#[derive(Clone, PartialEq, Eq, Default)]
pub struct Header {
    pub name: String,
    pub value: String,
}

impl fmt::Debug for Header {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        // Header values often carry secrets, so they are never printed.
        f.debug_struct("Header")
            .field("name", &self.name)
            .field("value", &"***")
            .finish()
    }
}

/// Settings for an OpenAI-compatible chat server.
#[derive(Clone, PartialEq, Default)]
pub struct AiConfig {
    /// For example `https://api.openai.com/v1` or `http://localhost:11434/v1`.
    pub base_url: String,
    /// Leave `None` for local servers that need no key.
    pub api_key: Option<String>,
    pub model: String,
    pub temperature: Option<f32>,
    pub max_tokens: Option<u32>,
    pub extra_headers: Vec<Header>,
}

impl fmt::Debug for AiConfig {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("AiConfig")
            .field("base_url", &self.base_url)
            .field("api_key", &self.api_key.as_ref().map(|_| "***"))
            .field("model", &self.model)
            .field("temperature", &self.temperature)
            .field("max_tokens", &self.max_tokens)
            .field("extra_headers", &self.extra_headers)
            .finish()
    }
}

/// Where the chat text is sent, so the app can tell people honestly.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Destination {
    /// True for this computer, a private network address or a `.local` name.
    pub is_local: bool,
    /// The host name or address, without port. Empty if the address is broken.
    pub host: String,
}

// ---------------------------------------------------------------------------
// Chat
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Role {
    System,
    User,
    Assistant,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChatMessage {
    pub role: Role,
    pub content: String,
}

impl ChatMessage {
    pub fn system(content: &str) -> ChatMessage {
        ChatMessage {
            role: Role::System,
            content: content.to_string(),
        }
    }

    pub fn user(content: &str) -> ChatMessage {
        ChatMessage {
            role: Role::User,
            content: content.to_string(),
        }
    }

    pub fn assistant(content: &str) -> ChatMessage {
        ChatMessage {
            role: Role::Assistant,
            content: content.to_string(),
        }
    }
}

/// One piece of a streamed answer.
///
/// A stream that ends well always ends with exactly one chunk where `done` is
/// true (its `delta` is empty).
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct ChatChunk {
    /// New text since the last chunk.
    pub delta: String,
    pub done: bool,
    /// Why the model stopped (`stop`, `length`, ...), if the server said so.
    pub finish_reason: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ModelInfo {
    pub id: String,
    pub owned_by: Option<String>,
}

/// Result of a "Test connection" button.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ConnectionInfo {
    pub ok: bool,
    /// Chat: the model works or is listed. Voice: the chosen voice exists.
    pub model_found: bool,
    pub latency_ms: u64,
    /// One plain sentence to show the user.
    pub note: String,
}

// ---------------------------------------------------------------------------
// Team features
// ---------------------------------------------------------------------------

/// One line of a chat or of a meeting transcript.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct ChatLine {
    pub sender: String,
    /// Any readable time, for example `2026-12-07 10:02`.
    pub time: String,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SummaryOptions {
    pub max_points: u8,
    /// Language to write in. `None` means the language of the chat.
    pub language: Option<String>,
}

impl Default for SummaryOptions {
    fn default() -> Self {
        SummaryOptions {
            max_points: 5,
            language: None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Translation {
    pub text: String,
    /// Language of the original text, as the model named it.
    pub detected_language: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct TaskDraft {
    pub title: String,
    pub assignee: Option<String>,
    /// ISO date (`YYYY-MM-DD`, maybe with a time) when the text gives one.
    pub due: Option<String>,
    /// The words in the chat that this task comes from.
    pub source_quote: Option<String>,
}

/// One piece of context for "Ask AI".
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct ContextDoc {
    pub title: String,
    /// `chat`, `doc`, `task`, `mail` or `event`.
    pub kind: String,
    pub text: String,
}

/// How much text may go into one prompt, counted in characters.
///
/// The default is small enough for local models with a 4k token window.
/// Raise it for big cloud models with [`crate::AiClient::with_budget`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ContextBudget {
    /// Most characters of context or transcript in one prompt.
    pub max_chars: u32,
    /// Most characters taken from one context document.
    pub max_doc_chars: u32,
    /// Most characters of earlier conversation kept for "Ask AI".
    pub max_history_chars: u32,
}

impl Default for ContextBudget {
    fn default() -> Self {
        ContextBudget {
            max_chars: 12_000,
            max_doc_chars: 4_000,
            max_history_chars: 3_000,
        }
    }
}

/// A context document after trimming.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrimmedDoc {
    /// Position in the list the caller gave, starting at 1. The answer cites
    /// this number as `[1]`, `[2]`... It stays the same when other documents
    /// are dropped.
    pub number: u32,
    pub title: String,
    pub kind: String,
    pub text: String,
    /// True when some of the text was cut off.
    pub cut: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct MeetingNotes {
    pub summary: String,
    pub decisions: Vec<String>,
    pub action_items: Vec<TaskDraft>,
}

// ---------------------------------------------------------------------------
// Voice
// ---------------------------------------------------------------------------

/// Settings for ElevenLabs.
#[derive(Clone, PartialEq, Eq, Default)]
pub struct VoiceConfig {
    pub api_key: String,
    /// Default `https://api.elevenlabs.io`.
    pub base_url: Option<String>,
    pub voice_id: Option<String>,
    pub tts_model: Option<String>,
    pub stt_model: Option<String>,
}

impl fmt::Debug for VoiceConfig {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("VoiceConfig")
            .field("api_key", &"***")
            .field("base_url", &self.base_url)
            .field("voice_id", &self.voice_id)
            .field("tts_model", &self.tts_model)
            .field("stt_model", &self.stt_model)
            .finish()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VoiceInfo {
    pub id: String,
    pub name: String,
    pub category: Option<String>,
    pub preview_url: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Transcript {
    pub text: String,
    /// Language code the service detected, for example `en`.
    pub language: Option<String>,
    pub words: Vec<Word>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Word {
    pub text: String,
    pub start_ms: u64,
    pub end_ms: u64,
    /// Speaker label such as `speaker_0`, when the service can tell.
    pub speaker: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SpeechFile {
    pub path: String,
    pub mime: String,
    pub bytes: u64,
}

/// Settings for live speech-to-text.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SttRealtimeOptions {
    /// Sample rate of the raw 16-bit mono PCM you send:
    /// 8000, 16000, 22050, 24000, 44100 or 48000.
    pub sample_rate: u32,
    /// Language code such as `en`. `None` lets the service detect it.
    pub language: Option<String>,
    /// True: the service ends a segment by itself when the speaker pauses.
    /// False: you call `commit()` to end a segment.
    pub auto_commit: bool,
    /// True: also get word timings for each finished segment.
    pub word_times: bool,
}

impl Default for SttRealtimeOptions {
    fn default() -> Self {
        SttRealtimeOptions {
            sample_rate: 16_000,
            language: None,
            auto_commit: true,
            word_times: false,
        }
    }
}

/// What live speech-to-text sends back.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SttRealtimeEvent {
    /// The session is ready.
    Started { session_id: String },
    /// Text so far for the current segment. It may still change.
    Partial { text: String },
    /// Final text of one segment.
    Final { text: String },
    /// Final text of one segment again, with word timings. Only sent when
    /// `word_times` is on; it comes after the matching `Final`.
    FinalWords {
        text: String,
        language: Option<String>,
        words: Vec<Word>,
    },
}

/// Steps of one spoken question and answer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum VoiceTurnEvent {
    /// What the person said.
    Heard { text: String },
    /// A new piece of the written answer.
    AnswerDelta { text: String },
    /// Speech for the next finished sentence (one complete MP3 each), in order.
    Audio { bytes: Vec<u8> },
    /// The turn is over. `answer` is the full written answer.
    Done { answer: String },
}
