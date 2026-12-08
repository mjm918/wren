//! Tests against real services. They only run when the settings are in the
//! environment; otherwise each one prints why it was skipped and passes.
//!
//! Chat (any OpenAI-compatible server):
//!   WREN_AI_BASE_URL   for example http://localhost:11434/v1
//!   WREN_AI_MODEL      for example llama3.2
//!   WREN_AI_API_KEY    optional, leave unset for local servers
//!
//! Voice (ElevenLabs):
//!   ELEVENLABS_API_KEY
//!
//! Run them with: cargo test --test live -- --nocapture --test-threads=1
//! Keys are never printed.

mod common;

use std::time::Duration;

use common::{collect, collect_all, collect_text, line};
use futures::StreamExt;
use wren_ai::{
    describe_destination, parse_points, voice_turn, AiClient, AiConfig, ChatMessage, ContextDoc,
    SttRealtimeEvent, SttRealtimeOptions, SummaryOptions, VoiceClient, VoiceConfig, VoiceTurnEvent,
};

fn env(name: &str) -> Option<String> {
    std::env::var(name)
        .ok()
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty())
}

fn live_ai() -> Option<AiClient> {
    let (Some(base_url), Some(model)) = (env("WREN_AI_BASE_URL"), env("WREN_AI_MODEL")) else {
        eprintln!("skipped: set WREN_AI_BASE_URL and WREN_AI_MODEL to run this test");
        return None;
    };
    let config = AiConfig {
        base_url,
        api_key: env("WREN_AI_API_KEY"),
        model,
        temperature: None,
        max_tokens: None,
        extra_headers: Vec::new(),
    };
    let destination = describe_destination(&config);
    eprintln!(
        "chat server: {} (local: {})",
        destination.host, destination.is_local
    );
    Some(AiClient::new(config).expect("chat settings"))
}

fn live_voice() -> Option<VoiceClient> {
    let Some(api_key) = env("ELEVENLABS_API_KEY") else {
        eprintln!("skipped: set ELEVENLABS_API_KEY to run this test");
        return None;
    };
    let config = VoiceConfig {
        api_key,
        ..VoiceConfig::default()
    };
    Some(VoiceClient::new(config).expect("voice settings"))
}

fn standup() -> Vec<wren_ai::ChatLine> {
    vec![
        line(
            "Ana",
            "2026-12-07 10:00",
            "The launch moves to Monday 14 December.",
        ),
        line(
            "Ben",
            "2026-12-07 10:01",
            "OK. I will book the big room for the launch by Friday.",
        ),
        line(
            "Ana",
            "2026-12-07 10:02",
            "Great, and I will write the blog post tomorrow.",
        ),
    ]
}

#[tokio::test]
async fn live_chat_basics() {
    let Some(client) = live_ai() else { return };

    let info = client.test_connection().await.unwrap();
    eprintln!("test_connection: {info:?}");
    assert!(info.ok, "{}", info.note);

    match client.list_models().await {
        Ok(models) => eprintln!("list_models: {} models", models.len()),
        Err(error) => eprintln!("list_models failed (some servers have no list): {error}"),
    }

    let answer = client
        .chat(vec![ChatMessage::user("Reply with the single word: pong")])
        .await
        .unwrap();
    eprintln!("chat: {answer:?}");
    assert!(!answer.trim().is_empty());

    let stream = client.chat_stream(vec![ChatMessage::user("Count from 1 to 5.")]);
    let chunks = collect(stream).await.unwrap();
    let text: String = chunks.iter().map(|c| c.delta.as_str()).collect();
    eprintln!("chat_stream: {} chunks, {text:?}", chunks.len());
    assert!(chunks.last().unwrap().done);
    assert!(text.contains('3'), "{text}");
}

#[tokio::test]
async fn live_chat_features() {
    let Some(client) = live_ai() else { return };

    let (summary, _) = collect_text(client.summarize(standup(), SummaryOptions::default()))
        .await
        .unwrap();
    let points = parse_points(&summary);
    eprintln!("summarize: {points:?}");
    assert!(!points.is_empty());

    let replies = client.smart_replies(standup(), "Ben", 3).await.unwrap();
    eprintln!("smart_replies: {replies:?}");
    assert!(!replies.is_empty());

    let translation = client
        .translate("Guten Morgen, wie geht es dir?", "English")
        .await
        .unwrap();
    eprintln!("translate: {translation:?}");
    assert!(
        translation.text.to_lowercase().contains("morning"),
        "{}",
        translation.text
    );

    let tasks = client.extract_tasks(standup()).await.unwrap();
    eprintln!("extract_tasks: {tasks:?}");
    assert!(!tasks.is_empty());

    let context = vec![ContextDoc {
        title: "#launch".to_string(),
        kind: "chat".to_string(),
        text: "Ana: The launch moves to Monday 14 December.".to_string(),
    }];
    let (answer, _) = collect_text(client.answer_about("When is the launch?", context, Vec::new()))
        .await
        .unwrap();
    eprintln!("answer_about: {answer:?}");
    assert!(
        answer.contains("Monday") || answer.contains("14"),
        "{answer}"
    );

    let (text, _) = collect_text(client.compose(
        "Tell the team the launch moves to Monday",
        None,
        Some("friendly".to_string()),
    ))
    .await
    .unwrap();
    eprintln!("compose: {text:?}");
    assert!(!text.trim().is_empty());

    let notes = client.meeting_notes(standup()).await.unwrap();
    eprintln!("meeting_notes: {notes:?}");
    assert!(
        !notes.summary.is_empty() || !notes.decisions.is_empty() || !notes.action_items.is_empty()
    );
}

#[tokio::test]
async fn live_voice_basics() {
    let Some(client) = live_voice() else { return };

    let info = client.test_connection().await.unwrap();
    eprintln!("test_connection: {info:?}");
    assert!(info.ok, "{}", info.note);

    let voices = client.list_voices().await.unwrap();
    eprintln!("list_voices: {} voices", voices.len());
    assert!(!voices.is_empty());

    // Speak a sentence, then hear it back.
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("hello.mp3");
    let path = path.to_str().unwrap();
    let file = client
        .text_to_speech("Hello team, the launch is on Monday.", path)
        .await
        .unwrap();
    eprintln!("text_to_speech: {} bytes, {}", file.bytes, file.mime);
    assert!(file.bytes > 1_000);

    let transcript = client
        .speech_to_text(path, Some("en".to_string()))
        .await
        .unwrap();
    eprintln!(
        "speech_to_text: {:?} ({} words)",
        transcript.text,
        transcript.words.len()
    );
    assert!(
        transcript.text.to_lowercase().contains("monday"),
        "{}",
        transcript.text
    );
    assert!(!transcript.words.is_empty());

    let chunks = collect(client.text_to_speech_stream("Streaming works."))
        .await
        .unwrap();
    let total: usize = chunks.iter().map(Vec::len).sum();
    eprintln!(
        "text_to_speech_stream: {} chunks, {total} bytes",
        chunks.len()
    );
    assert!(total > 1_000);
}

#[tokio::test]
async fn live_voice_realtime() {
    let Some(client) = live_voice() else { return };

    let session = client.tts_realtime().await.unwrap();
    let audio = session.audio();
    for piece in ["Hello te", "am, this is li", "ve speech."] {
        session.send_text(piece).await.unwrap();
    }
    session.finish().await.unwrap();
    let chunks = collect(audio).await.unwrap();
    let total: usize = chunks.iter().map(Vec::len).sum();
    eprintln!("tts_realtime: {} chunks, {total} bytes", chunks.len());
    assert!(total > 1_000);

    // One second of silence is enough to prove the session opens and takes audio.
    let session = client
        .stt_realtime(SttRealtimeOptions {
            auto_commit: false,
            ..SttRealtimeOptions::default()
        })
        .await
        .unwrap();
    let mut events = session.events();
    let first = tokio::time::timeout(Duration::from_secs(15), events.next())
        .await
        .expect("the session must start")
        .expect("an event")
        .unwrap();
    eprintln!("stt_realtime: {first:?}");
    assert!(matches!(first, SttRealtimeEvent::Started { .. }));
    for _ in 0..10 {
        session.send_audio(vec![0u8; 3_200]).await.unwrap();
    }
    session.commit().await.unwrap();
    tokio::time::sleep(Duration::from_secs(2)).await;
    session.close();
    let rest = collect_all(events).await;
    eprintln!("stt_realtime: {} more events", rest.len());
}

#[tokio::test]
async fn live_voice_turn() {
    let (Some(ai), Some(voice)) = (live_ai(), live_voice()) else {
        return;
    };
    // Make the spoken question with text-to-speech.
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("question.mp3");
    let path = path.to_str().unwrap();
    voice
        .text_to_speech("What is two plus two?", path)
        .await
        .unwrap();

    let events = collect(voice_turn(&ai, &voice, path, Vec::new(), Vec::new()))
        .await
        .unwrap();
    let mut audio = 0;
    for event in &events {
        match event {
            VoiceTurnEvent::Heard { text } => eprintln!("heard: {text:?}"),
            VoiceTurnEvent::Audio { bytes } => audio += bytes.len(),
            VoiceTurnEvent::Done { answer } => eprintln!("answer: {answer:?}"),
            VoiceTurnEvent::AnswerDelta { .. } => {}
        }
    }
    eprintln!("audio: {audio} bytes");
    assert!(matches!(&events[0], VoiceTurnEvent::Heard { text } if !text.is_empty()));
    assert!(
        matches!(events.last().unwrap(), VoiceTurnEvent::Done { answer } if !answer.is_empty())
    );
    assert!(audio > 1_000);
}
