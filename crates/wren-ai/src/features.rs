//! Ready-made team features built on chat.
//!
//! Each one builds its messages from the prompts module, keeps the prompt
//! inside the client's [`ContextBudget`], and cleans the model's output.

use futures::{stream, StreamExt};

use crate::client::AiClient;
use crate::context::{line_chunks, newest_history, newest_lines, trim_context};
use crate::error::{invalid_input, Result};
use crate::parse::{
    parse_meeting_notes, parse_replies, parse_tasks, parse_translation, ThinkFilter,
};
use crate::prompts;
use crate::types::{
    ChatChunk, ChatLine, ChatMessage, ContextBudget, ContextDoc, MeetingNotes, SummaryOptions,
    TaskDraft, Translation,
};
use crate::AiStream;

/// Reply suggestions only need the end of the chat.
const SMART_REPLY_CONTEXT_CHARS: usize = 4_000;
const MAX_SMART_REPLIES: u8 = 6;

impl AiClient {
    /// "Catch up": a few short bullet points about a chat, streamed.
    ///
    /// When the stream is done, pass the full text to
    /// [`parse_points`](crate::parse_points) to get clean bullets.
    /// With no lines, the stream is just one `done` chunk and nothing is sent.
    pub fn summarize(&self, lines: Vec<ChatLine>, opts: SummaryOptions) -> AiStream<ChatChunk> {
        let (transcript, older_left_out) = newest_lines(&lines, self.budget().max_chars as usize);
        if transcript.is_empty() {
            return nothing_to_do();
        }
        hide_thinking(self.chat_stream(vec![
            ChatMessage::system(&prompts::summarize_system(
                opts.max_points,
                opts.language.as_deref(),
            )),
            ChatMessage::user(&prompts::transcript_user(&transcript, older_left_out)),
        ]))
    }

    /// Short reply suggestions in the voice of `me` (the sender name used in
    /// `lines`). Gives at most `count` replies; fewer when the model gives
    /// fewer. With no lines, gives none and nothing is sent.
    pub async fn smart_replies(
        &self,
        lines: Vec<ChatLine>,
        me: &str,
        count: u8,
    ) -> Result<Vec<String>> {
        let count = count.clamp(1, MAX_SMART_REPLIES);
        let room = SMART_REPLY_CONTEXT_CHARS.min(self.budget().max_chars as usize);
        let (transcript, older_left_out) = newest_lines(&lines, room);
        if transcript.is_empty() {
            return Ok(Vec::new());
        }
        let output = self
            .chat(vec![
                ChatMessage::system(&prompts::smart_replies_system(me, count)),
                ChatMessage::user(&prompts::transcript_user(&transcript, older_left_out)),
            ])
            .await?;
        Ok(parse_replies(&output, count as usize))
    }

    /// Translates a text and says which language it was in.
    pub async fn translate(&self, text: &str, target_language: &str) -> Result<Translation> {
        if target_language.trim().is_empty() {
            return Err(invalid_input("Choose a language to translate into."));
        }
        if text.trim().is_empty() {
            return Ok(Translation {
                text: String::new(),
                detected_language: None,
            });
        }
        let output = self
            .chat(vec![
                ChatMessage::system(&prompts::translate_system(target_language)),
                ChatMessage::user(&prompts::translate_user(text)),
            ])
            .await?;
        Ok(parse_translation(&output))
    }

    /// Finds tasks people agreed to in a chat.
    pub async fn extract_tasks(&self, lines: Vec<ChatLine>) -> Result<Vec<TaskDraft>> {
        let (transcript, older_left_out) = newest_lines(&lines, self.budget().max_chars as usize);
        if transcript.is_empty() {
            return Ok(Vec::new());
        }
        let output = self
            .chat(vec![
                ChatMessage::system(&prompts::extract_tasks_system()),
                ChatMessage::user(&prompts::transcript_user(&transcript, older_left_out)),
            ])
            .await?;
        Ok(parse_tasks(&output))
    }

    /// "Ask AI": answers a question using only the given context, streamed.
    ///
    /// Put the newest or most useful document first. The answer cites
    /// sources as `[1]`, `[2]`...: the number is the document's place in
    /// `context` (see [`trim_context`] and
    /// [`parse_citations`](crate::parse_citations)). `history` is the
    /// earlier questions and answers of this panel, oldest first.
    pub fn answer_about(
        &self,
        question: &str,
        context: Vec<ContextDoc>,
        history: Vec<ChatMessage>,
    ) -> AiStream<ChatChunk> {
        if question.trim().is_empty() {
            return failed(invalid_input("Ask a question first."));
        }
        let messages = grounded_messages(
            &prompts::answer_system(),
            question,
            context,
            history,
            self.budget(),
        );
        hide_thinking(self.chat_stream(messages))
    }

    /// Writes or rewrites text for chat, docs and email, streamed.
    ///
    /// With a `draft`, the draft is rewritten the way `instruction` says.
    /// Without one, new text is written. `tone` is a free word such as
    /// "friendly" or "formal".
    pub fn compose(
        &self,
        instruction: &str,
        draft: Option<String>,
        tone: Option<String>,
    ) -> AiStream<ChatChunk> {
        let draft = draft.filter(|d| !d.trim().is_empty());
        if instruction.trim().is_empty() && draft.is_none() {
            return failed(invalid_input("Say what you want written."));
        }
        let instruction = if instruction.trim().is_empty() {
            "Make this text clearer and fix mistakes."
        } else {
            instruction
        };
        hide_thinking(self.chat_stream(vec![
            ChatMessage::system(&prompts::compose_system(draft.is_some(), tone.as_deref())),
            ChatMessage::user(&prompts::compose_user(instruction, draft.as_deref())),
        ]))
    }

    /// Notes for a meeting: a summary, decisions and action items.
    ///
    /// A transcript that does not fit in one prompt is split into parts.
    /// Each part gets its own notes and the parts are joined at the end, so
    /// nothing is left out even with a small model.
    pub async fn meeting_notes(&self, transcript: Vec<ChatLine>) -> Result<MeetingNotes> {
        let chunks = line_chunks(&transcript, self.budget().max_chars as usize);
        match chunks.len() {
            0 => Ok(MeetingNotes::default()),
            1 => self.notes_for(&chunks[0], None).await,
            total => {
                let mut summaries = Vec::new();
                let mut notes = MeetingNotes::default();
                for (index, chunk) in chunks.iter().enumerate() {
                    let part = self.notes_for(chunk, Some((index + 1, total))).await?;
                    if !part.summary.trim().is_empty() {
                        summaries.push(part.summary);
                    }
                    for decision in part.decisions {
                        if !notes
                            .decisions
                            .iter()
                            .any(|d| d.to_lowercase() == decision.to_lowercase())
                        {
                            notes.decisions.push(decision);
                        }
                    }
                    for item in part.action_items {
                        if !notes
                            .action_items
                            .iter()
                            .any(|i| i.title.to_lowercase() == item.title.to_lowercase())
                        {
                            notes.action_items.push(item);
                        }
                    }
                }
                notes.summary = match summaries.len() {
                    0 => String::new(),
                    1 => summaries.remove(0),
                    _ => {
                        let merged = self
                            .chat(vec![
                                ChatMessage::system(&prompts::merge_summaries_system()),
                                ChatMessage::user(&prompts::merge_summaries_user(&summaries)),
                            ])
                            .await?;
                        crate::parse::strip_thinking(&merged)
                    }
                };
                Ok(notes)
            }
        }
    }

    async fn notes_for(&self, chunk: &str, part: Option<(usize, usize)>) -> Result<MeetingNotes> {
        let output = self
            .chat(vec![
                ChatMessage::system(&prompts::meeting_notes_system(part)),
                ChatMessage::user(&prompts::transcript_user(chunk, false)),
            ])
            .await?;
        Ok(parse_meeting_notes(&output))
    }
}

/// System prompt, trimmed history, then the sources and the question.
pub(crate) fn grounded_messages(
    system: &str,
    question: &str,
    context: Vec<ContextDoc>,
    history: Vec<ChatMessage>,
    budget: ContextBudget,
) -> Vec<ChatMessage> {
    let docs = trim_context(context, budget);
    let mut messages = vec![ChatMessage::system(system)];
    messages.extend(newest_history(history, budget.max_history_chars as usize));
    messages.push(ChatMessage::user(&prompts::answer_user(question, &docs)));
    messages
}

/// Hides the "thinking" some local models print before their answer
/// (`<think>...</think>`), so it is never shown, pasted or read out loud.
pub(crate) fn hide_thinking(mut stream: AiStream<ChatChunk>) -> AiStream<ChatChunk> {
    Box::pin(async_stream::stream! {
        let mut filter = ThinkFilter::default();
        while let Some(item) = stream.next().await {
            match item {
                Ok(mut chunk) => {
                    let mut text = filter.push(&chunk.delta);
                    if chunk.done {
                        text.push_str(&filter.finish());
                        if !text.is_empty() {
                            yield Ok(ChatChunk {
                                delta: text,
                                done: false,
                                finish_reason: None,
                            });
                        }
                        chunk.delta.clear();
                        yield Ok(chunk);
                    } else if !text.is_empty() {
                        chunk.delta = text;
                        yield Ok(chunk);
                    }
                }
                Err(error) => yield Err(error),
            }
        }
    })
}

/// A stream for "there was nothing to send": one `done` chunk.
fn nothing_to_do() -> AiStream<ChatChunk> {
    Box::pin(stream::once(async {
        Ok(ChatChunk {
            delta: String::new(),
            done: true,
            finish_reason: None,
        })
    }))
}

fn failed(error: crate::AiError) -> AiStream<ChatChunk> {
    Box::pin(stream::once(async move { Err(error) }))
}
