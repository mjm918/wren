//! AI and voice for the Flutter app. A thin layer over `wren-ai`.
//!
//! Every call gets the settings it needs (address, key, model). Keys are kept
//! by the app's vault on the Dart side and are never stored here.

use flutter_rust_bridge::for_generated::anyhow::anyhow;
use flutter_rust_bridge::frb;
use futures::StreamExt;
use wren_ai::{
    AiClient, AiConfig, AiError, AiStream, ChatChunk, ChatLine, ChatMessage, ContextDoc, SummaryOptions, VoiceClient,
    VoiceConfig,
};

use super::core::Failure;
use crate::frb_generated::StreamSink;

type Res<T> = Result<T, Failure>;

impl From<AiError> for Failure {
    fn from(e: AiError) -> Self {
        let debug = format!("{e:?}");
        let kind = debug.split(|c: char| !c.is_alphanumeric()).next().unwrap_or("Other").to_owned();
        Failure { kind, message: e.to_string() }
    }
}

/// Which AI to talk to: any OpenAI-style address, a key (not needed for a
/// model on this computer) and a model name.
pub struct AiSettings {
    pub base_url: String,
    pub api_key: Option<String>,
    pub model: String,
}

pub struct VoiceSettings {
    pub api_key: String,
    pub voice_id: Option<String>,
}

/// One chat message, in plain words.
pub struct Line {
    pub sender: String,
    pub time: String,
    pub text: String,
}

/// One earlier turn of a talk with the AI.
pub struct Turn {
    pub mine: bool,
    pub text: String,
}

pub struct AiModel {
    pub id: String,
}

pub struct AiCheck {
    pub ok: bool,
    pub model_found: bool,
    pub latency_ms: u64,
    pub note: String,
}

pub struct TaskIdea {
    pub title: String,
    pub assignee: Option<String>,
    pub due: Option<String>,
}

pub struct Notes {
    pub summary: String,
    pub decisions: Vec<String>,
    pub action_items: Vec<TaskIdea>,
}

pub struct Translated {
    pub text: String,
    pub from_language: Option<String>,
}

pub struct Heard {
    pub text: String,
    pub language: Option<String>,
}

pub struct VoiceChoice {
    pub id: String,
    pub name: String,
}

/// Where the data would go, to tell the person before anything is sent.
pub struct AiPlace {
    pub is_local: bool,
    pub host: String,
}

fn config(s: AiSettings) -> AiConfig {
    AiConfig { base_url: s.base_url, api_key: s.api_key.filter(|k| !k.trim().is_empty()), model: s.model, ..AiConfig::default() }
}

fn client(s: AiSettings) -> Res<AiClient> {
    Ok(AiClient::new(config(s))?)
}

fn voice(s: VoiceSettings) -> Res<VoiceClient> {
    Ok(VoiceClient::new(VoiceConfig { api_key: s.api_key, voice_id: s.voice_id, ..VoiceConfig::default() })?)
}

fn lines(v: Vec<Line>) -> Vec<ChatLine> {
    v.into_iter().map(|l| ChatLine { sender: l.sender, time: l.time, text: l.text }).collect()
}

fn history(v: Vec<Turn>) -> Vec<ChatMessage> {
    v.into_iter().map(|t| if t.mine { ChatMessage::user(&t.text) } else { ChatMessage::assistant(&t.text) }).collect()
}

fn transcript(v: &[Line]) -> String {
    v.iter().map(|l| if l.time.is_empty() { format!("{}: {}", l.sender, l.text) } else { format!("[{}] {}: {}", l.time, l.sender, l.text) }).collect::<Vec<_>>().join("\n")
}

/// Sends the text pieces of an answer to Dart. A problem ends the stream
/// with an error whose message can be shown as it is.
fn pump_text(mut stream: AiStream<ChatChunk>, sink: StreamSink<String>) {
    flutter_rust_bridge::spawn(async move {
        while let Some(item) = stream.next().await {
            match item {
                Ok(chunk) => {
                    if !chunk.delta.is_empty() && sink.add(chunk.delta).is_err() {
                        break;
                    }
                    if chunk.done {
                        break;
                    }
                }
                Err(e) => {
                    let _ = sink.add_error(anyhow!(e.to_string()));
                    break;
                }
            }
        }
    });
}

#[flutter_rust_bridge::frb(sync)]
pub fn ai_place(settings: AiSettings) -> AiPlace {
    let d = wren_ai::describe_destination(&config(settings));
    AiPlace { is_local: d.is_local, host: d.host }
}

pub async fn ai_models(base_url: String, api_key: Option<String>) -> Res<Vec<AiModel>> {
    let c = client(AiSettings { base_url, api_key, model: String::new() })?;
    Ok(c.list_models().await?.into_iter().map(|m| AiModel { id: m.id }).collect())
}

pub async fn ai_check(settings: AiSettings) -> Res<AiCheck> {
    let i = client(settings)?.test_connection().await?;
    Ok(AiCheck { ok: i.ok, model_found: i.model_found, latency_ms: i.latency_ms, note: i.note })
}

/// One text that search found for a question. The AI reads it and names it
/// in its answer by `number`, like `[2]`.
pub struct AskSource {
    /// 1 or more. The number the answer uses for this text.
    pub number: u32,
    pub title: String,
    /// `chat` or `doc`.
    pub kind: String,
    pub text: String,
}

/// The most sources one question takes.
const MAX_SOURCES: usize = 64;

/// The texts the AI reads, in the order that makes its `[n]` mean the
/// source with that `number`: the AI counts the texts from 1, so source
/// `n` goes to place `n`. A number nobody has gets an empty text, which is
/// not sent but still counted. What the app sent along itself (`own`, the
/// open chat) comes after the sources.
fn context_with_sources(sources: Vec<AskSource>, own: Option<ContextDoc>) -> Vec<ContextDoc> {
    let mut context: Vec<ContextDoc> = Vec::new();
    for source in sources {
        let place = source.number as usize;
        if place == 0 || place > MAX_SOURCES {
            continue;
        }
        if context.len() < place {
            context.resize(place, ContextDoc::default());
        }
        // The first one with a number keeps it.
        if context[place - 1].text.is_empty() {
            context[place - 1] = ContextDoc { title: source.title, kind: source.kind, text: source.text };
        }
    }
    context.extend(own);
    context
}

/// Answers a question about a chat (or a doc, a task...). `about` names it.
///
/// With `sources` (what search found for the question) the AI answers from
/// those texts and names each one it used by its number, like `[2]`.
/// Without them nothing changes: it answers from the lines and the text.
pub async fn ai_ask(
    settings: AiSettings,
    question: String,
    about: String,
    kind: String,
    context_lines: Vec<Line>,
    context_text: Option<String>,
    past: Vec<Turn>,
    sources: Vec<AskSource>,
    sink: StreamSink<String>,
) -> Res<()> {
    let c = client(settings)?;
    let mut text = transcript(&context_lines);
    if let Some(extra) = context_text.filter(|t| !t.trim().is_empty()) {
        if !text.is_empty() {
            text.push_str("\n\n");
        }
        text.push_str(&extra);
    }
    let own = if text.trim().is_empty() { None } else { Some(ContextDoc { title: about, kind, text }) };
    let context = if sources.is_empty() { own.into_iter().collect() } else { context_with_sources(sources, own) };
    pump_text(c.answer_about(&question, context, history(past)), sink);
    Ok(())
}

/// "Catch up": a few short points about the new messages.
pub async fn ai_catch_up(settings: AiSettings, new_lines: Vec<Line>, max_points: u8, sink: StreamSink<String>) -> Res<()> {
    let c = client(settings)?;
    pump_text(c.summarize(lines(new_lines), SummaryOptions { max_points, language: None }), sink);
    Ok(())
}

pub async fn ai_smart_replies(settings: AiSettings, recent: Vec<Line>, me: String, count: u8) -> Res<Vec<String>> {
    Ok(client(settings)?.smart_replies(lines(recent), &me, count).await?)
}

pub async fn ai_translate(settings: AiSettings, text: String, to_language: String) -> Res<Translated> {
    let t = client(settings)?.translate(&text, &to_language).await?;
    Ok(Translated { text: t.text, from_language: t.detected_language })
}

pub async fn ai_find_tasks(settings: AiSettings, from: Vec<Line>) -> Res<Vec<TaskIdea>> {
    let tasks = client(settings)?.extract_tasks(lines(from)).await?;
    Ok(tasks.into_iter().map(|t| TaskIdea { title: t.title, assignee: t.assignee, due: t.due }).collect())
}

/// Writes new text, or rewrites `draft` the way `instruction` says.
pub async fn ai_write(settings: AiSettings, instruction: String, draft: Option<String>, tone: Option<String>, sink: StreamSink<String>) -> Res<()> {
    let c = client(settings)?;
    pump_text(c.compose(&instruction, draft, tone), sink);
    Ok(())
}

pub async fn ai_meeting_notes(settings: AiSettings, said: Vec<Line>) -> Res<Notes> {
    let n = client(settings)?.meeting_notes(lines(said)).await?;
    Ok(Notes {
        summary: n.summary,
        decisions: n.decisions,
        action_items: n.action_items.into_iter().map(|t| TaskIdea { title: t.title, assignee: t.assignee, due: t.due }).collect(),
    })
}

// ---------------------------------------------------------------- voice (ElevenLabs)

pub async fn voice_check(settings: VoiceSettings) -> Res<AiCheck> {
    let i = voice(settings)?.test_connection().await?;
    Ok(AiCheck { ok: i.ok, model_found: i.model_found, latency_ms: i.latency_ms, note: i.note })
}

pub async fn voice_list(settings: VoiceSettings) -> Res<Vec<VoiceChoice>> {
    Ok(voice(settings)?.list_voices().await?.into_iter().map(|v| VoiceChoice { id: v.id, name: v.name }).collect())
}

/// Turns a recorded file into text.
pub async fn voice_hear(settings: VoiceSettings, audio_path: String, language: Option<String>) -> Res<Heard> {
    let t = voice(settings)?.speech_to_text(&audio_path, language).await?;
    Ok(Heard { text: t.text, language: t.language })
}

/// Reads text out into an audio file at `out_path`. Returns the path.
pub async fn voice_speak(settings: VoiceSettings, text: String, out_path: String) -> Res<String> {
    Ok(voice(settings)?.text_to_speech(&text, &out_path).await?.path)
}

// ---------------------------------------------------------------- live captions

/// What live listening gives back: the line so far, or the finished line.
pub struct LiveHeard {
    pub text: String,
    pub done: bool,
}

/// Listens to one person as they talk. Drop it, or call `close`, to stop.
#[frb(opaque)]
pub struct LiveEars {
    session: wren_ai::SttRealtime,
}

impl LiveEars {
    /// Opens the connection. The sound is 16 kHz, one channel, 16 bit.
    pub async fn open(settings: VoiceSettings) -> Res<LiveEars> {
        let session = voice(settings)?.stt_realtime(wren_ai::SttRealtimeOptions::default()).await?;
        Ok(LiveEars { session })
    }

    pub async fn hear(&self, pcm: Vec<u8>) -> Res<()> {
        Ok(self.session.send_audio(pcm).await?)
    }

    /// The words, as they come. Can be taken once. Ends when the connection
    /// closes; a problem that ends it comes as an error with a plain message.
    pub async fn words(&self, sink: StreamSink<LiveHeard>) -> Res<()> {
        let mut events = self.session.events();
        while let Some(event) = events.next().await {
            let sent = match event {
                Ok(wren_ai::SttRealtimeEvent::Partial { text }) => sink.add(LiveHeard { text, done: false }),
                Ok(wren_ai::SttRealtimeEvent::Final { text }) => sink.add(LiveHeard { text, done: true }),
                Ok(_) => Ok(()),
                Err(e) => sink.add_error(anyhow!(e.to_string())),
            };
            if sent.is_err() {
                break;
            }
        }
        Ok(())
    }

    #[frb(sync)]
    pub fn close(&self) {
        self.session.close();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn source(number: u32, text: &str) -> AskSource {
        AskSource { number, title: format!("title {number}"), kind: "chat".into(), text: text.into() }
    }

    #[test]
    fn the_number_the_ai_names_is_the_number_of_the_source() {
        // In order, out of order, with a gap, with a number used twice.
        let context = context_with_sources(vec![source(2, "two"), source(1, "one"), source(4, "four"), source(2, "again")], None);
        let texts: Vec<&str> = context.iter().map(|d| d.text.as_str()).collect();
        assert_eq!(texts, ["one", "two", "", "four"]);
        // What the AI crate does with it: the place in the list is the number.
        let trimmed = wren_ai::trim_context(context, wren_ai::ContextBudget::default());
        let numbered: Vec<(u32, &str)> = trimmed.iter().map(|d| (d.number, d.text.as_str())).collect();
        assert_eq!(numbered, [(1, "one"), (2, "two"), (4, "four")]);
    }

    #[test]
    fn the_open_chat_comes_after_the_sources_and_bad_numbers_are_left_out() {
        let own = ContextDoc { title: "#general".into(), kind: "chat".into(), text: "hello".into() };
        let context = context_with_sources(vec![source(0, "zero"), source(1, "one"), source(9_999, "far")], Some(own.clone()));
        assert_eq!(context.len(), 2);
        assert_eq!(context[0].text, "one");
        assert_eq!(context[1], own);
        assert!(context_with_sources(vec![], None).is_empty());
    }
}
