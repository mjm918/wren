//! Voice mode: "talk instead of typing".
//!
//! One turn is: hear the question (speech-to-text), write the answer (chat,
//! streamed), and speak it sentence by sentence (text-to-speech) so the voice
//! can start before the written answer is finished.

use std::collections::VecDeque;

use futures::stream::FuturesOrdered;
use futures::StreamExt;

use crate::client::AiClient;
use crate::context::newest_history;
use crate::error::Result;
use crate::features::{grounded_messages, hide_thinking};
use crate::prompts;
use crate::sentences::{speakable, SentenceSplitter};
use crate::types::{ChatChunk, ChatMessage, ContextDoc, VoiceTurnEvent};
use crate::voice::VoiceClient;
use crate::AiStream;

/// How many sentences may be turned into speech at the same time. Small on
/// purpose: voice plans allow only a few requests at once.
const MAX_PARALLEL_SPEECH: usize = 2;

/// Runs one spoken question and answer.
///
/// Events come in this order:
/// 1. `Heard` once, with what the person said.
/// 2. `AnswerDelta` for each new piece of the written answer, mixed with
///    `Audio` for each finished sentence. Audio always comes in sentence
///    order; each `Audio` is one complete MP3.
/// 3. `Done` once, with the full written answer.
///
/// If nothing was said, you get `Heard` with empty text and then `Done`.
///
/// Errors: a failure to hear or to answer ends the turn with one `Err`. A
/// failure to speak gives one `Err` item, and then the turn goes on without
/// audio, so the written answer is never lost.
///
/// When `context` is given, the answer uses only that context (see
/// [`AiClient::answer_about`]). Dropping the stream stops everything.
pub fn voice_turn(
    ai: &AiClient,
    voice: &VoiceClient,
    audio_path: &str,
    history: Vec<ChatMessage>,
    context: Vec<ContextDoc>,
) -> AiStream<VoiceTurnEvent> {
    let ai = ai.clone();
    let voice = voice.clone();
    let audio_path = audio_path.to_string();
    Box::pin(async_stream::stream! {
        // 1. Hear.
        let heard = match voice.speech_to_text(&audio_path, None).await {
            Ok(transcript) => transcript.text.trim().to_string(),
            Err(error) => {
                yield Err(error);
                return;
            }
        };
        yield Ok(VoiceTurnEvent::Heard { text: heard.clone() });
        if heard.is_empty() {
            yield Ok(VoiceTurnEvent::Done { answer: String::new() });
            return;
        }

        // 2. Answer.
        let budget = ai.budget();
        let has_sources = context.iter().any(|doc| !doc.text.trim().is_empty());
        let messages = if has_sources {
            grounded_messages(&prompts::voice_system(true), &heard, context, history, budget)
        } else {
            let mut messages = vec![ChatMessage::system(&prompts::voice_system(false))];
            messages.extend(newest_history(history, budget.max_history_chars as usize));
            messages.push(ChatMessage::user(&heard));
            messages
        };
        // Thinking that a model prints must not be read out loud.
        let mut answer_stream = hide_thinking(ai.chat_stream(messages));

        // 3. Speak while the answer is still being written.
        let mut splitter = SentenceSplitter::new();
        let mut answer = String::new();
        let mut waiting: VecDeque<String> = VecDeque::new();
        let mut speaking = FuturesOrdered::new();
        let mut answer_done = false;
        let mut voice_ok = true;

        loop {
            while voice_ok && speaking.len() < MAX_PARALLEL_SPEECH {
                let Some(sentence) = waiting.pop_front() else { break };
                let voice = voice.clone();
                speaking.push_back(async move { voice.speech_bytes(&sentence).await });
            }
            if answer_done && speaking.is_empty() {
                break;
            }

            let step = tokio::select! {
                chunk = answer_stream.next(), if !answer_done => Step::Text(chunk),
                audio = speaking.next(), if !speaking.is_empty() => Step::Audio(audio),
            };
            match step {
                Step::Text(Some(Ok(chunk))) => {
                    if !chunk.delta.is_empty() {
                        answer.push_str(&chunk.delta);
                        if voice_ok {
                            waiting.extend(
                                splitter.push(&chunk.delta).iter().filter_map(|s| speakable(s)),
                            );
                        }
                        yield Ok(VoiceTurnEvent::AnswerDelta { text: chunk.delta });
                    }
                    if chunk.done {
                        answer_done = true;
                    }
                }
                Step::Text(Some(Err(error))) => {
                    yield Err(error);
                    return;
                }
                Step::Text(None) => answer_done = true,
                Step::Audio(Some(Ok(bytes))) => {
                    if !bytes.is_empty() {
                        yield Ok(VoiceTurnEvent::Audio { bytes });
                    }
                }
                Step::Audio(Some(Err(error))) => {
                    // Keep the written answer going, just without a voice.
                    voice_ok = false;
                    waiting.clear();
                    speaking = FuturesOrdered::new();
                    yield Err(error);
                }
                Step::Audio(None) => {}
            }
            if answer_done && voice_ok {
                // The last sentence has no "next sentence" to push it out.
                waiting.extend(splitter.finish().as_deref().and_then(speakable));
            }
        }
        yield Ok(VoiceTurnEvent::Done { answer });
    })
}

enum Step {
    Text(Option<Result<ChatChunk>>),
    Audio(Option<Result<Vec<u8>>>),
}
