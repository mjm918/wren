//! AI and voice for the Wren team app.
//!
//! * **Chat** with any OpenAI-compatible server the team picks (OpenAI,
//!   OpenRouter, Groq, a local Ollama or LM Studio, vLLM...). Address, key
//!   (optional for local servers) and model are passed in; nothing is tied to
//!   one vendor. See [`AiClient`].
//! * **Team features** built on chat: catch-up summaries, reply suggestions,
//!   translation, task finding, "Ask AI" over given context, writing help and
//!   meeting notes. They are methods on [`AiClient`].
//! * **Voice** with ElevenLabs and the team's own key: speech-to-text
//!   (Scribe), text-to-speech, voice list and live speech over WebSocket.
//!   See [`VoiceClient`].
//! * **Voice mode**: one spoken question and answer, see [`voice_turn`].
//!
//! All public data types are plain structs and enums so they can be mirrored
//! to other languages. Errors are one enum, [`AiError`], whose `Display` text
//! is written for normal people. Keys never show up in `Debug` output or in
//! errors. Everything runs on tokio, and dropping a stream stops its request.

mod client;
mod context;
mod destination;
mod error;
mod features;
mod parse;
mod prompts;
mod realtime;
mod sentences;
mod transport;
mod types;
mod voice;
mod voice_turn;

use std::pin::Pin;

use futures::Stream;

pub use client::AiClient;
pub use context::{parse_citations, trim_context};
pub use destination::describe_destination;
pub use error::{AiError, Result, Service};
pub use parse::parse_points;
pub use realtime::{SttRealtime, TtsRealtime};
pub use types::{
    AiConfig, ChatChunk, ChatLine, ChatMessage, ConnectionInfo, ContextBudget, ContextDoc,
    Destination, Header, MeetingNotes, ModelInfo, Role, SpeechFile, SttRealtimeEvent,
    SttRealtimeOptions, SummaryOptions, TaskDraft, Transcript, Translation, TrimmedDoc,
    VoiceConfig, VoiceInfo, VoiceTurnEvent, Word,
};
pub use voice::{
    VoiceClient, DEFAULT_STT_MODEL, DEFAULT_STT_REALTIME_MODEL, DEFAULT_TTS_MODEL,
    DEFAULT_VOICE_BASE_URL, DEFAULT_VOICE_ID,
};
pub use voice_turn::voice_turn;

/// A boxed stream of results. Dropping it stops the work behind it.
pub type AiStream<T> = Pin<Box<dyn Stream<Item = Result<T>> + Send + 'static>>;
