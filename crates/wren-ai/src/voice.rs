//! The voice client: ElevenLabs speech-to-text, text-to-speech and voices.
//!
//! This is a thin client over the documented HTTP API:
//!
//! * `GET  /v2/voices`                                list voices
//! * `POST /v1/speech-to-text`                        Scribe, multipart upload
//! * `POST /v1/text-to-speech/{voice_id}`             speech as one file
//! * `POST /v1/text-to-speech/{voice_id}/stream`      speech as it is made
//!
//! Every call sends the key in the `xi-api-key` header. The live (WebSocket)
//! calls are in the `realtime` module.

use std::fmt;
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

use futures::StreamExt;
use http::header::{HeaderValue, ACCEPT, CONTENT_TYPE};
use reqwest::multipart::{Form, Part};
use reqwest::{Method, RequestBuilder, Response};
use serde::Deserialize;
use serde_json::json;
use tokio::io::AsyncWriteExt;
use url::Url;

use crate::destination::describe_url;
use crate::error::{
    file_error, from_reqwest, from_status, invalid_config, invalid_input, scrub, AiError, Result,
    Service,
};
use crate::types::{ConnectionInfo, SpeechFile, Transcript, VoiceConfig, VoiceInfo, Word};
use crate::AiStream;

/// The ElevenLabs API address used when the config gives none.
pub const DEFAULT_VOICE_BASE_URL: &str = "https://api.elevenlabs.io";
/// "George", the ready-made voice used in the ElevenLabs API examples.
pub const DEFAULT_VOICE_ID: &str = "JBFqnCBsd6RMkjVDRZzb";
/// Fast, low-cost speech model made for live use.
pub const DEFAULT_TTS_MODEL: &str = "eleven_flash_v2_5";
/// Scribe model for recorded audio.
pub const DEFAULT_STT_MODEL: &str = "scribe_v2";
/// Scribe model for live audio.
pub const DEFAULT_STT_REALTIME_MODEL: &str = "scribe_v2_realtime";
/// MP3, 44.1 kHz, 128 kbps: the API default and playable everywhere.
pub(crate) const OUTPUT_FORMAT: &str = "mp3_44100_128";
pub(crate) const KEY_HEADER: &str = "xi-api-key";

const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
const READ_TIMEOUT: Duration = Duration::from_secs(300);
const VOICES_PAGE_SIZE: u32 = 100;
const MAX_VOICE_PAGES: usize = 20;

/// A client for ElevenLabs. Cheap to clone.
#[derive(Clone)]
pub struct VoiceClient {
    pub(crate) inner: Arc<VoiceInner>,
}

pub(crate) struct VoiceInner {
    http: reqwest::Client,
    pub(crate) base: Url,
    pub(crate) key_header: HeaderValue,
    pub(crate) voice_id: String,
    pub(crate) tts_model: String,
    pub(crate) stt_model: String,
    pub(crate) secrets: Vec<String>,
    /// TLS setup for WebSockets, made on first use.
    pub(crate) tls: OnceLock<std::result::Result<Arc<rustls::ClientConfig>, String>>,
}

impl fmt::Debug for VoiceClient {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("VoiceClient")
            .field("host", &describe_url(self.inner.base.as_str()).host)
            .field("voice_id", &self.inner.voice_id)
            .field("tts_model", &self.inner.tts_model)
            .field("stt_model", &self.inner.stt_model)
            .finish()
    }
}

impl VoiceClient {
    /// Makes a client. Nothing is sent yet.
    pub fn new(config: VoiceConfig) -> Result<VoiceClient> {
        let key = config.api_key.trim().to_string();
        if key.is_empty() {
            return Err(invalid_config("the voice key is empty."));
        }
        let mut key_header = HeaderValue::from_str(&key)
            .map_err(|_| invalid_config("the voice key has characters that cannot be sent."))?;
        key_header.set_sensitive(true);

        let raw = pick(config.base_url, DEFAULT_VOICE_BASE_URL);
        let mut base = Url::parse(&raw).map_err(|_| {
            invalid_config(
                "the voice address is not a web address (it should start with https://).",
            )
        })?;
        if !matches!(base.scheme(), "http" | "https") || base.host_str().is_none() {
            return Err(invalid_config(
                "the voice address must start with http:// or https://.",
            ));
        }
        base.set_query(None);
        base.set_fragment(None);

        let http = reqwest::Client::builder()
            .user_agent(concat!("wren-ai/", env!("CARGO_PKG_VERSION")))
            .connect_timeout(CONNECT_TIMEOUT)
            .read_timeout(READ_TIMEOUT)
            .build()
            .map_err(|e| invalid_config(&format!("could not start the network client ({e}).")))?;

        Ok(VoiceClient {
            inner: Arc::new(VoiceInner {
                http,
                base,
                key_header,
                voice_id: pick(config.voice_id, DEFAULT_VOICE_ID),
                tts_model: pick(config.tts_model, DEFAULT_TTS_MODEL),
                stt_model: pick(config.stt_model, DEFAULT_STT_MODEL),
                secrets: vec![key],
                tls: OnceLock::new(),
            }),
        })
    }

    /// Lists the voices this account can use.
    pub async fn list_voices(&self) -> Result<Vec<VoiceInfo>> {
        let mut voices = Vec::new();
        let mut page_token: Option<String> = None;
        for _ in 0..MAX_VOICE_PAGES {
            let mut url = self.url(&["v2", "voices"]);
            url.query_pairs_mut()
                .append_pair("page_size", &VOICES_PAGE_SIZE.to_string());
            if let Some(token) = &page_token {
                url.query_pairs_mut().append_pair("next_page_token", token);
            }
            let page: VoicesPage = self.get_json(url).await?;
            voices.extend(page.voices.into_iter().filter_map(RawVoice::into_info));
            page_token = page.next_page_token.filter(|t| !t.is_empty());
            if !page.has_more || page_token.is_none() {
                break;
            }
        }
        Ok(voices)
    }

    /// Turns a recorded audio or video file into text (Scribe).
    ///
    /// Speaker labels and word times are on. `language` is a code such as
    /// `en`; `None` lets the service detect it.
    pub async fn speech_to_text(
        &self,
        audio_path: &str,
        language: Option<String>,
    ) -> Result<Transcript> {
        // The file is streamed from disk, not loaded into memory.
        let part = Part::file(audio_path)
            .await
            .map_err(|e| file_error(audio_path, &e))?;
        self.transcribe(part, language).await
    }

    /// Like [`speech_to_text`](Self::speech_to_text), for audio that is
    /// already in memory. `file_name` should have the right ending
    /// (`.wav`, `.mp3`, `.m4a`, `.webm`...).
    pub async fn speech_to_text_bytes(
        &self,
        bytes: Vec<u8>,
        file_name: &str,
        language: Option<String>,
    ) -> Result<Transcript> {
        if bytes.is_empty() {
            return Err(invalid_input("There is no audio to turn into text."));
        }
        let name = if file_name.trim().is_empty() {
            "audio"
        } else {
            file_name.trim()
        };
        let mime = mime_guess::from_path(name).first_or_octet_stream();
        let part = Part::bytes(bytes)
            .file_name(name.to_string())
            .mime_str(mime.as_ref())
            .map_err(|e| invalid_input(&format!("The audio file name is not usable ({e}).")))?;
        self.transcribe(part, language).await
    }

    /// Speaks a text and saves the audio (MP3) to `out_path`.
    pub async fn text_to_speech(&self, text: &str, out_path: &str) -> Result<SpeechFile> {
        let response = self.speech_request(text, false).await?;
        let mime = response
            .headers()
            .get(CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .map(|v| v.split(';').next().unwrap_or(v).trim().to_string())
            .filter(|v| v.starts_with("audio/"))
            .unwrap_or_else(|| "audio/mpeg".to_string());

        let mut file = tokio::fs::File::create(out_path)
            .await
            .map_err(|e| file_error(out_path, &e))?;
        let mut body = response.bytes_stream();
        let mut written: u64 = 0;
        let outcome: Result<()> = async {
            while let Some(chunk) = body.next().await {
                let chunk =
                    chunk.map_err(|e| from_reqwest(Service::Voice, e, &self.inner.secrets))?;
                file.write_all(&chunk)
                    .await
                    .map_err(|e| file_error(out_path, &e))?;
                written += chunk.len() as u64;
            }
            file.flush().await.map_err(|e| file_error(out_path, &e))?;
            Ok(())
        }
        .await;
        drop(file);
        if let Err(error) = outcome {
            // Do not leave half an audio file behind.
            let _ = tokio::fs::remove_file(out_path).await;
            return Err(error);
        }
        if written == 0 {
            let _ = tokio::fs::remove_file(out_path).await;
            return Err(AiError::BadResponse {
                service: Service::Voice,
                detail: "the audio was empty".to_string(),
            });
        }
        Ok(SpeechFile {
            path: out_path.to_string(),
            mime,
            bytes: written,
        })
    }

    /// Speaks a text and gives the audio (MP3) in pieces as they arrive, so
    /// playback can start early. Dropping the stream stops the request.
    pub fn text_to_speech_stream(&self, text: &str) -> AiStream<Vec<u8>> {
        let client = self.clone();
        let text = text.to_string();
        Box::pin(async_stream::stream! {
            let response = match client.speech_request(&text, true).await {
                Ok(response) => response,
                Err(error) => {
                    yield Err(error);
                    return;
                }
            };
            let mut body = response.bytes_stream();
            while let Some(chunk) = body.next().await {
                match chunk {
                    Ok(chunk) if chunk.is_empty() => {}
                    Ok(chunk) => yield Ok(chunk.to_vec()),
                    Err(error) => {
                        yield Err(from_reqwest(Service::Voice, error, &client.inner.secrets));
                        return;
                    }
                }
            }
        })
    }

    /// Checks the key and the chosen voice for the settings screen.
    ///
    /// Server and network problems do not come back as `Err`: they are
    /// reported with `ok: false` and a plain `note`. `model_found` says
    /// whether the chosen voice exists.
    pub async fn test_connection(&self) -> Result<ConnectionInfo> {
        let mut url = self.url(&["v2", "voices"]);
        url.query_pairs_mut()
            .append_pair("page_size", "1")
            .append_pair("voice_ids", &self.inner.voice_id);
        let started = Instant::now();
        let outcome: Result<VoicesPage> = self.get_json(url).await;
        let latency_ms = started.elapsed().as_millis() as u64;
        Ok(match outcome {
            Ok(page) => {
                let found = page
                    .voices
                    .iter()
                    .any(|v| v.voice_id.as_deref() == Some(self.inner.voice_id.as_str()));
                ConnectionInfo {
                    ok: true,
                    model_found: found,
                    latency_ms,
                    note: if found {
                        "Connected. The voice is ready.".to_string()
                    } else {
                        "Connected, but this account does not have the chosen voice.".to_string()
                    },
                }
            }
            // The service knew the key and only refused to list voices.
            Err(AiError::NotAllowed { .. }) => ConnectionInfo {
                ok: true,
                model_found: false,
                latency_ms,
                note: "The key works, but it is not allowed to list voices, so the voice could not be checked.".to_string(),
            },
            Err(error) => ConnectionInfo {
                ok: false,
                model_found: false,
                latency_ms,
                note: error.to_string(),
            },
        })
    }

    /// Speech for one text, all in memory. Used by voice mode.
    pub(crate) async fn speech_bytes(&self, text: &str) -> Result<Vec<u8>> {
        let response = self.speech_request(text, false).await?;
        let bytes = response
            .bytes()
            .await
            .map_err(|e| from_reqwest(Service::Voice, e, &self.inner.secrets))?;
        Ok(bytes.to_vec())
    }

    // -----------------------------------------------------------------------
    // Internals
    // -----------------------------------------------------------------------

    async fn speech_request(&self, text: &str, streaming: bool) -> Result<Response> {
        if text.trim().is_empty() {
            return Err(invalid_input("There is no text to speak."));
        }
        let mut segments = vec!["v1", "text-to-speech", self.inner.voice_id.as_str()];
        if streaming {
            segments.push("stream");
        }
        let mut url = self.url(&segments);
        url.query_pairs_mut()
            .append_pair("output_format", OUTPUT_FORMAT);
        let body = json!({
            "text": text,
            "model_id": self.inner.tts_model,
        });
        self.send(
            self.request(Method::POST, url)
                .header(ACCEPT, "audio/mpeg")
                .json(&body),
        )
        .await
    }

    async fn transcribe(&self, file: Part, language: Option<String>) -> Result<Transcript> {
        let mut form = Form::new()
            .text("model_id", self.inner.stt_model.clone())
            .text("diarize", "true")
            .text("timestamps_granularity", "word")
            .text("tag_audio_events", "false");
        if let Some(language) = language
            .map(|l| l.trim().to_string())
            .filter(|l| !l.is_empty())
        {
            form = form.text("language_code", language);
        }
        let form = form.part("file", file);
        let url = self.url(&["v1", "speech-to-text"]);
        let response = self
            .send(self.request(Method::POST, url).multipart(form))
            .await?;
        let raw: RawTranscript = self.read_json(response).await?;
        Ok(raw.into_transcript())
    }

    /// The API address plus path segments. Segments are escaped, so a voice
    /// id can never change the path.
    pub(crate) fn url(&self, segments: &[&str]) -> Url {
        let mut url = self.inner.base.clone();
        if let Ok(mut path) = url.path_segments_mut() {
            path.pop_if_empty().extend(segments);
        }
        url
    }

    fn request(&self, method: Method, url: Url) -> RequestBuilder {
        self.inner
            .http
            .request(method, url)
            .header(KEY_HEADER, self.inner.key_header.clone())
    }

    async fn send(&self, request: RequestBuilder) -> Result<Response> {
        let secrets = &self.inner.secrets;
        let response = request
            .send()
            .await
            .map_err(|e| from_reqwest(Service::Voice, e, secrets))?;
        let status = response.status();
        if !status.is_success() {
            let body = response.text().await.unwrap_or_default();
            return Err(from_status(Service::Voice, status.as_u16(), &body, secrets));
        }
        Ok(response)
    }

    async fn get_json<T: for<'de> Deserialize<'de>>(&self, url: Url) -> Result<T> {
        let response = self.send(self.request(Method::GET, url)).await?;
        self.read_json(response).await
    }

    async fn read_json<T: for<'de> Deserialize<'de>>(&self, response: Response) -> Result<T> {
        let secrets = &self.inner.secrets;
        let bytes = response
            .bytes()
            .await
            .map_err(|e| from_reqwest(Service::Voice, e, secrets))?;
        serde_json::from_slice(&bytes).map_err(|e| AiError::BadResponse {
            service: Service::Voice,
            detail: scrub(
                &format!("{e}; body: {}", String::from_utf8_lossy(&bytes)),
                secrets,
            ),
        })
    }
}

fn pick(value: Option<String>, default: &str) -> String {
    value
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| default.to_string())
}

// ---------------------------------------------------------------------------
// Wire shapes (private). Every field is optional so a new or missing field
// on the service side never breaks parsing.
// ---------------------------------------------------------------------------

#[derive(Deserialize, Default)]
struct VoicesPage {
    #[serde(default)]
    voices: Vec<RawVoice>,
    #[serde(default)]
    has_more: bool,
    #[serde(default)]
    next_page_token: Option<String>,
}

#[derive(Deserialize)]
struct RawVoice {
    #[serde(default)]
    voice_id: Option<String>,
    #[serde(default)]
    name: Option<String>,
    #[serde(default)]
    category: Option<String>,
    #[serde(default)]
    preview_url: Option<String>,
}

impl RawVoice {
    fn into_info(self) -> Option<VoiceInfo> {
        let id = self.voice_id.filter(|id| !id.is_empty())?;
        Some(VoiceInfo {
            name: self
                .name
                .filter(|n| !n.is_empty())
                .unwrap_or_else(|| id.clone()),
            id,
            category: self.category.filter(|c| !c.is_empty()),
            preview_url: self.preview_url.filter(|u| !u.is_empty()),
        })
    }
}

#[derive(Deserialize, Default)]
struct RawTranscript {
    #[serde(default)]
    text: Option<String>,
    #[serde(default)]
    language_code: Option<String>,
    #[serde(default)]
    words: Option<Vec<RawWord>>,
    /// Only for multi-channel audio: one transcript per channel.
    #[serde(default)]
    transcripts: Option<Vec<RawTranscript>>,
}

#[derive(Deserialize, Default)]
pub(crate) struct RawWord {
    #[serde(default)]
    pub(crate) text: Option<String>,
    #[serde(default)]
    pub(crate) start: Option<f64>,
    #[serde(default)]
    pub(crate) end: Option<f64>,
    #[serde(default, rename = "type")]
    pub(crate) kind: Option<String>,
    #[serde(default)]
    pub(crate) speaker_id: Option<String>,
}

impl RawTranscript {
    fn into_transcript(self) -> Transcript {
        if let (None, Some(channels)) = (&self.text, self.transcripts) {
            // Join the channels into one transcript, words sorted by time.
            let mut joined = Transcript::default();
            let mut texts = Vec::new();
            for channel in channels {
                let part = channel.into_transcript();
                if !part.text.is_empty() {
                    texts.push(part.text);
                }
                joined.language = joined.language.or(part.language);
                joined.words.extend(part.words);
            }
            joined.text = texts.join("\n");
            joined.words.sort_by_key(|w| w.start_ms);
            return joined;
        }
        Transcript {
            text: self.text.unwrap_or_default().trim().to_string(),
            language: self.language_code.filter(|l| !l.is_empty()),
            words: words_from(self.words.unwrap_or_default()),
        }
    }
}

/// Real words only: the "spacing" entries between words are dropped.
pub(crate) fn words_from(raw: Vec<RawWord>) -> Vec<Word> {
    raw.into_iter()
        .filter(|w| w.kind.as_deref() != Some("spacing"))
        .filter_map(|w| {
            let text = w.text.filter(|t| !t.trim().is_empty())?;
            let start_ms = seconds_to_ms(w.start);
            Some(Word {
                text,
                start_ms,
                end_ms: seconds_to_ms(w.end).max(start_ms),
                speaker: w.speaker_id.filter(|s| !s.is_empty()),
            })
        })
        .collect()
}

fn seconds_to_ms(seconds: Option<f64>) -> u64 {
    match seconds {
        Some(s) if s.is_finite() && s > 0.0 => (s * 1000.0).round() as u64,
        _ => 0,
    }
}
